# ABOUTME: Rate limiting middleware for Registry, using a fixed window counter per IP, or per person once authenticated.
# ABOUTME: In-memory counters reset on server restart (acceptable for MVP; use Redis for multi-process).

use 5.42.0;

package Registry::Middleware::RateLimit;

# --- Configuration constants ---

# Credential-sensitive route patterns - tighter limit.
# Only paths where brute-forcing credentials or issuing auth tokens is a
# meaningful threat belong here.  Signup/registration flows require many
# sequential requests per legitimate user and should use the general (higher)
# limit instead.
#
# "magic/request" matches /auth/magic/request (the magic-link token-issuance
# endpoint) and "magic/code" /auth/magic/code (where the code in the mail is
# tried) precisely.  The _limit_for_path regex anchors on path segments so it
# does NOT match other /auth/magic/... routes.
our @AUTH_PATHS = qw(
    login
    password
    magic/request
    magic/code
    oauth/token
    oauth/register
    webauthn/auth
);

# Route prefixes that bypass rate limiting entirely. The asset prefixes are
# where public/ is served, so a page's CSS, JS and images don't spend the
# visitor's page budget.
our @EXCLUDED_PREFIXES = qw(
    /webhooks/
    /css/
    /js/
    /images/
    /favicon.svg
);

our $AUTH_LIMIT      = 10;   # requests per window
our $GENERAL_LIMIT   = 100;  # requests per window
our $AUTHENTICATED_LIMIT  = 300;  # per person per window, once the credential is verified
our $BAD_CREDENTIAL_LIMIT = 100;  # unknown credentials per address per window
# Every credential-bearing request from one address, whoever it names: the ceiling a
# flood of expired or revoked tokens meets, since those count against their owner, not the address.
# perigrin's ruling, 2026-12-08.
our $CREDENTIAL_IP_LIMIT  = 1000;
our $WINDOW_SECONDS  = 60;   # sliding window duration

# Per-instance counter store: { "$key" => { count => N, window_start => epoch } }
# Storing counters on the instance means each app instance starts with a fresh
# slate, which keeps test runs isolated.  In a multi-process (prefork)
# deployment a shared store such as Redis is needed for cross-worker consistency.

# --- Public interface ---

sub new ($class, %args) {
    return bless { _counters => {} }, $class;
}

# Returns the rate-limit key for a request context.
# Uses the TCP connection peer address ($c->tx->remote_address) as the key.
#
# Trust model: Mojolicious populates remote_address from X-Forwarded-For only
# when reverse-proxy mode is enabled (MOJO_REVERSE_PROXY=1 or
# $app->config->{hypnotoad}{proxy} = 1).  In that mode Mojolicious trusts the
# first hop's XFF header because the connection peer is a known trusted proxy.
# Reading the raw X-Forwarded-For header here instead would let any client
# rotate the header to obtain a fresh counter on every request, defeating the
# per-IP auth limit entirely.
#
# DEPLOYMENT NOTE: Registry runs behind Render's HTTP proxy.  MOJO_REVERSE_PROXY
# must be set to 1 in the production environment so that remote_address resolves
# to the real client IP rather than the proxy IP.  Without it every client will
# share the proxy's address as the key, which would allow only a small number of
# requests before the limit trips for all users simultaneously.  See render.yaml
# and the app startup block for where to add this env var.
sub _request_key ($class_or_self, $c) {
    my $ip = $c->tx->remote_address // '127.0.0.1';
    return $ip;
}

# Determines the applicable limit (auth vs general) for a given path.
sub _limit_for_path ($class_or_self, $path) {
    for my $auth_segment (@AUTH_PATHS) {
        return $AUTH_LIMIT if $path =~ m{(?:^|/)$auth_segment(?:/|$)};
    }
    return $GENERAL_LIMIT;
}

# Returns true if this path is excluded from rate limiting.
sub _is_excluded ($class_or_self, $path) {
    for my $prefix (@EXCLUDED_PREFIXES) {
        return 1 if index($path, $prefix) == 0;
    }
    return 0;
}

# Evict expired entries to prevent unbounded memory growth.
# Called on every request (cheap linear scan; fine for MVP load levels).
sub _evict_expired ($self) {
    my $counters = $self->{_counters};
    my $now      = time();
    for my $key ( keys %$counters ) {
        if ( $now - $counters->{$key}{window_start} >= $WINDOW_SECONDS ) {
            delete $counters->{$key};
        }
    }
}

# Core check: increments counter and returns (allowed => bool, retry_after => seconds).
sub check ($self, $key, $limit) {
    my $now      = time();
    my $counters = $self->{_counters};

    $self->_evict_expired();

    my $entry = $counters->{$key};

    if ( !$entry || ( $now - $entry->{window_start} >= $WINDOW_SECONDS ) ) {
        # Start a fresh window
        $counters->{$key} = { count => 1, window_start => $now };
        return ( allowed => 1, retry_after => 0 );
    }

    $entry->{count}++;

    if ( $entry->{count} > $limit ) {
        my $retry_after = $WINDOW_SECONDS - ( $now - $entry->{window_start} );
        $retry_after = 1 if $retry_after < 1;
        return ( allowed => 0, retry_after => $retry_after );
    }

    return ( allowed => 1, retry_after => 0 );
}

# Mojolicious around_dispatch hook handler: dispatch continues only through
# $next, so a limited request ends here with its 429 and nothing after it --
# no before_dispatch hook, no route -- runs or renders.
# Attach via: $app->hook(around_dispatch => sub ($next, $c) { $limiter->around_dispatch($next, $c) });
sub around_dispatch ($class_or_self, $next, $c) {
    return $next->() unless $class_or_self->limited($c);
}

# Renders the 429 and returns true when $c is over its limit. A request that
# carries a credential (a bearer token or a session) is not counted here: who it
# is can only be known once the auth hook has run, so limited_after_auth counts
# it. Here it is only refused when its address has used up the unknown-credential
# budget, which is checked before any lookup.
sub limited ($class_or_self, $c) {
    # Bypass entirely in E2E/test environments, where many requests share one
    # client IP against a single long-lived app instance and would otherwise trip
    # the per-IP limit. Production never sets this, so limiting stays on there.
    return 0 if $ENV{REGISTRY_RATE_LIMIT_DISABLED};

    my $path = $c->req->url->path->to_string;

    return 0 if $class_or_self->_is_excluded($path);

    my $key   = $class_or_self->_request_key($c);
    # the decoded path, as the router matches it, so %-spelling cannot pick the looser tier
    my $limit = $class_or_self->_limit_for_path( $c->req->url->path->to_route );

    # Scope the counter by limit class so ordinary browsing (general limit)
    # does not consume the much smaller auth budget.  With a single shared
    # counter per IP, a user who viewed a dozen pages would be rejected on
    # their first login attempt because the combined count already exceeded
    # the auth limit.
    my $class = $limit == $AUTH_LIMIT ? 'auth' : 'general';

    if ( $class eq 'general'
        && ( ( $c->req->headers->header('Authorization') // '' ) =~ /^Bearer\s/i
            || ( !$c->stash('registry.sessionless') && $c->session('user_id') ) ) )
    {
        my $retry = $class_or_self->_exhausted("badcred:$key", $BAD_CREDENTIAL_LIMIT);
        return $class_or_self->_refuse($c, $retry) if $retry;
        return $class_or_self->_count_or_refuse($c, "credip:$key", $CREDENTIAL_IP_LIMIT);
    }

    $c->stash('rate_limit.counted' => 1);
    return $class_or_self->_count_or_refuse($c, "$class:$key", $limit);
}

# Counts a request that limited deferred, now that the auth hook has said who it
# is: against its person, against its address's unknown-credential budget, or
# (a session cookie naming no live user) against its address like anyone else.
# A request already rendered, such as the bearer path's 401, is counted all the
# same, and nothing is rendered over it.
sub limited_after_auth ($class_or_self, $c) {
    return 0 if $ENV{REGISTRY_RATE_LIMIT_DISABLED};
    return 0 if $c->stash('rate_limit.counted') || $class_or_self->_is_excluded( $c->req->url->path->to_string );

    my $ip = $class_or_self->_request_key($c);
    my ( $key, $limit ) =
          defined $c->stash('rate_limit.person')   ? ( 'person:' . $c->tenant . ':' . $c->stash('rate_limit.person'), $AUTHENTICATED_LIMIT )
        : $c->stash('rate_limit.bad_credential')   ? ( "badcred:$ip", $BAD_CREDENTIAL_LIMIT )
        :                                            ( "general:$ip", $GENERAL_LIMIT );
    $c->stash('rate_limit.counted' => 1);
    return $class_or_self->_count_or_refuse($c, $key, $limit);
}

# Seconds until $key may be used again, or 0 when it may be used now, which is counted. For what a controller limits
# beyond the number of its requests.
sub seconds_to_wait ( $self, $key, $limit ) {
    return 0 if $ENV{REGISTRY_RATE_LIMIT_DISABLED};
    return { $self->check( $key, $limit ) }->{retry_after};
}

sub _count_or_refuse ($class_or_self, $c, $key, $limit) {
    my %result = $class_or_self->check($key, $limit);
    return 0 if $result{allowed};
    return $class_or_self->_refuse($c, $result{retry_after});
}

# Seconds until the window ends when $key has used its whole budget, else 0. Counts nothing.
sub _exhausted ($self, $key, $limit) {
    my $entry = $self->{_counters}{$key} or return 0;
    my $left  = $WINDOW_SECONDS - ( time() - $entry->{window_start} );
    return $left > 0 && $entry->{count} >= $limit ? $left : 0;
}

sub _refuse ($class_or_self, $c, $retry_after) {
    return 1 if $c->stash('mojo.finished');    # a 401 is already on its way; keep it

    $c->res->headers->header('Retry-After' => $retry_after);

    $c->render(
        status => 429,
        json   => {
            error       => 'Rate limit exceeded. Please try again later.',
            retry_after => $retry_after,
        },
    );
    return 1;
}

1;

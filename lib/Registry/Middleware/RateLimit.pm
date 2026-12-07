# ABOUTME: Rate limiting middleware for Registry, using a fixed window counter per IP/user.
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
# endpoint) precisely.  The _limit_for_path regex anchors on path segments so
# it does NOT match /auth/magic/poll/ (which is already in @EXCLUDED_PREFIXES)
# or other /auth/magic/... routes.
our @AUTH_PATHS = qw(
    login
    password
    magic/request
    oauth/token
    oauth/register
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
    /auth/magic/poll/
);

our $AUTH_LIMIT      = 10;   # requests per window
our $GENERAL_LIMIT   = 100;  # requests per window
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

# Renders the 429 and returns true when $c is over its limit.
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

    my %result = $class_or_self->check("$class:$key", $limit);

    return 0 if $result{allowed};

    my $retry_after = $result{retry_after};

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

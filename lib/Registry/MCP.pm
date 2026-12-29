# ABOUTME: The MCP endpoint of the Claude connector: one server per process, one transport per request.
# ABOUTME: A request is served only for an OAuth token's person, an admin or staff member of the host's tenant.
use 5.42.0;
use warnings;
use experimental qw( signatures );

package Registry::MCP;

use MCP::Server;
use MCP::Server::Transport::HTTP;
use Mojo::URL;
use Registry::Utility::BaseDomain qw( primary_base_domain );
use Registry::DAO::Tenant;
use Registry::MCP::Scopes;
use Registry::MCP::Tools;
use Registry::MCP::Workflows;

sub server ($class) {
    state $server = do {
        my $s = MCP::Server->new( name => 'Registry' );
        Registry::MCP::Tools->register($s);
        Registry::MCP::Workflows->register($s);
        # Plain staff are not offered, and cannot call, the money tools.
        $s->on( tools => sub ( $s, $tools, $context ) {
            return if $context->controller->stash('mcp.finances');
            my %money = map { $_ => 1 } @Registry::MCP::Tools::MONEY;
            @$tools = grep { !$money{ $_->name } } @$tools;
        } );
        $s;
    };
    return $server;
}

# Answers the request of $c, which Registry::Controller::Connector is.
sub handle ( $class, $c ) {
    return MCP::Server::Transport::HTTP->new(
        server       => $class->server,
        auth         => \&auth,
        metadata_url => _canonical_origin($c) . '/.well-known/oauth-protected-resource',
        origins      => \&allowed_origin,
    )->handle_request($c);
}

# The tenant's canonical host: its custom domain if it has one, else <slug>.<primary base domain>.
sub _canonical_origin ($c) {
    my $tenant = Registry::DAO::Tenant->find( $c->dao('registry')->db, { slug => $c->tenant } );
    my $host   = $tenant && $tenant->canonical_domain || $tenant && join( '.', $tenant->slug, primary_base_domain() )
        or return $c->connector_origin;
    return Mojo::URL->new( $c->connector_origin )->host( lc $host )->to_string =~ s{/\z}{}r;
}

# Only a request Registry::bearer path stashed as OAuth-authenticated gets in; the token was judged there.
sub auth ($c) {
    my $user  = $c->stash('current_user')   or return undef;
    my $token = $user->{oauth_token}        or return undef;
    return undef unless ( $user->{role} // '' ) =~ /\A(?:admin|staff)\z/;
    $c->stash(
        'mcp.finances'  => Registry::DAO::Tenant->can_see_finances( $c->dao('registry')->db, $c->tenant, $user->{id} ) ? 1 : 0,
        'mcp.client_id' => $token->client_id,
    );
    # The token keeps the choice of an admin. Whether they still are one is asked on each call.
    return { principal => $user->{id}, scopes => Registry::MCP::Scopes->granted( $token->scopes, { role => $user->{role}, write => 1 } ) };
}

# DNS-rebinding guard: claude.ai, the canonical origin and the request's own origin. No Origin passes in the SDK.
sub allowed_origin ( $c, $origin ) {
    return scalar grep { $_ eq $origin } 'https://claude.ai', _canonical_origin($c), $c->connector_origin;
}

1;

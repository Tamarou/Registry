# ABOUTME: The read tools the Claude connector offers, each wrapped to log one line and answer as the token's person.
# ABOUTME: Tools take no tenant argument: the host's tenant is the only one a call can reach.
use 5.42.0;
use warnings;
use experimental qw( signatures );

package Registry::MCP::Tools;

use Mojo::JSON qw( true false );
use Time::HiRes qw( time );
use Crypt::URandom qw( urandom );
use Registry::DAO::MeteringEvent;
use Registry::DAO::AdminDashboard;

# Withheld from anyone who may not see the studio's money.
our @MONEY = qw( revenue_summary booked_revenue outstanding_instalments );

my %READ_ONLY = ( readOnlyHint => true, destructiveHint => false, idempotentHint => true, openWorldHint => false );

# $def{code}->( $args, { c, db, user, finances } ) returns the structured result. One info line per call, never the
# arguments or the token; a die is logged here, without its text, and replaced by a fixed one for the SDK to answer 'Internal error'.
sub tool ( $server, %def ) {
    my $code = delete $def{code};
    $server->tool(
        scopes      => ['registry:read'],
        annotations => {%READ_ONLY},
        %def,
        code => sub ( $tool, $args ) {
            my $c    = $tool->context->controller;
            my $user = $c->stash('current_user');
            my $t0   = time;
            my $log  = sub ($outcome) {
                $c->app->log->info( sprintf 'mcp tool=%s user=%s client=%s ms=%d outcome=%s',
                    $def{name}, $user->{id}, $c->stash('mcp.client_id') // '', ( time - $t0 ) * 1000, $outcome );
            };
            if ( grep { $_ eq $def{name} } @MONEY and !$c->stash('mcp.finances') ) {
                $log->('refused');
                return $tool->text_result( 'This tool is not available to you.', 1 );
            }
            my $call_id = _uuid4();
            $c->stash( 'mcp.call_id' => $call_id );
            # The use is recorded after the tool answers, so a refusal or a failure is never one; a record that dies fails the call like any tool.
            my $data = eval {
                my $data = $code->( $args, { c => $c, db => $c->dao->db, user => $user, finances => $c->stash('mcp.finances') } );
                Registry::DAO::MeteringEvent->record( $c->dao->db, {
                    meter_key => 'connector_tool_calls', resource => 'claude connector', source_kind => 'mcp_tool_call',
                    source_id => $call_id, labels => { tool => $def{name} } } );
                $data;
            };
            # The error text can echo argument values, so it is not logged here nor passed on.
            if ( my $e = $@ ) { $log->('error'); die "tool failed\n" }
            $log->('ok');
            return $tool->structured_result($data);
        },
    );
}

sub _uuid4 () {
    my $b = urandom(16);
    substr( $b, 6, 1 ) = chr( ord( substr $b, 6, 1 ) & 0x0f | 0x40 );
    substr( $b, 8, 1 ) = chr( ord( substr $b, 8, 1 ) & 0x3f | 0x80 );
    return join '-', unpack 'H8 H4 H4 H4 H12', $b;
}

sub register ( $class, $server ) {
    tool(
        $server,
        name         => 'tenant_overview',
        description  => 'Counts for the studio today: active enrollments and programs, waitlist entries, events today, pending requests, and this month\'s revenue where you may see money.',
        code         => sub ( $args, $x ) {
            my $stats = Registry::DAO::AdminDashboard->get_overview_stats( $x->{db} );
            delete $stats->{monthly_revenue} unless $x->{finances};
            return $stats;
        },
    );
}

1;

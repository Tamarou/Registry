# ABOUTME: The ten tools of figures the Claude connector offers, and the wrapper of every tool: it logs one line and answers as the token's person.
# ABOUTME: Tools take no tenant argument: the host's tenant is the only one a call can reach.
use 5.42.0;
use warnings;
use experimental qw( signatures );

package Registry::MCP::Tools;

use Mojo::JSON qw( true false );
use Mojo::Promise ();
use List::Util ();
use Time::HiRes qw( time );
use Time::Piece ();
use Crypt::URandom qw( urandom );
use Registry::DAO::MeteringEvent;
use Registry::DAO::AdminDashboard;
use Registry::DAO::Event;

# Withheld from anyone who may not see the studio's money.
our @MONEY = qw( revenue_summary booked_revenue outstanding_instalments );

my %READ_ONLY = ( readOnlyHint => true, destructiveHint => false, idempotentHint => true, openWorldHint => false );

# Unless %def has scopes of its own, registry:read is enough for the tool.
# $def{code}->( $args, { c, db, user, finances, tool } ) returns the structured result, or a refusal built with
# $x->{tool}->text_result( $sentence, 1 ), which is passed on as it is and is not a metered use, or a promise of either. One
# info line per call, never the arguments or the token; a die is logged here, without its text, and replaced by a fixed one
# for the SDK to answer 'Internal error'. $def{changes} says that the tool may have changed something: then a use that cannot
# be metered goes to the log, and the answer stands.
sub tool ( $server, %def ) {
    my $code    = delete $def{code};
    my $changes = delete $def{changes};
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

            # The use is recorded after the tool answers, so a refusal or a failure is never one.
            my $record = sub () {
                Registry::DAO::MeteringEvent->record( $c->dao->db, {
                    meter_key => 'connector_tool_calls', resource => 'claude connector', source_kind => 'mcp_tool_call',
                    source_id => $call_id, labels => { tool => $def{name} } } );
                return;
            };
            my $answer = sub ($data) {
                return ( $log->('refused'), $data )[1] if ref $data eq 'HASH' && $data->{isError};
                if   ($changes) { eval { $record->(); 1 } or $c->app->log->error("mcp $def{name}: this use could not be metered: $@") }
                else            { $record->() }
                my $result = $tool->structured_result($data);
                $log->('ok');
                return $result;
            };

            # The error text can echo argument values, so it is not logged here nor passed on.
            my $fail = sub (@) { $log->('error'); die "tool failed\n" };
            my $given;
            eval {
                $given = $code->( $args, { c => $c, db => $c->dao->db, user => $user, finances => $c->stash('mcp.finances'), tool => $tool } );
                $given = $answer->($given) unless $given isa Mojo::Promise;
                1;
            } or $fail->();
            return $given unless $given isa Mojo::Promise;

            # The controller holds its transaction weakly, and an app that has left would take it away.
            my $tx = $c->tx;
            return $given->then($answer)->catch($fail)->finally( sub { undef $tx } );
        },
    );
}

sub _uuid4 () {
    my $b = urandom(16);
    substr( $b, 6, 1 ) = chr( ord( substr $b, 6, 1 ) & 0x0f | 0x40 );
    substr( $b, 8, 1 ) = chr( ord( substr $b, 8, 1 ) & 0x3f | 0x80 );
    return join '-', unpack 'H8 H4 H4 H4 H12', $b;
}

my $DATE = '^\\d{4}-\\d{2}-\\d{2}$';
my $UUID = '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';

# Adds rows' cents into [ { currency, cents } ], one figure for each currency in order, never across them.
sub _money ( $key, @rows ) {
    my %sum;
    $sum{ $_->{currency} } += $_->{$key} for @rows;
    return [ map { { currency => $_, cents => $sum{$_} } } sort keys %sum ];
}

sub register ( $class, $server ) {
    tool(
        $server,
        name         => 'tenant_overview',
        description  => 'Counts for the tenant today: active enrollments and programs, waitlist entries, events today, pending requests, and this month\'s revenue where you may see money.',
        code         => sub ( $args, $x ) {
            my $stats = Registry::DAO::AdminDashboard->get_overview_stats( $x->{db} );
            delete $stats->{monthly_revenue} unless $x->{finances};
            return $stats;
        },
    );
    tool(
        $server,
        name         => 'revenue_summary',
        description  => 'Money collected and refunded, and the net, by day, week (from Monday) or month between two dates, a figure for each currency. This is money already received or paid back, in the period it settled or was recorded: not money still owed and not potential revenue. A refund is negative and counts in the period it was recorded. The first and last periods include only movements on dates inside from-to, so they may be partial.',
        input_schema => {
            type       => 'object',
            properties => {
                period => { type => 'string', enum => [qw( day week month )] },
                from   => { type => 'string', pattern => $DATE, description => 'First local date, YYYY-MM-DD, inclusive.' },
                to     => { type => 'string', pattern => $DATE, description => 'Last local date, YYYY-MM-DD, inclusive.' },
            },
            required => [qw( period from to )],
        },
        code => sub ( $args, $x ) {
            my ( $from, $to ) = map { my $t = eval { Time::Piece->strptime( $args->{$_}, '%Y-%m-%d' ) }; $t && $t->ymd eq $args->{$_} ? $t : undef } qw( from to );
            return $x->{tool}->text_result( 'from and to must be real dates, YYYY-MM-DD.', 1 ) unless $from && $to;
            return $x->{tool}->text_result( 'from must not be after to.', 1 ) if $from > $to;
            return $x->{tool}->text_result( 'The range may cover at most 731 days.', 1 ) if ( $to - $from )->days > 730;
            return {
                period => $args->{period}, from => $args->{from}, to => $args->{to},
                periods => Registry::DAO::AdminDashboard->revenue_by_period( $x->{db}, map { $_ => $args->{$_} } qw( period from to ) ),
            };
        },
    );
    tool(
        $server,
        name        => 'outstanding_instalments',
        description => 'Money families still owe on instalment plans (pending or failed instalments), by the month it falls due, a figure for each currency, with how many instalments and how much of it is past due (failed, or due before today in the booking\'s own time zone). No family or child is named.',
        code        => sub ( $args, $x ) {
            my %at;
            for my $r ( Registry::DAO::AdminDashboard->owed_instalment_totals( $x->{db} )->@* ) { push $at{ $r->{due_month} }->@*, $r }
            return { by_due_month => [ map {
                my @rows = $at{$_}->@*;
                my @late = grep { $_->{past_due_count} } @rows;
                { due_month => $_, owed => _money( cents => @rows ), count => List::Util::sum0( map { $_->{count} } @rows ),
                  past_due => _money( past_due_cents => @late ), past_due_count => List::Util::sum0( map { $_->{past_due_count} } @rows ) }
            } sort keys %at ] };
        },
    );
    tool(
        $server,
        name        => 'booked_revenue',
        description => 'Money owed but not yet collected on instalment plans, by program and then due month, a figure for each currency; bookings with no scheduled event are under Unscheduled. This never overlaps revenue_summary, which is money already received. It is booked, not potential: the potential in capacity_and_pricing is not booked.',
        code        => sub ( $args, $x ) {
            my ( @programs, %at );
            for my $r ( Registry::DAO::AdminDashboard->owed_instalment_totals( $x->{db} )->@* ) {
                my $p = $at{ $r->{program_id} // '' } //= do { push @programs, { program_id => $r->{program_id}, program_name => $r->{program_name}, rows => [] }; $programs[-1] };
                push $p->{rows}->@*, $r;
            }
            return { by_program => [ map {
                my @rows = $_->{rows}->@*;
                my %m;
                push $m{ $_->{due_month} }->@*, $_ for @rows;
                { program_id => $_->{program_id}, program_name => $_->{program_name},
                  by_due_month => [ map { { due_month => $_, owed => _money( cents => $m{$_}->@* ), count => List::Util::sum0( map { $_->{count} } $m{$_}->@* ) } } sort keys %m ],
                  owed => _money( cents => @rows ) }
            } @programs ] };
        },
    );
    tool(
        $server,
        name         => 'capacity_and_pricing',
        description  => 'Seats and prices for sessions and classes on sale whose first day falls from today to through (default 90 days ahead, at most 366), by first day: capacity and open seats, and where you may see money each price a buyer could still choose with the potential, the open seats times the price, per currency. A potential is possible money, not a projection: it assumes every open seat sells at that price. A conditional price (sibling, early-bird) applies only to some buyers.',
        input_schema => {
            type       => 'object',
            properties => { through => { type => 'string', pattern => $DATE, description => 'Last first day, local date YYYY-MM-DD, inclusive; today to 366 days ahead.' } },
        },
        code => sub ( $args, $x ) {
            my ( $first, $last ) = Registry::DAO::AdminDashboard->local_today_range( $x->{db} );    # the tenant's own todays, not the server's
            my $date = sub ($d) { my $t = eval { Time::Piece->strptime( $d, '%Y-%m-%d' ) }; $t && $t->ymd eq $d ? $t : undef };
            my $through = defined $args->{through} ? $date->( $args->{through} ) : $date->($last) + 90 * 86400;
            return $x->{tool}->text_result( 'through must be a real date, YYYY-MM-DD.', 1 ) unless $through;
            return $x->{tool}->text_result( 'through must not be before today.', 1 ) if $through < $date->($first);
            return $x->{tool}->text_result( 'through may be at most 366 days ahead.', 1 ) if $through > $date->($last) + 366 * 86400;
            return { resources => Registry::DAO::AdminDashboard->capacity_and_pricing( $x->{db}, through => $through->ymd, finances => $x->{finances} ? 1 : 0 ) };
        },
    );
    tool(
        $server,
        name         => 'list_programs',
        description  => 'The tenant\'s programs and its in-studio classes. range is current (running today), upcoming (not yet begun, the default) or all. A program shows its sessions with capacity, seats held, children waiting and dates, and where you may see money its revenue for each currency; a class shows its occurrences\' total capacity, filled seats and waitlist count.',
        input_schema => { type => 'object', properties => { range => { type => 'string', enum => [qw( current upcoming all )] } } },
        code         => sub ( $args, $x ) {
            my $range = $args->{range} // 'upcoming';
            return {
                programs => Registry::DAO::AdminDashboard->program_overview( $x->{db}, $range, finances => $x->{finances} ? 1 : 0 ),
                classes  => Registry::DAO::AdminDashboard->class_overview( $x->{db}, $range ),
            };
        },
    );
    tool(
        $server,
        name         => 'get_program',
        description  => 'One program or class: its sessions with their days, and its class occurrences, each with capacity, filled seats (booked, held or offered) and the number of children waiting, and its published offers with their versions and conditions, and where you may see money their prices.',
        input_schema => { type => 'object', properties => { program_id => { type => 'string', pattern => $UUID } }, required => ['program_id'] },
        code         => sub ( $args, $x ) {
            return Registry::DAO::AdminDashboard->program_detail( $x->{db}, $args->{program_id}, finances => $x->{finances} ? 1 : 0 )
                // $x->{tool}->text_result( 'No program with that id in this tenant.', 1 );
        },
    );
    tool(
        $server,
        name         => 'enrollment_trends',
        description  => 'How many bookings were made for children over the last two weeks (by day), month or quarter (by week), counted by the day each was made at its own location: the dashboard\'s enrollment chart.',
        input_schema => { type => 'object', properties => { period => { type => 'string', enum => [qw( week month quarter )] } }, required => ['period'] },
        code         => sub ( $args, $x ) { Registry::DAO::AdminDashboard->get_enrollment_trends( $x->{db}, $args->{period} ) },
    );
    tool(
        $server,
        name        => 'waitlists',
        description => 'The children in line for each session or class, the longest line first: how many are waiting, how many have been offered a place, and how many offers end within a day. Counts only: no child or parent is named.',
        code        => sub ( $args, $x ) { { waitlists => Registry::DAO::AdminDashboard->waitlist_counts( $x->{db} ) } },
    );
    tool(
        $server,
        name         => 'upcoming_events',
        description  => 'The events on local dates from-to inclusive (at most 92 days), each dated and timed in its own location\'s zone, with its capacity and how many children are on its register.',
        input_schema => {
            type       => 'object',
            properties => {
                from => { type => 'string', pattern => $DATE, description => 'First local date, YYYY-MM-DD, inclusive.' },
                to   => { type => 'string', pattern => $DATE, description => 'Last local date, YYYY-MM-DD, inclusive.' },
            },
            required => [qw( from to )],
        },
        code => sub ( $args, $x ) {
            my ( $from, $to ) = map { my $t = eval { Time::Piece->strptime( $args->{$_}, '%Y-%m-%d' ) }; $t && $t->ymd eq $args->{$_} ? $t : undef } qw( from to );
            return $x->{tool}->text_result( 'from and to must be real dates, YYYY-MM-DD.', 1 ) unless $from && $to;
            return $x->{tool}->text_result( 'from must not be after to.', 1 ) if $from > $to;
            return $x->{tool}->text_result( 'The range may cover at most 92 days.', 1 ) if ( $to - $from )->days > 91;
            return { events => Registry::DAO::Event->in_range( $x->{db}, $from->ymd, $to->ymd ) };
        },
    );
}

1;

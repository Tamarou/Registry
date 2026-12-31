#!/usr/bin/env perl
# ABOUTME: Tests /admin/connections: a person sees and disconnects their own connected apps, and only theirs.
# ABOUTME: Connections are made through the real OAuth endpoints; revocation is checked with OAuthToken->authenticate.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Connector qw( connector_tenant connected_client );
use Registry::DAO::OAuthToken;
use Registry::DAO::User;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowRunStep;
use Test::Registry::Helpers qw( own_run_right );

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p   = connector_tenant( $dao, 'sacp' );
my $db  = $dao->connect_schema('sacp')->db;
my $tid = $p->{tenant}->id;
my $h   = { Host => 'sacp.localhost' };

sub as ($user) {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $user );
    return $t;
}
sub connect_as ($user) { connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $user ) }
sub grant_of ($c) { Registry::DAO::OAuthToken->authenticate( $db, $c->{access_token}, $tid )->grant_id }
sub works ($c)    { Registry::DAO::OAuthToken->authenticate( $db, $c->{access_token}, $tid ) ? 1 : 0 }

my $staff_conn = connect_as( $p->{staff} );
my $admin_conn = connect_as( $p->{admin} );

subtest 'staff and admins see their own connections and the connector URL' => sub {
    for my $who (qw( staff admin )) {
        as( $p->{$who} )->get_ok( '/admin/connections' => $h )->status_is(200)
          ->text_is( 'code' => 'http://sacp.localhost/mcp' )
          ->content_like(qr/To connect Claude, add a custom connector in claude\.ai with this URL:/)
          ->text_is( 'table.admin-table td strong' => 'Claude' )->content_like(qr/unverified/i)->content_like(qr/Read-only/);
    }
};

subtest 'each connection says what it reads' => sub {
    my $again = 'Connect again to let this app read your pages.';
    my $rows  = sub {
        return as( $p->{finance_staff} )->get_ok( '/admin/connections' => $h )->status_is(200)->tx->res->dom->find('.admin-table tbody tr')
            ->map( sub { $_->at('td:nth-child(2)')->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr } )->to_array;
    };
    connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{finance_staff} );
    is_deeply $rows->(), ["Figures only Read-only $again"], 'one that was made before says how it would read pages';
    connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{finance_staff}, 'registry:pages registry:read' );
    is_deeply $rows->(), [ 'Figures and pages Read-only', "Figures only Read-only $again" ], 'one that reads them does not';
};

subtest 'the list says which app can make changes' => sub {
    my $all    = 'registry:pages registry:read registry:write';
    my $person = Registry::DAO::User->create( $dao->db, { username => 'chooser', name => 'Chooser', user_type => 'staff', email => 'chooser@connector.test' } );
    join_tenant( $dao->db, $person, 'admin', 'sacp' );
    $dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'sacp', $person->id );
    my $role = sub ($to) { $dao->db->query( 'UPDATE registry.tenant_users SET role = ? WHERE tenant_id = ? AND user_id = ?', $to, $tid, $person->id ) };
    my $rows = sub {
        return as($person)->get_ok( '/admin/connections' => $h )->status_is(200)->tx->res->dom->find('.admin-table tbody tr')
            ->map( sub { $_->at('td:nth-child(2)')->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr } )->to_array;
    };
    connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $person, $all, $_ ) for qw( read write );
    is_deeply $rows->(), [ 'Figures and pages Can make changes', 'Figures and pages Read-only' ], 'one can, and the other only reads';
    $role->('staff');
    is_deeply $rows->(), [ 'Figures and pages Read-only It can make changes again if you become an admin.', 'Figures and pages Read-only' ],
      'neither can for a member of the staff, and it is said which could again';
    $role->('admin');
    is_deeply $rows->(), [ 'Figures and pages Can make changes', 'Figures and pages Read-only' ], 'and one can again for an admin';
};

subtest 'the dates of a connection stand under its name' => sub {
    my $used = connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $p->{admin} );
    my $app  = sub {
        my $row = as( $p->{admin} )->get_ok( '/admin/connections' => $h )->status_is(200)->tx->res->dom->at('.admin-table tbody tr');
        is $row->find('td')->size, 3, 'a row is the app, what it reads and the button';
        return $row->at('td .item-meta:last-child')->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr;
    };
    like $app->(), qr/\AConnected \d{4}-\d\d-\d\d, never used\z/, 'one that was not used says so';
    ok works($used), 'its token is used';
    like $app->(), qr/\AConnected \d{4}-\d\d-\d\d, last used \d{4}-\d\d-\d\d\z/, 'and then it says when';
};

subtest 'another person\'s connection is not listed' => sub {
    my $t = as( $p->{staff} );
    $t->get_ok( '/admin/connections' => $h )->status_is(200);
    is $t->tx->res->dom->find('form[action*="/revoke"]')->size, 1, 'one Disconnect form: staff sees only their own';
    $t->content_like( qr{/admin/connections/@{[ grant_of($staff_conn) ]}/revoke} )
      ->content_unlike( qr{/admin/connections/@{[ grant_of($admin_conn) ]}/revoke} );
};

subtest 'disconnect revokes the grant: its token is refused at /mcp' => sub {
    my $c = connect_as( $p->{staff} );
    ok works($c), 'the token works before';
    my $t = as( $p->{staff} );
    $t->post_ok( '/admin/connections/' . grant_of($c) . '/revoke' => $h )->status_is(302)
      ->header_like( Location => qr{/admin/connections$} );
    ok !works($c), 'the token is refused after';
    $t->get_ok( '/admin/connections' => $h )->content_like(qr/Claude is disconnected\./);
    is $t->tx->res->dom->find('form[action*="/revoke"]')->size, 1, 'and it is gone from the list';
};

subtest 'a person cannot disconnect someone else\'s grant' => sub {
    my $t = as( $p->{staff} );
    $t->post_ok( '/admin/connections/' . grant_of($admin_conn) . '/revoke' => $h )->status_is(302);
    $t->get_ok( '/admin/connections' => $h )->content_like(qr/That connection was not found\./);
    ok works($admin_conn), 'the admin\'s token still works';
    $t->post_ok( '/admin/connections/not-a-uuid/revoke' => $h )->status_is(302);
    $t->get_ok( '/admin/connections' => $h )->status_is(200)->content_like(qr/That connection was not found\./);
    $t->post_ok( '/admin/connections/00000000-0000-0000-0000-000000000000/revoke' => $h )->status_is(302);
    $t->get_ok( '/admin/connections' => $h )->content_like(qr/That connection was not found\./);
};

subtest 'a client name containing HTML is escaped' => sub {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->post_ok( '/oauth/register' => $h => json => { client_name => '<script>alert(1)</script>', redirect_uris => ['https://claude.ai/api/mcp/auth_callback'] } )
      ->status_is(201);
    my $client_id = $t->tx->res->json('/client_id');
    authenticate_as( $t, $p->{admin} );
    my $code = Test::Registry::Connector::authorize_code( $t, 'sacp.localhost', $client_id, 'https://claude.ai/api/mcp/auth_callback', 'v' x 43 );
    $t->post_ok( '/oauth/token' => $h => form => { grant_type => 'authorization_code', code => $code,
        redirect_uri => 'https://claude.ai/api/mcp/auth_callback', client_id => $client_id, code_verifier => 'v' x 43 } )->status_is(200);
    as( $p->{admin} )->get_ok( '/admin/connections' => $h )->status_is(200)
      ->content_unlike(qr{<script>alert\(1\)</script>})->content_like(qr{&lt;script&gt;alert\(1\)&lt;/script&gt;});
};

subtest 'a grant at another tenant is neither listed nor revocable here' => sub {
    my $other = connector_tenant( $dao, 'othertenant' );
    my $who   = $p->{staff};
    Test::Registry::Helpers::join_tenant( $dao->db, $who, 'staff', 'othertenant' );
    $dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'othertenant', $who->id );
    my $odb = $dao->connect_schema('othertenant')->db;
    my $oc  = connected_client( Test::Registry::Mojo->new('Registry'), 'othertenant.localhost', $who );
    my $og  = Registry::DAO::OAuthToken->authenticate( $odb, $oc->{access_token}, $other->{tenant}->id )->grant_id;
    my $t   = as($who);
    $t->get_ok( '/admin/connections' => $h )->status_is(200)->content_unlike(qr/\Q$og\E/);
    $t->post_ok( "/admin/connections/$og/revoke" => $h )->status_is(302);
    $t->get_ok( '/admin/connections' => $h )->content_like(qr/That connection was not found\./);
    ok Registry::DAO::OAuthToken->authenticate( $odb, $oc->{access_token}, $other->{tenant}->id ), 'the other tenant\'s token still works';
};

subtest 'what each app did as you' => sub {
    my $workflow = Registry::DAO::Workflow->create( $db, { slug => 'glazing', name => 'Glaze <pots>', description => 'x' } );
    $workflow->add_step( $db, { slug => 'mix', label => 'Mix it', description => 'Mix the glaze' } );
    own_run_right( $db, $workflow );
    my $run = $workflow->new_run( $db, {} );
    my ( $one, $two, $theirs ) = map { connect_as( $p->{$_} ) } qw( admin admin staff );
    my $did = sub ( $who, $app, $outcome, $step = 'mix' ) {
        Registry::DAO::WorkflowRunStep->record( $db, { run_id => $run->id, step => $step, outcome => $outcome, by => { person => $p->{$who}->id, $app ? ( client => $app->{client_id} ) : () } } );
    };
    # Each app's list, by the address of its Disconnect button: a row is time, workflow, step and outcome.
    my $lists = sub ($who) {
        my $dom = as( $p->{$who} )->get_ok( '/admin/connections' => $h )->status_is(200)->tx->res->dom;
        return { map { $_->attr('data-grant') => $_->find('tbody tr')->map( sub { $_->find('td')->map( sub { $_->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr } )->to_array } )->to_array }
                $dom->find('section[data-grant]')->each };
    };
    is_deeply $lists->('admin')->{ grant_of($one) }, undef, 'an app that did nothing has no list';

    $did->( admin => $one, $_ ) for qw( refused stayed moved failed );
    $did->( admin => $one, 'moved', 'a-step-that-is-gone' );
    $did->( admin => undef, 'failed' );      # in a browser
    $did->( staff => $theirs, 'refused' );
    $did->( staff => $one,    'refused' );    # the same app, for somebody else
    $did->( admin => $two, 'stayed' );
    my $shown = $lists->('admin');
    my $rows  = $shown->{ grant_of($one) };
    is_deeply [ map { [ $_->@[ 1 .. 3 ] ] } @$rows ], [ [ 'Glaze <pots>', 'a-step-that-is-gone', 'Moved on' ], map { [ 'Glaze <pots>', 'Mix it', $_ ] } 'Failed', 'Moved on', 'Stayed', 'Refused' ],
        'the newest first, by the label of the step, and how each ended';
    like $rows->[0][0], qr/\A\d{4}-\d\d-\d\d \d\d:\d\d UTC\z/, 'and when';
    is_deeply [ map { $_->[3] } $shown->{ grant_of($two) }->@* ], ['Stayed'], 'the other app has its own';
    is scalar keys %$shown, 2, 'and nobody else\'s is there';
    is_deeply [ map { $_->[3] } $lists->('staff')->{ grant_of($theirs) }->@* ], ['Refused'], 'who sees their own';

    $did->( admin => $one, 'moved' ) for 1 .. 50;
    $rows = $lists->('admin')->{ grant_of($one) };
    is_deeply [ map { $_->[3] } @$rows ], [ ('Moved on') x 50 ], 'the last 50';

    # An app that is disconnected keeps its list, under the others, and only for the person that it acted for.
    my $gone = sub ($who) {
        return as( $p->{$who} )->get_ok( '/admin/connections' => $h )->status_is(200)->tx->res->dom->find('section[data-client]')
            ->map( sub { [ $_->attr('data-client'), $_->at('h2')->text, $_->at('p')->text =~ s/\s+/ /gr, $_->find('tbody tr')->size ] } )->to_array;
    };
    my $says = 'Disconnected. Its latest steps, the newest first, 50 at most.';
    is_deeply $gone->('admin'), [], 'none is disconnected yet';
    my @grants = map { grant_of($_) } $one, $two;
    as( $p->{admin} )->post_ok( "/admin/connections/$grants[0]/revoke" => $h )->status_is(302);
    is_deeply $gone->('admin'), [ [ $one->{client_id}, 'What Claude did as you', $says, 50 ] ], 'a disconnected app is still there with what it did';
    is_deeply [ sort keys $lists->('admin')->%* ], [ $grants[1] ], '... and not among those that are connected';
    is_deeply [ map { $_->[3] } $gone->('staff')->@* ], [1], 'who sees what it did as them, and no more';
    is_deeply [ sort map { $_->{client_id} } Registry::DAO::WorkflowRunStep->clients_of( $db, $p->{staff}->id )->@* ], [ sort map { $_->{client_id} } $one, $theirs ], '... and nobody is even asked about the apps of another';
    as( $p->{admin} )->post_ok( "/admin/connections/$_/revoke" => $h ) for map { $_->{grant_id} } Registry::DAO::OAuthToken->grants_for_user( $db, $p->{admin}->id )->@*;
    is_deeply [ map { $_->[0] } $gone->('admin')->@* ], [ $one->{client_id}, $two->{client_id} ], 'also when none is connected, the last to do something first';
    $db->query( 'UPDATE oauth_clients SET client_name = ? WHERE id = ?', 'An <app>', $two->{client_id} );
    is $gone->('admin')->[1][1], 'What An <app> did as you', 'by the name that it registered with, as text';
};

subtest 'parents are refused the screen' => sub {
    as( $p->{parent} )->get_ok( '/admin/connections' => $h )->status_is(403);
    as( $p->{parent} )->post_ok( '/admin/connections/' . grant_of($staff_conn) . '/revoke' => $h )->status_is(403);
    ok works($staff_conn), 'and nothing was revoked';
};

done_testing;

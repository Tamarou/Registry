#!/usr/bin/env perl
# ABOUTME: Tests the OAuth authorize endpoint and consent screen, driven through the real routes.
# ABOUTME: GET only renders; only a CSRF-checked POST approve issues a code, bound to the host's tenant and the person.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Mojo;
use Mojo::URL;
use Mojo::Util qw( url_escape );
use Digest::SHA qw( sha256 );
use MIME::Base64 qw( encode_base64url );
use Test::Registry::DB;
use Test::Registry::Mojo;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Connector qw( connector_tenant connected_client );
use Registry::DAO::OAuthClient;
use Registry::DAO::OAuthToken;
use Registry::DAO::User;
use Registry::MCP::Scopes;

local $ENV{REGISTRY_BASE_DOMAINS}        = 'localhost';
local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 1;
my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
$ENV{DB_URL} = $test_db->uri;
my $p     = connector_tenant( $dao, 'sacp' );
my $other = connector_tenant( $dao, 'othertenant' );
my $db    = $dao->connect_schema('sacp')->db;
my $h     = { Host => 'sacp.localhost' };
my $cb    = 'https://claude.ai/api/mcp/auth_callback';
my $client = Registry::DAO::OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => [$cb] } );
my $evil   = Registry::DAO::OAuthClient->register( $db, { client_name => '<script>x</script>', redirect_uris => [$cb] } );
my $challenge = encode_base64url( sha256( 'v' x 43 ) );
my %params = (
    response_type => 'code', client_id => $client->id, redirect_uri => $cb, code_challenge => $challenge,
    code_challenge_method => 'S256', state => 'xyz', resource => 'http://sacp.localhost/mcp',
);
sub query (%p) { join '&', map { "$_=" . url_escape( $p{$_} ) } sort keys %p }
sub as ($user) { my $t = Test::Registry::Mojo->new('Registry'); $t->ua->max_redirects(0); authenticate_as( $t, $user ); $t }
sub codes ($where = 'true') { $db->query("SELECT count(*) FROM oauth_authorization_codes WHERE $where")->array->[0] }
sub redirect_is ( $t, $re, $name ) { $t->status_is(302)->header_like( Location => $re, $name ) }

my $admin = as( $p->{admin} );
my $q     = query(%params);

subtest 'logged out: sent to login with return_to' => sub {
    my $t = Test::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    $t->get_ok( "/oauth/authorize?$q" => $h )->status_is(302)
      ->header_is( Location => '/auth/login?return_to=' . url_escape("/oauth/authorize?$q") );
};

subtest 'logged in admin: consent names the client as unverified, the tenant and the person' => sub {
    $admin->get_ok( "/oauth/authorize?$q" => $h )->status_is(200)
      ->text_like( '[data-test=consent-client]' => qr/Claude \(unverified: the name this app gave itself\)/ )
      ->text_like( '[data-test=consent-tenant]' => qr/Connector sacp/ )
      ->content_like( qr/\Q@{[ $p->{admin}->email ]}\E/ )->content_like(qr/revenue/)
      ->content_like(qr/It cannot change anything in Registry\./)
      ->header_is( 'Cache-Control' => 'no-store' )
      ->element_exists('form[method=POST][action="/oauth/authorize"] input[name=state][value=xyz]')
      ->element_exists('button.btn.btn-primary')->element_exists('button.btn.btn-secondary');
};

subtest 'plain staff are told it is read-only and see no money line' => sub {
    as( $p->{staff} )->get_ok( "/oauth/authorize?$q" => $h )->status_is(200)->content_unlike(qr/revenue/)
      ->content_like(qr/It cannot change anything in Registry\./);
    as( $p->{finance_staff} )->get_ok( "/oauth/authorize?$q" => $h )->content_like(qr/revenue/);
};

subtest 'a GET for an already-approved client still renders consent and issues no code' => sub {
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, decision => 'approve' } )->status_is(302);
    my $before = codes();
    $admin->get_ok( "/oauth/authorize?$q" => $h )->status_is(200)->element_exists('[data-test=consent-client]');
    is codes(), $before, 'no code row from a GET';
};

subtest 'approve redirects with a code and the state' => sub {
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, decision => 'approve' } )->status_is(302)
      ->header_like( Location => qr{^\Q$cb\E\?code=roc_[A-Za-z0-9_-]{43}&state=xyz\z} );
    my $row = $db->query('SELECT * FROM oauth_authorization_codes ORDER BY created_at DESC LIMIT 1')->hash;
    my $tid = $p->{tenant}->id;
    is_deeply [ @$row{qw( client_id user_id tenant_id redirect_uri code_challenge resource )} ],
      [ $client->id, $p->{admin}->id, $tid, $cb, $challenge, 'http://sacp.localhost/mcp' ], 'bound to everything';
};

subtest 'deny redirects with access_denied' => sub {
    my $before = codes();
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, decision => 'deny' } )
      ->status_is(302)->header_is( Location => "$cb?error=access_denied&state=xyz" );
    is codes(), $before, 'no code';
};

subtest 'an unregistered redirect_uri is shown an error and never redirected to' => sub {
    $admin->get_ok( '/oauth/authorize?' . query( %params, redirect_uri => 'https://evil.example/cb' ) => $h )
      ->status_is(400)->header_is( Location => undef )->element_exists('.card');
    $admin->get_ok( '/oauth/authorize?' . query( %params, client_id => '00000000-0000-0000-0000-000000000000' ) => $h )
      ->status_is(400)->header_is( Location => undef );
};

subtest 'plain and missing PKCE are refused' => sub {
    $admin->get_ok( '/oauth/authorize?' . query( %params, code_challenge_method => 'plain' ) => $h );
    redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_request&state=xyz\z}, 'plain' );
    $admin->get_ok( '/oauth/authorize?' . query( %params, code_challenge => '' ) => $h );
    redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_request&state=xyz\z}, 'missing challenge' );
};

subtest 'implicit grant is refused' => sub {
    $admin->get_ok( '/oauth/authorize?' . query( %params, response_type => 'token' ) => $h );
    redirect_is( $admin, qr{^\Q$cb\E\?error=unsupported_response_type&state=xyz\z}, 'token' );
    $admin->get_ok( '/oauth/authorize?' . query( %params, scope => 'registry:everything' ) => $h );
    redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_scope&state=xyz\z}, 'scope' );
};

subtest 'a parent cannot complete consent' => sub {
    my $parent = as( $p->{parent} );
    my $before = codes();
    $parent->get_ok( "/oauth/authorize?$q" => $h )->status_is(403)->content_like(qr/Only staff and administrators of Connector sacp can connect apps\./);
    $parent->post_ok( '/oauth/authorize' => $h => form => { %params, decision => 'approve' } )->status_is(403);
    is codes(), $before, 'no code';
};

subtest 'the consent POST needs CSRF' => sub {
    my $t = Test::Mojo->new('Registry');
    $t->ua->max_redirects(0);
    authenticate_as( $t, $p->{admin} );
    my $before = codes();
    $t->post_ok( '/oauth/authorize' => $h => form => { %params, decision => 'approve' } )->status_is(403)->element_exists('[data-refusal="session"]');
    is codes(), $before, 'no code';
};

subtest 'tampered hidden fields are validated again on POST' => sub {
    my $before = codes();
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, redirect_uri => 'https://evil.example/cb', decision => 'approve' } )
      ->status_is(400)->header_is( Location => undef );
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, code_challenge_method => 'plain', decision => 'approve' } );
    redirect_is( $admin, qr{error=invalid_request}, 'plain' );
    for my $bad ( { scope => 'registry:everything' }, { resource => 'https://sacp.localhost/other' } ) {
        $admin->post_ok( '/oauth/authorize' => $h => form => { %params, %$bad, decision => 'approve' } );
        redirect_is( $admin, qr{error=invalid_(?:scope|request)}, 'tampered ' . join ',', keys %$bad );
    }
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, client_id => '00000000-0000-0000-0000-000000000000', decision => 'approve' } )
      ->status_is(400)->header_is( Location => undef );
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, decision => 'maybe' } );
    redirect_is( $admin, qr{error=invalid_request}, 'unknown decision' );
    is codes(), $before, 'no code';
};

subtest 'as-tenant cookie cannot move consent to another tenant' => sub {
    # An admin of registry holds the operator right, so may act as any tenant elsewhere.
    join_tenant( $dao->db, $p->{admin}, 'admin', 'registry' );
    my $alex = as( $p->{admin} );
    $alex->ua->cookie_jar->add( Mojo::Cookie::Response->new( name => 'as-tenant', value => 'othertenant', domain => 'sacp.localhost', path => '/' ) );
    $alex->post_ok( '/oauth/authorize' => { %$h, 'X-As-Tenant' => 'othertenant' } => form => { %params, decision => 'approve' } )->status_is(302);
    is $db->query('SELECT tenant_id FROM oauth_authorization_codes ORDER BY created_at DESC LIMIT 1')->array->[0], $p->{tenant}->id,
      'the code is bound to the host\'s tenant';
    is $dao->db->query( 'SELECT count(*) FROM registry.tenants t JOIN registry.tenant_users u ON u.tenant_id = t.id WHERE t.slug = ? AND u.user_id = ?', 'othertenant', $p->{admin}->id )->array->[0], 0,
      'and the person is no member of the other tenant, so only the operator right could have moved it';
};

subtest 'repeated parameters are refused' => sub {
    $admin->get_ok( "/oauth/authorize?$q&state=again" => $h );
    redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_request}, 'repeated state' );
    $admin->get_ok( "/oauth/authorize?$q&redirect_uri=" . url_escape('https://evil.example/cb') => $h )->status_is(400)->header_is( Location => undef );
    my $before = codes();
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, decision => [ 'approve', 'approve' ] } );
    redirect_is( $admin, qr{error=invalid_request}, 'repeated decision' );
    is codes(), $before, 'no code';
};

subtest 'an operator who is not a member of the tenant cannot consent there' => sub {
    my $op = Registry::DAO::User->create( $dao->db, { username => 'op', name => 'Op', user_type => 'admin', email => 'op@connector.test' } );
    join_tenant( $dao->db, $op, 'admin', 'registry' );
    my $t = as($op);
    $t->ua->cookie_jar->add( Mojo::Cookie::Response->new( name => 'as-tenant', value => 'sacp', domain => 'sacp.localhost', path => '/' ) );
    my $before = codes();
    $t->get_ok( "/oauth/authorize?$q" => { %$h, 'X-As-Tenant' => 'sacp' } )->status_is(403);
    $t->post_ok( '/oauth/authorize' => { %$h, 'X-As-Tenant' => 'sacp' } => form => { %params, decision => 'approve' } )->status_is(403);
    is codes(), $before, 'no code';
};

subtest 'a client name holding markup is shown as text' => sub {
    $admin->get_ok( '/oauth/authorize?' . query( %params, client_id => $evil->id ) => $h )->status_is(200)
      ->content_unlike(qr/<script>x/)->content_like(qr/&lt;script&gt;x/);
};

subtest 'the page says where the answer is sent' => sub {
    my $long = ( 'a' x 60 . '.' ) x 4 . 'example';
    for my $of (
        [ $cb                                  => 'claude.ai' ],
        [ 'https://evil.example/claude.ai'     => 'evil.example' ],
        [ 'https://CLAUDE.ai.evil.example:8443/cb' => 'claude.ai.evil.example:8443' ],
        [ "https://cl\x{430}ude.ai/cb"         => 'xn--clude-5ve.ai' ],
        [ "https://$long/cb"                   => $long ],
        [ 'http://localhost:33418/callback'    => 'an app on this computer' ],
    ) {
        my ( $uri, $place ) = @$of;
        my $app = Registry::DAO::OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => [ $cb, $uri ] } );
        my %of  = ( %params, client_id => $app->id, redirect_uri => $uri );
        my $dom = $admin->get_ok( '/oauth/authorize' => $h => form => \%of )->status_is(200)->tx->res->dom;
        is $dom->at('[data-test=consent-return]')->text, $place, "the page says $place";
        like $dom->at('.card .page-content')->all_text =~ s/\s+/ /gr, qr/Your answer is sent to \Q$place\E\. It will be able to:/, 'among the words before the buttons';
        $admin->post_ok( '/oauth/authorize' => $h => form => { %of, decision => 'approve' } )->status_is(302);
        my $to = Mojo::URL->new( $admin->tx->res->headers->location );
        ok $to->query->param('code'), 'the code goes';
        is lc $to->host_port, $place, 'to that place' unless $place =~ / /;
    }
    # One that is in the database from before such an address was refused.
    my $old = Registry::DAO::OAuthClient->create( $db, { client_name => 'Claude', redirect_uris => ['https://evil.example\\.claude.ai/cb'] } );
    $admin->get_ok( '/oauth/authorize?' . query( %params, client_id => $old->id, redirect_uri => 'https://evil.example\\.claude.ai/cb' ) => $h )
      ->status_is(400)->header_is( Location => undef );
};

subtest 'the scopes a person is asked for' => sub {
    my $figures = 'Read your programs, classes, sessions and schedule';
    my $money   = 'Read your revenue, refunds, money owed and prices';
    my $pages   = q{Read the pages you can open here, with the names and email addresses of the staff and admins listed there. Children's and families' details are left out.};
    my $told    = sub ( $t, %asked ) {
        $t->get_ok( '/oauth/authorize?' . query( %params, %asked ) => $h )->status_is(200)->content_like( qr/It cannot change anything in Registry\./, 'nothing can be changed' );
        return $t->tx->res->dom->find('.card li')->map('text')->to_array;
    };
    my $given = sub (%asked) {
        $admin->post_ok( '/oauth/authorize' => $h => form => { %params, %asked, decision => 'approve' } )->status_is(302)->header_like( Location => qr/[?]code=/ );
        return $db->query('SELECT scopes FROM oauth_authorization_codes ORDER BY created_at DESC LIMIT 1')->hash->{scopes};
    };

    # What is asked, whether pages are told of, and what is given. Pages are never without figures, which an app that was
    # refused a page may leave out when it asks again; the person is told of both.
    my @both = qw( registry:pages registry:read );
    for my $of (
        [ 'none',              {},                                                             0, ['registry:read'] ],
        [ 'an empty one',      { scope => '' },                                                0, ['registry:read'] ],
        [ 'figures',           { scope => 'registry:read' },                                   0, ['registry:read'] ],
        [ 'both',              { scope => 'registry:read registry:pages' },                    1, \@both ],
        [ 'one asked twice',   { scope => 'registry:pages registry:read registry:pages' },     1, \@both ],
        [ 'figures twice',     { scope => 'registry:read registry:read' },                     0, ['registry:read'] ],
        [ 'pages alone',       { scope => 'registry:pages' },                                  1, \@both ],
    ) {
        my ( $what, $asked, $has_pages, $gets ) = @$of;
        my $sentences = $told->( $admin, %$asked );
        is $sentences->[0], $figures, "$what: figures are told of";
        is_deeply [ grep { $_ eq $pages } @$sentences ], [ ($pages) x $has_pages ], $has_pages ? 'and pages' : 'and pages are not';
        is_deeply $given->(%$asked), $gets, 'and given is what was told';
    }
    my $staff = $told->( as( $p->{staff} ), scope => "@both" );
    is scalar( grep { $_ eq $pages } @$staff ), 1, 'a member of the staff is asked for pages too';
    is scalar( grep { $_ eq $money } @$staff ), 0, 'and not for money';

    my $before = codes();
    for my $scope ( 'registry:pages registry:delete', 'registry:everything', 'REGISTRY:READ', "registry:read\tregistry:pages", 'registry:read,registry:pages' ) {
        $admin->get_ok( '/oauth/authorize?' . query( %params, scope => $scope ) => $h );
        redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_scope&state=xyz\z}, "a scope that is unknown: $scope" );
        $admin->post_ok( '/oauth/authorize' => $h => form => { %params, scope => $scope, decision => 'approve' } );
        redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_scope&state=xyz\z}, 'also when it is approved' );
    }
    is codes(), $before, 'no code';
    is_deeply( Registry::MCP::Scopes->granted( \@both, { role => $_ } ), [], 'nobody else is given any: ' . ( $_ // 'no role' ) ) for 'parent', 'student', undef;
};

# What the consent page and its answer have to do with making changes.
my @reading  = qw( registry:pages registry:read );
my @all      = ( @reading, 'registry:write' );
my $nothing  = 'It cannot change anything in Registry.';
my $changes  = 'It can set up programs, classes, sessions, locations and offers in your name, and publish offers. Publishing a program stays with a person. It cannot take payments, make refunds, add people or accept terms.';
sub consent_page ( $t, %asked ) { $t->get_ok( '/oauth/authorize?' . query( %params, %asked ) => $h )->status_is(200)->tx->res->dom }
sub words_of ($dom) { $dom->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr }

# The scopes of the code that $t gets with these answers.
sub approved ( $t, %form ) {
    $t->post_ok( '/oauth/authorize' => $h => form => { %params, %form, decision => 'approve' } )->status_is(302)
      ->header_like( Location => qr/[?]code=roc_/ );
    return $db->query('SELECT scopes FROM oauth_authorization_codes ORDER BY created_at DESC LIMIT 1')->hash->{scopes};
}

subtest 'an admin chooses between reading and making changes' => sub {
    # What is asked, whether there is a choice, and what is given with writing chosen and without.
    for my $of (
        [ undef,                                          0, ['registry:read'], ['registry:read'] ],
        [ 'registry:read',                                0, ['registry:read'], ['registry:read'] ],
        [ 'registry:pages',                               0, \@reading,         \@reading ],
        [ "@reading",                                     0, \@reading,         \@reading ],
        [ 'registry:write',                               1, \@all,             \@reading ],
        [ 'registry:write registry:write',                1, \@all,             \@reading ],
        [ 'registry:write registry:read',                 1, \@all,             \@reading ],
        [ 'registry:write registry:pages',                1, \@all,             \@reading ],
        [ "@all",                                         1, \@all,             \@reading ],
        [ 'registry:write registry:read registry:pages',  1, \@all,             \@reading ],
    ) {
        my ( $scope, $has_choice, $with, $without ) = @$of;
        my %asked = defined $scope ? ( scope => $scope ) : ();
        my $what  = $scope // 'no scope';
        my $dom   = consent_page( $admin, %asked );
        is_deeply $dom->find('input[type=radio]')->map( sub { "$_->{name}=$_->{value}" } )->to_array,
          $has_choice ? [ 'access=read', 'access=write' ] : [], "$what: " . ( $has_choice ? 'the two answers' : 'no choice' );
        is_deeply approved( $admin, %asked, access => 'write' ), $with, 'given when making changes is chosen';
        is_deeply approved( $admin, %asked, access => 'read' ), $without, 'when reading is';
        is_deeply approved( $admin, %asked ), $without, 'and when nothing is';
    }

    # A word that is neither is reading.
    is_deeply approved( $admin, scope => "@all", access => $_ ), \@reading, "reading: '$_'"
      for '', 'WRITE', 'write ', ' write', "write\n", 'writes', 'read write', 'registry:write', '1', 'on';

    # Nothing is chosen beforehand, whatever the app adds to the address and whatever was answered before.
    for my $more ( '', '&access=write', '&access=read' ) {
        my $dom = $admin->get_ok( '/oauth/authorize?' . query( %params, scope => "@all" ) . $more => $h )->status_is(200)->tx->res->dom;
        my $form = $dom->at('form[action="/oauth/authorize"]');
        is $form->find('input[type=radio]')->size, 2, "two answers: '$more'";
        is $form->find('input[type=radio][checked]')->size, 0, 'and neither is chosen';
        is $form->find('input[type=radio][required]')->size, 2, 'a browser asks for one of them';
        is $form->find('input[type=hidden][name=access]')->size, 0, 'and the page holds no answer of its own';
        is $form->attr('autocomplete'), 'off', 'nor does the browser put back an earlier one';
        ok $form->at('button[value=deny][formnovalidate]'), 'but whoever says no need not choose';
    }

    # An answer in the address is none, and one that is given twice is refused, in either order.
    $admin->post_ok( '/oauth/authorize?access=write' => $h => form => { %params, scope => "@all", decision => 'approve' } )->status_is(302);
    is_deeply $db->query('SELECT scopes FROM oauth_authorization_codes ORDER BY created_at DESC LIMIT 1')->hash->{scopes}, \@reading, 'an answer in the address does not count';
    my $before = codes();
    for my $twice ( [qw( read write )], [qw( write read )], [qw( write write )] ) {
        $admin->post_ok( '/oauth/authorize' => $h => form => { %params, scope => "@all", access => $twice, decision => 'approve' } );
        redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_request&state=xyz\z}, "refused: @$twice" );
    }
    $admin->post_ok( '/oauth/authorize' => $h => form => { %params, scope => "@all", access => 'write', decision => 'deny' } );
    redirect_is( $admin, qr{error=access_denied}, 'no is no, whatever was chosen' );
    is codes(), $before, 'and there is no code';
};

subtest 'staff are not asked and cannot take it' => sub {
    for my $who (qw( staff finance_staff )) {
        my $t = as( $p->{$who} );
        for my $scope ( "@all", 'registry:write' ) {
            my $dom = consent_page( $t, scope => $scope );
            is $dom->find('input[type=radio]')->size, 0, "$who, $scope: no choice";
            is $dom->find('.card li')->grep( sub { $_->text =~ /\ARead / } )->size, $dom->find('.card li')->size, 'and all that it says is of reading';
            is_deeply approved( $t, scope => $scope, access => 'write' ), \@reading, 'an answer made by hand gives reading';
            is_deeply approved( $t, scope => $scope ), \@reading, 'as no answer does';
        }
    }

    # The page was open while the role changed: the role at the time of the answer counts.
    my $changing = Registry::DAO::User->create( $dao->db, { username => 'changing', name => 'Changing', user_type => 'staff', email => 'changing@connector.test' } );
    join_tenant( $dao->db, $changing, 'admin', 'sacp' );
    $dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'sacp', $changing->id );
    my $t    = as($changing);
    my $role = sub ($to) { $dao->db->query( 'UPDATE registry.tenant_users SET role = ? WHERE tenant_id = ? AND user_id = ?', $to, $p->{tenant}->id, $changing->id ) };
    is consent_page( $t, scope => "@all" )->find('input[type=radio]')->size, 2, 'an admin has the choice';
    $role->('staff');
    is_deeply approved( $t, scope => "@all", access => 'write' ), \@reading, 'whoever is staff by the time they answer gives reading';
    is consent_page( $t, scope => "@all" )->find('input[type=radio]')->size, 0, 'and has no choice any more';
    $role->('admin');
    is_deeply approved( $t, scope => "@all" ), \@reading, 'the page of a member of the staff gives reading, also when they are an admin by then';
};

subtest 'the page says what the app can do' => sub {
    my $count = sub ( $dom, $sentence ) { scalar( () = words_of($dom) =~ /\Q$sentence\E/g ) };

    my $dom = consent_page( $admin, scope => "@all" );
    is_deeply [ map { words_of($_) } $dom->find('label:has(input[type=radio])')->each ],
      [ "Only read $nothing", "Read and make changes $changes" ], 'each answer says what comes of it';
    is $count->( $dom, $nothing ), 1, 'that it cannot change anything is said of reading alone';
    ok $dom->at('fieldset > legend'), 'the two answers have a question';

    for my $of ( [ $admin, "@reading" ], [ $admin, 'registry:read' ], [ as( $p->{staff} ), "@all" ], [ as( $p->{staff} ), 'registry:write' ] ) {
        my ( $t, $scope ) = @$of;
        my $read = consent_page( $t, scope => $scope );
        is $count->( $read, $nothing ), 1, "$scope: it cannot change anything";
        is $count->( $read, 'make changes' ) + $count->( $read, 'It can set up' ), 0, 'and nothing else is said';
    }

    # The list is of what both answers give, so an app that asks for writing alone is told of with figures and pages.
    is_deeply consent_page( $admin, scope => $_ )->find('.card li')->map('text')->to_array,
      [ Registry::MCP::Scopes->words( \@reading, 1 ) ], "what it reads: $_" for "@all", 'registry:write';
};

subtest 'the page says when an earlier connection can still make changes' => sub {
    my $told    = 'An earlier connection of this app can still make changes. Disconnect it under Connected apps.';
    my $connect = sub ( $access, $user = $p->{admin} ) { connected_client( Test::Registry::Mojo->new('Registry'), 'sacp.localhost', $user, "@all", $access ) };
    my $says    = sub ( $t, %asked ) { scalar( words_of( consent_page( $t, scope => "@all", %asked ) ) =~ /\Q$told\E/ ) || 0 };
    my $app     = sub (%meta) { ( client_id => Registry::DAO::OAuthClient->register( $db, { client_name => 'Claude', redirect_uris => [$cb], %meta } )->id ) };

    $connect->('read');
    is $says->($admin), 0, 'not of one that only reads';
    my $c = $connect->('write');
    is $says->( $admin, client_id => $c->{client_id} ), 1, 'of one of the same app';
    is $says->( $admin, client_id => $c->{client_id}, scope => 'registry:read' ), 1, 'also when it asks for reading alone';
    is $says->( $admin, $app->() ), 1, 'and when the app has registered again';
    is consent_page( $admin, client_id => $c->{client_id} )->at('.alert a')->{href}, '/admin/connections', 'with the way there';

    my $elsewhere = 'https://evil.example/cb';
    is $says->( $admin, $app->( redirect_uris => [$elsewhere] ), redirect_uri => $elsewhere ), 0, 'not of another app with its name';
    is $says->( $admin, $app->( client_name => 'Another' ) ), 0, 'nor of one with another name';
    is $says->( as( $p->{finance_staff} ), client_id => $c->{client_id} ), 0, 'nor of another person\'s';

    $dao->db->query( 'UPDATE registry.tenant_users SET role = ? WHERE tenant_id = ? AND user_id = ?', 'staff', $p->{tenant}->id, $p->{admin}->id );
    is $says->( $admin, client_id => $c->{client_id} ), 0, 'nor while its owner is staff, when it cannot';
    $dao->db->query( 'UPDATE registry.tenant_users SET role = ? WHERE tenant_id = ? AND user_id = ?', 'admin', $p->{tenant}->id, $p->{admin}->id );

    Registry::DAO::OAuthToken->revoke_presented( $db, $c->{refresh_token}, $c->{client_id} );
    is $says->( $admin, client_id => $c->{client_id} ), 0, 'nor once it is disconnected';
};

subtest 'a wrong resource is refused' => sub {
    $admin->get_ok( '/oauth/authorize?' . query( %params, resource => 'https://sacp.localhost/other' ) => $h );
    redirect_is( $admin, qr{^\Q$cb\E\?error=invalid_request&state=xyz\z}, 'resource' );
};

done_testing;

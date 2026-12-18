# ABOUTME: Test helper: every audience a page can have (platform admin, each tenant role, visitors), each signed in
# ABOUTME: on its own host, and what each gets at a path. Shared by the reach and coverage tests.
use 5.42.0;
use Object::Pad;

class Test::Registry::Audiences {
    use Test::Registry::Mojo;
    use Test::Registry::Helpers qw( authenticate_as );
    use Test::Registry::SoloVersion qw( accept_solo );
    use Registry::DAO::Tenant;
    use Registry::DAO::User;

    field $db :param;
    field $slug :param :reader = 'orphan_tenant';

    field $tenant :reader;
    field $platform_host :reader = 'localhost';
    field $tenant_host :reader;
    field @audiences;    # [ who, user, host ]
    field %client;       # who => signed-in Test::Mojo, kept: each app holds its own database pool
    field %answer;       # who => path => answer

    ADJUST {
        my $alex = Registry::DAO::Tenant->platform($db)->primary_user($db);
        $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Orphan Tenant', slug => $slug, users => [] } );
        accept_solo( $db, $tenant );
        my %on_tenant;
        for my $role (qw( admin staff parent student )) {
            $on_tenant{$role} = Registry::DAO::User->create( $db,
                { username => "${slug}_$role", name => "Tenant \u$role", user_type => $role, email => "$role\@$slug.test" } );
            $tenant->add_user( $db, $on_tenant{$role}, 0, $role );
            $db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $on_tenant{$role}->id );
        }
        $tenant_host = "$slug.localhost";
        @audiences = (
            [ 'platform admin',    $alex,               $platform_host ],
            [ 'tenant admin',      $on_tenant{admin},   $tenant_host ],
            [ 'tenant staff',      $on_tenant{staff},   $tenant_host ],
            [ 'tenant parent',     $on_tenant{parent},  $tenant_host ],
            [ 'tenant student',    $on_tenant{student}, $tenant_host ],
            [ 'visitor, platform', undef,               $platform_host ],
            [ 'visitor, tenant',   undef,               $tenant_host ],
        );
    }

    # [ who, user, host ] for each audience, platform admin first.
    method audiences { @audiences }

    # Each audience's name, in order.
    method names { map { $_->[0] } @audiences }

    # $who's signed-in client, which follows no redirect.
    method client ($who) {
        return $client{$who} //= do {
            my ($audience) = grep { $_->[0] eq $who } @audiences;
            my $t = Test::Registry::Mojo->new('Registry');
            $t->ua->max_redirects(0);
            authenticate_as( $t, $audience->[1] ) if $audience->[1];
            $t;
        };
    }

    # GET $path on $host with $t, as get_ok.
    method get_on ( $t, $host, $path, %headers ) { $t->get_ok( $path => { Host => $host, %headers } ) }

    # $who's answer at $path, asked once: { code, page } (page: the body is an HTML document), or
    # undef for a refusal or a sign-in redirect.
    method answer ( $who, $path ) {
        return $answer{$who}{$path} if exists $answer{$who}{$path};
        my ($audience) = grep { $_->[0] eq $who } @audiences;
        my $t = $self->client($who);
        $self->get_on( $t, $audience->[2], $path );
        my $res      = $t->tx->res;
        my $location = $res->headers->location // '';
        return $answer{$who}{$path} = undef
            if $res->code >= 400 || ( $res->is_redirect && $location =~ m{/auth/login} );
        return $answer{$who}{$path} = { code => $res->code, page => scalar( $res->body =~ /<html/i ) };
    }
}

1;

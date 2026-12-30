# ABOUTME: Test helper for runs that are carried out through the Claude connector: a tenant, its people's connections and browsers.
# ABOUTME: It calls /mcp as an app does, and counts what a call left in every table.
use 5.42.0;
use Object::Pad;

class Test::Registry::Conversation {
    use Mojo::JSON qw( encode_json );
    use Test::Mojo;
    use Test::More;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Offer;
    use Registry::DAO::Resource;
    use Registry::DAO::User;
    use Registry::WorkflowRunner;
    use Test::Registry::Connector qw( connector_tenant connected_client mcp );
    use Test::Registry::Fixtures;
    use Test::Registry::Helpers qw( authenticate_as import_all_workflows join_tenant );
    use Test::Registry::Mojo;
    use Test::Registry::SoloVersion qw( accept_solo );

    field $dao :param :reader;             # the platform's
    field $app :reader;
    field $t :reader;                      # what asks as claude.ai does: without a cookie or the token of a form
    field %who;                            # by name: host, token, client, user
    field @logged;
    field $hall :reader;                   # a location of the tenant "talks"
    field $made = 0;

    # The tenant "talks" has every workflow. Its people are admin, second, who is an admin too, reader, which is the admin with
    # a connection that only reads, and staff.
    ADJUST {
        import_all_workflows($dao);
        my $members = $self->add_tenant('talks');
        accept_solo( $dao, $members->{tenant} );
        my $second = Registry::DAO::User->create( $dao->db, { username => 'talks_second', name => 'Second', user_type => 'admin', email => 'second@talks.test' } );
        join_tenant( $dao->db, $second, 'admin', 'talks' );
        $dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'talks', $second->id );
        $hall = Test::Registry::Fixtures::create_location( $self->db, { name => 'Harbor Hall', slug => 'harbor-hall' } );

        $app = Test::Registry::Mojo->new('Registry')->app;
        $t   = Test::Mojo->new($app);
        $t->ua->max_redirects(0);
        $app->log->unsubscribe('message');
        $app->log->level('info');
        $app->log->on( message => sub ( $log, $level, @lines ) { push @logged, "$level: @lines" } );
        $self->connect( admin  => $members->{admin} );
        $self->connect( second => $second );
        $self->connect( reader => $members->{admin}, access => 'read' );
        $self->connect( staff  => $members->{staff}, access => undef );
    }

    method db ( $slug = 'talks' ) { return $dao->connect_schema($slug)->db }

    # A tenant that has the workflows, and no right to run one.
    method add_tenant ($slug) {
        my $members = connector_tenant( $dao, $slug );
        import_all_workflows( $dao->connect_schema($slug), rights => 0 );
        return $members;
    }

    # Gives $tenant the right to run the workflow $slug, $units times when that is said.
    method grant ( $tenant, $slug, $units = undef ) {
        my $right = Registry::DAO::Resource->find( $dao->db, { name => "run:$slug" } );
        my $offer = Registry::DAO::Offer->create( $dao->db, { name => 'Right ' . ++$made } )->draft( $dao->db, {
            resource_id => $right->id, price_cents => 0, units_per_acceptance => 1, per_booking_cap => 1,
            policies      => { refund => { kind => 'none' }, $units ? ( allowances => [ { resource => "run:$slug", units => $units } ] ) : () },
            conditions    => [], meters => [ { meter_key => 'workflow_runs', unit_price_cents => 0, currency => 'usd' } ],
            payment_plans => [ { id => 'one_time', kind => 'one_time' } ],
        } )->publish( $dao->db );
        return Registry::DAO::Entitlement->create( $dao->db,
            { holder_tenant_id => $tenant->id, offer_version_id => $offer->id, payment_plan_id => 'one_time', starts_at => '2026-01-01T00:00:00Z' } );
    }

    # A connection of $user, who is called $name from now on. access is write, read, or undef for an app that asks for no more.
    method connect ( $name, $user, %opt ) {
        my $access = exists $opt{access} ? $opt{access} : 'write';
        my $host   = ( $opt{tenant} // 'talks' ) . '.localhost';
        my $client = connected_client( Test::Registry::Mojo->new('Registry'), $host, $user, 'registry:pages registry:read' . ( $access ? ' registry:write' : '' ), $access );
        $who{$name} = { host => $host, token => $client->{access_token}, client => $client->{client_id}, user => $user };
        return;
    }
    method who ($name) { return $who{$name} }

    # The lines of the log since this was asked last.
    method logged () { my @lines = @logged; @logged = (); return @lines }
    method errors () { return grep {/^error: /} $self->logged }

    method call ( $name, $tool, $args = {}, $with = $t ) { return mcp( $with, $who{$name}->@{qw( host token )}, 'tools/call', { name => $tool, arguments => $args } ) }

    # What a tool gives.
    method given ( $name, $tool, $args = {}, $with = $t ) {
        my $r = $self->call( $name, $tool, $args, $with );
        ok $r->{result} && !$r->{result}{isError}, "$name: $tool answers" or diag encode_json($r);
        return $r->{result}{structuredContent};
    }

    # The sentence with which a tool refuses, which is all that there is in the answer.
    method refusal ( $name, $tool, $args = {}, $with = $t ) {
        my $r = $self->call( $name, $tool, $args, $with );
        ok $r->{result}{isError} && !$r->{result}{structuredContent}, "$name: $tool refuses" or diag encode_json($r);
        return $r->{result}{content}[0]{text};
    }

    method start ( $name, $slug, $with = $t ) { return $self->given( $name, 'start_run', { workflow => $slug }, $with ) }
    method status ( $name, $run ) { return $self->given( $name, 'run_status', { run => ref $run ? $run->{run} : $run } ) }

    # The arguments of submit_step that answer $at, an answer about a run.
    method answering ( $at, $answers, %more ) { return { $at->%{qw( run step state )}, answers => $answers, %more } }
    method submit ( $name, $at, $answers, %more ) { return $self->given( $name, 'submit_step', $self->answering( $at, $answers, %more ) ) }

    # Answers $at, and each step after it with the next of @answers, a hash or code that gives one. Gives the last answer.
    method talk ( $name, $at, @answers ) {
        for my $answers (@answers) {
            $at = $self->submit( $name, $at, ref $answers eq 'CODE' ? $answers->() : $answers );
            ok !$at->{errors}, 'and is taken' or diag encode_json($at);
        }
        return $at;
    }

    # A browser that $name is signed in with, and the address of a step for it.
    method browser ($name) {
        my $browser = Test::Registry::Mojo->new($app);
        $browser->ua->max_redirects(0);
        authenticate_as( $browser, $who{$name}{user} );
        return $browser;
    }
    method host ($name) { return { Host => $who{$name}{host} } }

    # Sends $form to the step at which the run of $at stands, and gives where that leads.
    method in_browser ( $name, $at, $form, $browser = $self->browser($name) ) {
        $browser->post_ok( "/$at->{workflow}/$at->{run}/$at->{step}" => $self->host($name) => form => {%$form} );
        return $browser;
    }

    # The runner of $name, as a request of their browser has it, or, with client_id, one of their app.
    method runner ( $name, %more ) {
        my $user = $who{$name}{user};
        return Registry::WorkflowRunner->new( app => $app, dao => $dao->connect_schema('talks'), tenant => 'talks', started_by => 'staff',
            user => { map { $_ => $user->$_ } qw( id username name email user_type ) }, %more );
    }

    # $code while the step $step of the workflow $slug is of the shipped class $class.
    method with_class ( $slug, $step, $class, $code ) {
        my $of  = q{slug = ? AND workflow_id = (SELECT id FROM talks.workflows WHERE slug = ?)};
        my $was = $dao->db->query( "SELECT class FROM talks.workflow_steps WHERE $of", $step, $slug )->array->[0];
        $dao->db->query( "UPDATE talks.workflow_steps SET class = ? WHERE $of", $class, $step, $slug );
        my $given = $code->();
        $dao->db->query( "UPDATE talks.workflow_steps SET class = ? WHERE $of", $was, $step, $slug );
        return $given;
    }

    # What sets up a program with sessions of these names, and a price for all of them, up to its publication.
    method program (@names) {
        my $db      = $self->db;
        my $teacher = $who{admin}{user}->id;
        return (
            { program_mode => 'create', program_name => 'Program ' . ++$made, location_id => $hall->id },
            ( map { { action => 'add', name => $_, first_day => '2027-06-07', last_day => '2027-06-11', weekdays => [ 1 .. 5 ], start => '09:00', minutes => 420,
                capacity => 12, waitlist => 'none', teacher_id => $teacher } } @names ),
            { action => 'continue' },
            sub { { offer_name => "Price $made", resource_ids => [ map { $self->db->query( 'SELECT id FROM resources WHERE name = ?', $_ )->array->[0] } @names ] } },
            { price_cents => 30000 },
            { sibling     => 'none' }, { one_time => 'offered' }, { instalments => 'declined' }, { refund => 'none' }, { change => 'none' },
            { use         => 'none' }, { expiry => 'end_of_occurrence' }, {},
        );
    }

    # How many rows each table has, of the platform and of the tenant "talks", and what each run of that is.
    method everything () {
        my %rows;
        for my $schema (qw( registry talks )) {
            my $all = $dao->db->query( q{SELECT string_agg( format( 'SELECT %L AS t, count(*) AS n FROM %I.%I', table_schema || '.' || table_name, table_schema, table_name ), ' UNION ALL ' )
                FROM information_schema.tables WHERE table_schema = ? AND table_type = 'BASE TABLE'}, $schema )->array->[0];
            $rows{ $_->{t} } = $_->{n} for $dao->db->query($all)->hashes->each;
        }
        $rows{runs} = { map {@$_} $dao->db->query('SELECT id, to_jsonb(r)::text FROM talks.workflow_runs r')->arrays->each };
        return \%rows;
    }

    # That $code changes nothing, but for what %$but says: by table, how many rows more. Gives what $code gives.
    method changes_nothing ( $what, $code, $but = {} ) {
        my $was   = $self->everything;
        my $given = $code->();
        $was->{$_} += $but->{$_} for keys %$but;
        is_deeply $self->everything, $was, "$what: nothing is changed";
        return $given;
    }

    # $code while an insert into $table fails with $words, when $when holds.
    method while_failing ( $table, $when, $words, $code ) {
        $dao->db->query("CREATE FUNCTION public.refuse_it() RETURNS trigger AS \$t\$ BEGIN RAISE EXCEPTION '$words'; END \$t\$ LANGUAGE plpgsql");
        $dao->db->query("CREATE TRIGGER refuse_it BEFORE INSERT ON $table FOR EACH ROW WHEN ($when) EXECUTE FUNCTION public.refuse_it()");
        my $given = $code->();
        $dao->db->query("DROP TRIGGER refuse_it ON $table");
        $dao->db->query('DROP FUNCTION public.refuse_it()');
        return $given;
    }
}

1;

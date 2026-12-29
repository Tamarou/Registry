use 5.42.0;
use Object::Pad;

class Registry::DAO::Workflow :isa(Registry::DAO::Object) {
    use YAML::XS;
    no warnings 'experimental::builtin';
    use Mojo::JSON qw(decode_json);
    use Carp qw(croak);
    use Mojo::File ();
    use Registry::DAO::Resource;
    use Registry::DAO::Offer;
    use Registry::DAO::Entitlement;
    use Registry::Theme;


    field $id :param :reader;
    field $slug :param :reader;
    field $name :param :reader;
    field $description :param :reader;

    field $first_step :param = undef;

    # Who may run it: a list of roles, or the public mark. Neither is "no entry".
    field $roles :param :reader = undef;
    field $public :param :reader = 0;

    # A registry resource the running tenant must hold (Tenant->holds), or undef for no requirement.
    field $requires_holding :param :reader = undef;

    # The tenant slug that wrote it ('registry' is the platform), and when it was switched off.
    field $authored_by :param :reader;
    field $disabled_at :param :reader = undef;

    # Whether it is background, when the query that found it answered that too (find_for_gate).
    field $is_background :param(background) = undef;

    sub table { 'workflows' }

    # The first-step metadata keys that make a workflow a home (set_home, home_of).
    our @HOME_KEYS = qw( home_for home_rank menu );

    # Found as this file is loaded, while a relative path to it still leads here.
    my $TEMPLATES = Mojo::File::curfile->dirname->dirname->dirname->dirname->child('templates');
    my %SHIPPED;    # the first part of each shipped file's name, read once for each %where

    # Whether Registry ships anything at $slug: a page of a theme (<slug>/...), a folder of
    # templates/, or a workflow of registry's, which can outlive its file.
    # %where is what Registry::Theme takes. $slug was typed by a person, so it is only compared.
    sub shipped_slug ( $class, $db, $slug, %where ) {
        $db = $db->db if $db isa Registry::DAO;
        my $files = $SHIPPED{ join "\0", map { $_, $where{$_} // '' } sort keys %where } //= do {
            my @folders = $TEMPLATES->list( { dir => 1 } )->grep( sub {-d} )->map('basename')->each;
            # When templates/ is missing or cannot be read it lists nothing, which would free every slug.
            die "Cannot read the shipped templates in $TEMPLATES\n" unless @folders;
            +{ map { $_ => 1 } @folders, map {m{\A([^/]+)}} Registry::Theme->shipped_page_names(%where) };
        };
        return 1 if $files->{ $slug // '' };
        return $db->query( 'SELECT EXISTS (SELECT 1 FROM registry.workflows WHERE slug = ?)', $slug )->array->[0];
    }

    # Every workflow in $schema (already quoted), as rows of id, slug,
    # first_step, roles and public (Registry::WorkflowDivergence).
    sub rows_in_schema ( $class, $db, $schema ) {
        return $db->query("SELECT id, slug, first_step, roles, public, authored_by FROM $schema.workflows")->hashes->each;
    }

    # Every workflow step in $schema (already quoted), by slug, as rows of id,
    # workflow_id, slug, depends_on and class.
    sub step_rows_in_schema ( $class, $db, $schema ) {
        return $db->query("SELECT id, workflow_id, slug, depends_on, class FROM $schema.workflow_steps ORDER BY slug")->hashes->each;
    }

    # The workflows in the schema $db is on whose first step's metadata claims $role as a home:
    # home_for is a list naming it. Ordered by home_rank, lowest first, then slug; a missing or
    # non-numeric rank sorts after every ranked home, and a home_for that is not a list claims
    # nothing. Whether the requester may start one is the caller's question (may_start_workflow).
    sub homes_for_role ( $class, $db, $role ) {
        $db = $db->db if $db isa Registry::DAO;
        return () unless defined $role && length $role;
        return $db->query( q{
            SELECT w.*
              FROM workflows w
              JOIN workflow_steps s ON s.workflow_id = w.id AND s.slug = w.first_step
             WHERE jsonb_typeof(s.metadata -> 'home_for') = 'array'
               AND s.metadata -> 'home_for' @> jsonb_build_array(?::text)
             ORDER BY CASE WHEN jsonb_typeof(s.metadata -> 'home_rank') = 'number'
                           THEN (s.metadata ->> 'home_rank')::numeric END NULLS LAST,
                      w.slug
        }, $role )->expand->hashes->map( sub { $class->new( $_->%* ) } )->to_array->@*;
    }

    # The home keys of $slug's first step's metadata (home_for, home_rank, menu, those present),
    # in the schema $db is on; undef when the schema has no workflow $slug.
    sub home_of ( $class, $db, $slug ) {
        $db = $db->db if $db isa Registry::DAO;
        my $row = $db->query( q{
            SELECT COALESCE(s.metadata, '{}'::jsonb) AS metadata
              FROM workflows w
              LEFT JOIN workflow_steps s ON s.workflow_id = w.id AND s.slug = w.first_step
             WHERE w.slug = ?
        }, $slug )->expand->hash or return;
        my $metadata = ref $row->{metadata} eq 'HASH' ? $row->{metadata} : {};
        return { map { exists $metadata->{$_} ? ( $_ => $metadata->{$_} ) : () } @HOME_KEYS };
    }

    # True when this workflow's first step's metadata has background: true (the JSON true, nothing
    # else): a run no person starts or steps through, which its job or endpoint starts directly.
    # A workflow find_for_gate found already knows, and asks nothing.
    method background ($db) {
        return $is_background ? 1 : 0 if defined $is_background;
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT EXISTS (SELECT 1 FROM workflow_steps s
                            WHERE s.workflow_id = ? AND s.slug = ? AND s.metadata -> 'background' = 'true'::jsonb)
        }, $id, $first_step // '' )->array->[0] ? 1 : 0;
    }

    # The workflows @slugs in the schema $db is on, those that are there, with background (above) answered by the
    # same query: the run gate (may_start_workflows) asks both of every menu entry on every page.
    sub find_for_gate ( $class, $db, @slugs ) {
        $db = $db->db if $db isa Registry::DAO;
        return $db->query( q{
            SELECT w.*,
                   EXISTS (SELECT 1 FROM workflow_steps s
                            WHERE s.workflow_id = w.id AND s.slug = w.first_step
                              AND s.metadata -> 'background' = 'true'::jsonb) AS background
              FROM workflows w
             WHERE w.slug = ANY(?::text[])
        }, \@slugs )->expand->hashes->map( sub { $class->new( $_->%* ) } )->to_array->@*;
    }

    # Dies with the reason unless $home is a valid home for the schema $db is on:
    # { home_for => [roles], home_rank => integer, menu => [ { slug, label, group? } ] },
    # home_for required. A menu entry names a workflow of this schema by slug, with a text
    # label and an optional text group, and nothing else, so configuration arranges and never
    # grants or injects markup. Every home, operator-set or shipped, is held to this rule.
    sub validate_home ( $class, $db, $home ) {
        $db = $db->db if $db isa Registry::DAO;
        my $is_text = sub ($v) { defined $v && !ref $v && builtin::created_as_string($v) && $v =~ /\S/ };

        die "home must be a mapping\n" unless ref $home eq 'HASH';
        my %own = map { $_ => 1 } @HOME_KEYS;
        $own{$_} or die "home takes no key: $_\n" for sort keys %$home;

        my $roles = $home->{home_for};
        die "home_for must be a list of roles\n" unless ref $roles eq 'ARRAY';
        require Registry::DAO::User;
        my %known = map { $_ => 1 } @Registry::DAO::User::USER_TYPES;
        for my $role (@$roles) {
            die sprintf "unknown role %s\n", $is_text->($role) ? $role : '(not text)' unless $is_text->($role) && $known{$role};
        }

        if ( exists $home->{home_rank} ) {
            my $rank = $home->{home_rank};
            die "home_rank must be an integer\n"
              unless defined $rank && !ref $rank && builtin::created_as_number($rank) && $rank == int $rank;
        }

        if ( exists $home->{menu} ) {
            my $menu = $home->{menu};
            die "menu must be a list\n" unless ref $menu eq 'ARRAY';
            my %entry_key = map { $_ => 1 } qw( slug label group );
            for my $entry (@$menu) {
                die "menu entry must be a mapping\n" unless ref $entry eq 'HASH';
                $entry_key{$_} or die "menu entry takes no key: $_\n" for sort keys %$entry;
                my $target = $entry->{slug};
                die sprintf "menu entry is not a workflow slug: %s\n", $target // '(none)'
                  unless defined $target && !ref $target && $target =~ /\A[a-z0-9][a-z0-9_-]*\z/;
                die "menu entry $target: label must be text\n" unless $is_text->( $entry->{label} );
                die "menu entry $target: group must be text\n"
                  if exists $entry->{group} && !$is_text->( $entry->{group} );
                $db->select( 'workflows', 'id', { slug => $target } )->rows
                  or die "menu entry names no workflow here: $target\n";
            }
        }
        return;
    }

    # Make $slug, in the schema $db is on, the home $home describes (validate_home). The home
    # keys replace those on the first step's metadata, an omitted one removed; every other
    # key stays. Refuses (dies) with the reason and writes nothing on any fault.
    # Returns the first step's metadata as stored.
    sub set_home ( $class, $db, $slug, $home ) {
        $db = $db->db if $db isa Registry::DAO;
        $class->validate_home( $db, $home );

        # One statement: the step is written whole or not at all.
        my $stored = $db->query( q{
            UPDATE workflow_steps s
               SET metadata = (CASE WHEN jsonb_typeof(s.metadata) = 'object' THEN s.metadata ELSE '{}'::jsonb END
                               - 'home_for' - 'home_rank' - 'menu') || ?::jsonb
              FROM workflows w
             WHERE w.id = s.workflow_id AND s.slug = w.first_step AND w.slug = ?
         RETURNING s.metadata
        }, { json => { map { $_ => $home->{$_} } grep { exists $home->{$_} } @HOME_KEYS } }, $slug )->expand->hash;
        die "no workflow here: $slug\n" unless $stored;
        return $stored->{metadata};
    }

    sub create ( $class, $db, $data ) {
        $db = $db->db if $db isa Registry::DAO;

        my %data =
          $db->insert( $class->table, $data, { returning => '*' } )->hash->%*;

        return $class->new(%data);
    }

    # $tenant's own right to run $workflow, written in the schema $db is on:
    # the run:<slug> resource, an offer "<name>, internal use" with one
    # published $0 version that buys it (and meters workflow_runs at 0), and
    # the tenant's open-ended entitlement (an unbounded resource has no units to grant) to that version. Joins the caller's
    # transaction.
    sub grant_own_run_right ( $class, $db, $tenant, $workflow ) {
        $db = $db->db if $db isa Registry::DAO;
        my $slug = $workflow->slug;
        croak "A workflow named $slug already has a run right here"
          if $db->select( 'resources', 'id', { name => "run:$slug" } )->rows;

        my $tx       = $db->dbh->{AutoCommit} ? $db->begin : undef;
        my $resource = Registry::DAO::Resource->create( $db, { name => "run:$slug", kind => 'unbounded' } );
        my $version  = Registry::DAO::Offer->create( $db, { name => $workflow->name . ', internal use' } )->draft( $db, {
            resource_id          => $resource->id,
            price_cents          => 0,
            units_per_acceptance => 1,
            per_booking_cap      => 1,
            conditions           => [ { kind => 'holder_is_offerer' } ],
            payment_plans        => [ { id => 'one_time', kind => 'one_time' } ],
            policies             => { refund => { kind => 'none' }, expiry => { kind => 'never' } },
            meters               => [ { meter_key => 'workflow_runs', unit_price_cents => 0, currency => 'usd' } ],
        } )->publish($db);
        my $entitlement = Registry::DAO::Entitlement->create( $db, {
            offer_version_id => $version->id,
            payment_plan_id  => 'one_time',
            holder_tenant_id => $tenant->id,
            starts_at        => 'now',
        } );
        $tx->commit if $tx;
        return $entitlement;
    }

    # May $runner ({ tenant_id => the instance, user_id => the signed-in person or undef, started_by =>
    # staff|parent|anonymous, optional but needed for an allowance labelled by it}) run
    # $workflow? It asks the author's own schema ($workflow->authored_by) for a live right to run:<slug>
    # held by the person, else by the instance when its version's run_audience (absent: everyone)
    # covers started_by (absent: anonymous), with any workflow_runs allowance unspent.
    # Returns ( $entitlement, $schema ) to meter against, or ( undef, $reason ): disabled, no_right
    # or allowance_spent. Takes no lock: a caller that records the run must hold one around both.
    # $runner->{system} (set only by WorkflowRun->create for a run the server starts): the instance's
    # right with no audience restriction and no allowance check, to meter against. An unspent one is
    # preferred, else any live one, else none ( undef, 'no_right' ): the caller proceeds regardless.
    sub can_run ( $class, $db, $workflow, $runner ) {
        $db = $db->db if $db isa Registry::DAO;
        return $class->can_run_each( $db, [$workflow], $runner )->{ $workflow->slug }->@* if !$runner->{system};
        return ( undef, 'disabled' ) if $workflow->disabled_at;
        require Registry::DAO::MeteringEvent;
        my ( $schema, $resource ) = ( $workflow->authored_by, 'run:' . $workflow->slug );
        return ( undef, 'no_right' ) unless $db->query( 'SELECT 1 FROM pg_namespace WHERE nspname = ?', $schema )->rows;
        my $labels = { workflow => $workflow->slug, provenance => $schema, started_by => 'system' };
        my ( @live, $fresh );
        for my $right ( Registry::DAO::MeteringEvent->entitlements_for( $db, { tenant_id => $runner->{tenant_id} }, $resource, 'workflow_runs', schema => $schema ) ) {
            push @live, $right;
            my $left = Registry::DAO::MeteringEvent->remaining( $db, $right, $resource, $labels, schema => $schema );
            $fresh //= $right if !defined $left || $left > 0;
        }
        my $pick = $fresh // $live[0];
        return $pick ? ( $pick, $schema ) : ( undef, 'no_right' );
    }

    # What can_run says of each of @$workflows to one $runner, who is not the system: { slug => [ its answer ] }. The rights
    # to all of one author are asked for together; only an allowance is counted for each.
    sub can_run_each ( $class, $db, $workflows, $runner ) {
        $db = $db->db if $db isa Registry::DAO;
        require Registry::DAO::MeteringEvent;
        my $by = $runner->{started_by} // 'anonymous';
        # Judged against the label the event records, so a run's allowance is spent in the label it is metered under.
        # An operator acting as the studio is support work: audience-matched as staff, labelled operator.
        my $audience_as = $by eq 'operator' ? 'staff' : $by;
        # The person's own right first, then the instance's if its version's audience covers the runner.
        my @holders = ( ( $runner->{user_id} ? { user_id => $runner->{user_id} } : () ), { tenant_id => $runner->{tenant_id} } );

        my ( %answer, %by_author );
        for my $workflow (@$workflows) {
            if ( $workflow->disabled_at ) { $answer{ $workflow->slug } = [ undef, 'disabled' ] }
            else                          { push $by_author{ $workflow->authored_by }->@*, $workflow->slug }
        }
        for my $schema ( sort keys %by_author ) {
            my @slugs = $by_author{$schema}->@*;
            $answer{$_} = [ undef, 'no_right' ] for @slugs;
            next unless $db->query( 'SELECT 1 FROM pg_namespace WHERE nspname = ?', $schema )->rows;
            for my $holder (@holders) {
                my @open = grep { !$answer{$_}[0] } @slugs or last;
                my $rights = Registry::DAO::MeteringEvent->rights_to( $db, $holder, [ map {"run:$_"} @open ], 'workflow_runs', schema => $schema );
                for my $slug (@open) {
                    for my $right ( $rights->{"run:$slug"}->@* ) {
                        my $audience = $holder->{tenant_id} ? $right->{audience} : undef;
                        # A stored audience that is not a list covers no one.
                        next if defined $audience && !( ref $audience eq 'ARRAY' && grep { $_ eq $audience_as } @$audience );
                        my $left = $right->{has_allowance}
                            ? Registry::DAO::MeteringEvent->remaining( $db, $right->{entitlement}, "run:$slug",
                                { workflow => $slug, provenance => $schema, started_by => $by }, schema => $schema )
                            : undef;
                        $answer{$slug} = !defined $left || $left > 0 ? [ $right->{entitlement}, $schema ] : [ undef, 'allowance_spent' ];
                        last if $answer{$slug}[0];
                    }
                }
            }
        }
        return \%answer;
    }

    # The slug of the workflow that $tenant, whose schema $db is on, serves at /: the first of these that is installed,
    # enabled, and one it can run (can_run, as a visitor would, or as %runner (started_by, user_id) says), or undef.
    sub storefront ( $class, $db, $tenant, %runner ) {
        for my $slug (qw( registry-storefront tenant-storefront )) {
            my $workflow = $class->find( $db, { slug => $slug } ) or next;
            return $slug if ( $class->can_run( $db, $workflow, { %runner, tenant_id => $tenant->id } ) )[0];
        }
        return undef;
    }

    method first_step_slug ($db) {
        return $first_step;
    }

    method first_step ($db) {
        return unless $first_step;
        my $step = Registry::DAO::WorkflowStep->find( $db,
            { slug => $first_step, workflow_id => $id } );
            
        # If step not found but slug is defined, check if we need to create it
        if (!$step && $first_step) {
            # Log warning for debugging
            # TODO: Replace with proper logging
            # warn "First step '$first_step' not found for workflow $id (slug: $slug)";
        }
        
        return $step;
    }

    method get_step ( $db, $filter ) {
        Registry::DAO::WorkflowStep->find( $db,
            { workflow_id => $id, $filter->%* } );
    }

    method last_step ($db) {
        my $step = $self->first_step($db);
        return unless $step;

        while ( my $next = $step->next_step($db) ) {
            $step = $next;
        }
        return $step;
    }

    method add_step ( $db, $data ) {
        $data->{workflow_id} = $id;
        if ( my $last = $self->last_step($db) ) {
            $data->{depends_on} = $last->id;
        }
        
        my $step = Registry::DAO::WorkflowStep->create( $db, $data );
        unless ( $self->first_step($db) ) {
            $self->update( $db, { first_step => $step->slug }, { id => $id } );
            $first_step = $step->slug;
        }
        return $step;
    }

    method latest_run ( $db, $filter = {} ) {
        my ($run) = $self->runs( $db, $filter );
        return $run;
    }

    method new_run ( $db, $config //= {} ) {
        $config->{workflow_id} //= $id;
        Registry::DAO::WorkflowRun->create( $db, $config );
    }

    method runs ( $db, $filter = {} ) {
        my @runs = Registry::DAO::WorkflowRun->find( $db,
            { workflow_id => $id, $filter->%* } );
        return @runs;
    }

    method to_yaml($db) {

        # Build the basic workflow structure
        my $workflow = {
            name        => $name,
            description => $description,
            slug        => $slug,
        };
        
        # Always include first_step value from database
        $workflow->{first_step} = $first_step if $first_step;

        $workflow->{roles}  = $roles if $roles;
        $workflow->{public} = builtin::true if $public;
        $workflow->{requires_holding} = $requires_holding if defined $requires_holding;


        # Start with the first step and traverse
        my $current_step = $self->first_step($db);
        while ($current_step) {
            # Use the step's as_hash method and add directly to steps array
            $workflow->{steps} //= [];
            push $workflow->{steps}->@*, $current_step->as_hash($db);

            # Move to next step
            $current_step = $current_step->next_step($db);
        }

        # Return YAML string
        return Dump($workflow);
    }

    sub from_yaml ( $class, $db, $yaml ) {
        my $data = Load($yaml);
        die "Cannot load draft workflow" if $data->{draft};

        $data->{slug} //= lc( $data->{name} =~ s/\s+/-/gr );
        for my $field (qw(name description)) {
            die "Missing required field: $field"
              unless $data->{$field};
        }

        my $steps = delete $data->{steps};
        die "Missing required field: steps" unless $steps;

        # `public: true` declares that anyone may walk in. Only a YAML boolean
        # true is the mark, as t/security/workflow-roles-cover-every-workflow.t
        # reads it: not 1, not "true", not yes.
        $data->{public} = builtin::is_bool( $data->{public} ) && $data->{public} ? 1 : 0;

        # Roles are a non-empty list of the application's roles: a typo would
        # store a guard nobody passes, and an empty list must never read as
        # "everyone". Neither roles nor the mark is "no entry", refused at the gate.
        if ( exists $data->{roles} ) {
            die "$data->{slug} declares both roles and the public mark\n" if $data->{public};
            my $roles = $data->{roles};
            die "$data->{slug}: roles must be a non-empty list\n"
              unless ref $roles eq 'ARRAY' && @$roles;
            require Registry::DAO::User;
            my %known = map { $_ => 1 } @Registry::DAO::User::USER_TYPES;
            $known{$_} or die "$data->{slug}: unknown role $_\n" for @$roles;
        }

        # One registry resource, named exactly: a typo or a case variant would
        # store a requirement no tenant meets, and an empty one must never read
        # as "no requirement". Absent is no requirement.
        if ( exists $data->{requires_holding} ) {
            my $held = $data->{requires_holding};
            die "$data->{slug}: requires_holding must name one resource\n"
              unless defined $held && !ref $held && length $held;
            Registry::DAO::Resource->in_registry( $db, $held )
              or die "$data->{slug}: requires_holding names no resource: $held\n";
        }

        # A step's metadata is a mapping (WorkflowStep->create stores it as a
        # jsonb object); refused here, where the workflow can be named.
        for my $step (@$steps) {
            next unless defined $step->{metadata};
            die sprintf "%s: step %s: metadata must be a mapping\n",
              $data->{slug}, $step->{slug} // '(unnamed)'
              unless ref $step->{metadata} eq 'HASH';
        }

        if ( my $workflow =
            $db->find( 'Registry::DAO::Workflow', { slug => $data->{slug} } ) )
        {
            return $workflow;
        }

        my $txn = $db->begin;

        # Create new workflow
        my $workflow = $class->create( $db, $data );

        # Create subsequent steps
        for my $i ( 0 .. $#{$steps} ) {
            my $step = $steps->[$i];

            for my $field (qw(slug)) {
                die "Missing required field: $field" unless $step->{$field};
            }

            # Handle outcome definition references if present
            if (my $outcome_name = $step->{'outcome-definition'}) {
                # No regex extraction needed - just use the name directly
                my ($outcome_definition) = Registry::DAO::OutcomeDefinition->find(
                    $db, { name => $outcome_name }
                );
                
                if ($outcome_definition) {
                    $step->{outcome_definition_id} = $outcome_definition->id;
                }
                
                # Delete the key after processing
                delete $step->{'outcome-definition'};
            }

            # We've already processed outcome-definition, no need for backwards compatibility
            # code since our new method handles all cases

            # Add step to workflow
            my $new_step = $workflow->add_step( $db, $step );

        }
        $txn->commit;

        return $workflow;
    }

    # The order a person walks the steps in, which is the `depends_on` chain --
    # the same walk to_yaml does. It is NOT creation order: an import runs in one
    # transaction, so every step of a workflow gets an identical `created_at` and
    # ordering by it is a total tie that Postgres may return in any order. The
    # progress indicator numbers the steps it is given, so a tie there means a
    # tenant is told it is on step 4 of 5 with the labels in the wrong order.
    method get_ordered_steps($db) {
        my @ordered;
        my %seen;
        my $step = $self->first_step($db);
        while ($step) {
            # A chain that loops back on itself would otherwise spin forever.
            last if $seen{ $step->id }++;
            push @ordered, {
                id          => $step->id,
                slug        => $step->slug,
                description => $step->description,
                label       => $step->label,
            };
            $step = $step->next_step($db);
        }
        return \@ordered if @ordered;

        # No chain to walk: a workflow with no first_step set, or steps created
        # without one. Sorted by slug after created_at so that at least the same
        # call twice gives the same answer.
        return $db->select(
            'workflow_steps',
            ['id', 'slug', 'description', 'label'],
            { workflow_id => $id },
            { -asc => ['created_at', 'slug'] }
        )->hashes->to_array;
    }

    method start($db) {
        return $self->new_run($db);
    }

}
# ABOUTME: DAO class for individual workflow steps with metadata, templates, and outcome definitions.
# ABOUTME: Subclassed by step-specific classes in WorkflowSteps/ for custom process/prepare logic.
use 5.42.0;
use Object::Pad;

class Registry::DAO::WorkflowStep :isa(Registry::DAO::Object) {
    use Carp qw(confess);
    use Module::Runtime qw(require_module);
    use Registry::WorkflowStepClasses;

    field $id :param :reader;
    field $slug :param :reader;
    field $workflow_id :param :reader;
    # The column is dropped in a later release. Until then it comes with each row, and nothing uses it.
    field $template_id :param :reader           = undef;
    field $outcome_definition_id :param :reader = undef;
    field $description :param :reader;

    # What a person walking the workflow reads for this step. `description`
    # is the developer's note on the same step -- it reads like one, and the
    # CLI listing prints it beside the slug. Different audiences, so two
    # fields. NULL means none written; callers fall back to description.
    field $label :param :reader = undef;

    field $depends_on :param = undef;

    # Mojo::Pg's ->expand (in Object::find/create) decodes jsonb to a
    # hashref automatically.  ADJUST coerces NULL/undef to {} so callers
    # always get a hashref.
    field $metadata :param :reader = undef;
    field $class :param :reader;

    ADJUST { $metadata //= {} }

    sub table { 'workflow_steps' }

    # The names that a link to the workflow may give its first step, such as the booking that "Transfer" is about.
    # Whoever follows a link may not know what is in it, so a step lists only what changes nothing but its own run.
    method link_may_carry () { return }

    # What this step is to the Claude connector: 'open', or why it is closed ('money', 'access',
    # 'agreement', 'people' or 'not yet'; docs/architecture/workflows.md). Each step class states its own.
    use constant CONNECTOR => 'not yet';

    # The reason the connector may not take this step, or undef when it may. Only what the class itself
    # states counts: one that extends an open class has not been judged by that. The plain base class
    # cannot say what a step of it is for, so Registry::MCP::Stops does.
    method connector_stop ( $db, $run = undef ) {
        my $stated = do { no strict 'refs'; defined &{ ref($self) . '::CONNECTOR' } };
        my $says   = $stated && $self->CONNECTOR || 'not yet';    # also when it states nothing or ''
        return $says eq 'open' ? undef : $says;
    }
    
    # Which run the address of the workflow goes on with, given the names of the link: the one that the browser
    # has ($run, or undef). The first step is asked, and may give another, or undef for a new one.
    method run_to_resume ( $db, $run, $params ) { return $run }

    # Whether the step is a workflow's last page that only says what was done. Nobody answers it, so the
    # run is finished once the step before it is. A plain step is one, unless it has answers defined;
    # a class whose last page asks nothing says so itself.
    method only_tells ($db) {
        return ref $self eq __PACKAGE__ && !$outcome_definition_id && !$self->next_step($db);
    }

    # Whether the step, a workflow's first, is a list to choose a record from. Then the address of the
    # workflow always shows the list, and each choice begins a run: two forms that are open at the same
    # time each keep the record they were opened for.
    method is_list () { 0 }

    # Whether the step only keeps its answers in the run. Then somebody who goes back to it may answer it again, as long
    # as all steps between it and the one where the run waits say so too. One that makes, holds or charges for something
    # does not say it, because that is done already. A plain step can do nothing else.
    method only_keeps_answers () { ref $self eq __PACKAGE__ }

    # This step and those after it that come before $at, or none when it does not come before $at.
    method steps_before ( $db, $at ) {
        my @steps;
        for ( my $step = $self; $step; $step = $step->next_step($db) ) {
            return @steps if $step->id eq $at->id;
            push @steps, $step;
        }
        return;
    }

    # What is wrong with the answers $data to the step $slug, which comes before this one and is a plain
    # step, which knows nothing of what it asks. Said there, where they were typed.
    method refuse_answers ( $slug, $data ) { return }

    method outcome_definition($db) {
        return unless $outcome_definition_id;
        Registry::DAO::OutcomeDefinition->find($db, { id => $outcome_definition_id });
    }
    
    method get_schema_definition($db) {
        my $definition = $self->outcome_definition($db);
        return unless $definition;
        return $definition->schema;
    }
    
    method validate($db, $data) {
        my $definition = $self->outcome_definition($db);
        return { valid => 1 } unless $definition; # Skip validation if no definition
        
        # Get validation rules from outcome definition
        my $schema = $definition->schema;
        my @errors;
        
        # Basic field validation using JSON Schema
        for my $field ($schema->{fields}->@*) {
            my $field_id = $field->{id};
            # Check required fields
            if ($field->{required} && !defined $data->{$field_id}) {
                push @errors, {
                    field => $field_id,
                    message => "Field is required"
                };
                next;
            }
            
            # Additional validation for specific field types could be added here
        }
        
        return {
            valid => @errors ? 0 : 1,
            errors => \@errors
        };
    }
    
    # we store the subclass name in the database
    # so we need inflate the correct one
    sub find ( $class, $db, $filter, $order = { -desc => 'created_at' } ) {
        try {
            $db = $db->db if $db isa Registry::DAO;
            my $data =
              $db->select( $class->table, '*', $filter, $order )->expand->hash;
            return unless $data;
            return $class->from_row($data);
        }
        catch ($e) {
            confess $e;
        }
    }

    # The step of a stored row, as an object of the class that the row names.
    sub from_row ( $, $row ) {
        # The class column names code, and a stored row is not trusted:
        # it may predate the creation-time check or have been written
        # around the DAO. Check it against the allowlist before loading
        # anything, load it without a string eval (a string eval ran the
        # column as Perl), and refuse a class that is not a step before
        # its constructor runs.
        my $step_class = $row->{class};
        Registry::DAO::WorkflowStep->refuse_unless_allowed($step_class);
        require_module($step_class);
        confess "$step_class is not a workflow step"
          unless $step_class->isa('Registry::DAO::WorkflowStep');

        return $step_class->new( $row->%* );
    }

    sub create ( $class, $db, $data ) {
        $data->{class} //= $class;
        Registry::DAO::WorkflowStep->refuse_unless_allowed( $data->{class} );

        # metadata is a jsonb mapping. A hashref binds only through -json,
        # and anything else would store a value no reader expects.
        if ( defined( my $metadata = $data->{metadata} ) ) {
            confess sprintf 'step %s: metadata must be a mapping',
              $data->{slug} // '(unnamed)'
              unless ref $metadata eq 'HASH';
            $data = { %$data, metadata => { -json => $metadata } };
        }
        $class->SUPER::create( $db, $data );
    }

    # The class column is the one place a stored row names code, so every
    # write of it goes through the allowlist: create above, and update here,
    # which would otherwise be a way round the check.
    method update ( $db, $data, @rest ) {
        Registry::DAO::WorkflowStep->refuse_unless_allowed( $data->{class} )
          if exists $data->{class};
        return $self->SUPER::update( $db, $data, @rest );
    }

    sub refuse_unless_allowed ( $, $step_class ) {
        return if Registry::WorkflowStepClasses::is_allowed($step_class);
        confess sprintf '%s is not an allowed workflow step class',
          defined $step_class ? "'$step_class'" : 'an undefined class';
    }

    method next_step ($db) {
        Registry::DAO::WorkflowStep->find( $db, { depends_on => $id } );
    }

    # Default template data preparation - can be overridden by specific step classes.
    # $params is an optional hashref of query parameters from the request,
    # allowing step classes to load section-specific data for HTMX partial updates.
    method prepare_template_data ($db, $run, $params = {}) {
        # Most steps just need the raw run data
        return $run->data || {};
    }

    # Re-nest Rails-style bracketed form field names into a hashref. Mojo's
    # param->to_hash delivers fields like "a[b][c]" as flat string keys; steps
    # with per-row form data (e.g. location_configs[<id>][capacity]) need them
    # nested. Non-bracketed keys pass through unchanged.
    #
    # When all keys in a nested sub-hash are non-negative integers the sub-hash
    # is converted to an arrayref sorted by index (matching PHP/Rails convention
    # for fields like team_members[0][name], team_members[1][name]).
    #
    # IMPORTANT: a form field that must remain a MAP (hash) must use non-numeric
    # keys such as UUIDs or slugs, because any sub-hash whose keys are all
    # non-negative integers is unconditionally converted to an arrayref.
    #
    # A name of more than ten levels stays one flat name, and one of over 1,000
    # characters is left out: no form of ours has either. Each level is a hash, so
    # a name of a few megabytes, which anyone may send, would fill the memory, and
    # a page cannot be shown with a field of such a name.
    method expand_form_params ($form_data) {
        my %out;
        for my $key ( sort grep { length $_ <= 1_000 } keys %$form_data ) {
            my $val = $form_data->{$key};
            if ( my ($head, $brackets) = $key =~ /\A([^\[]+)((?:\[[^\]]*\]){1,10})\z/ ) {
                my @path = ( $head, $brackets =~ /\[([^\]]*)\]/g );
                my $ref = \%out;
                while ( @path > 1 ) {
                    my $p = shift @path;
                    $ref->{$p} = {} unless ref $ref->{$p} eq 'HASH';
                    $ref = $ref->{$p};
                }
                $ref->{ $path[0] } = $val;
            }
            else {
                $out{$key} = $val;
            }
        }
        # Post-process: convert any hash whose keys are all non-negative integers
        # into a sorted arrayref so callers receive a proper list structure.
        $self->_arrayify_numeric_hashes( \%out );
        return \%out;
    }

    # Recursively convert hashrefs with all-numeric keys to sorted arrayrefs.
    # Numeric indices are ordering hints only; gaps are compacted (sparse [0],[2] becomes a 2-element array).
    method _arrayify_numeric_hashes ($node) {
        return unless ref $node eq 'HASH';
        for my $k ( keys %$node ) {
            if ( ref $node->{$k} eq 'HASH' ) {
                $self->_arrayify_numeric_hashes( $node->{$k} );
                my @keys = keys %{ $node->{$k} };
                if ( @keys && !grep { /\D/ } @keys ) {
                    $node->{$k} = [ map { $node->{$k}{$_} } sort { $a <=> $b } @keys ];
                }
            }
        }
    }

    method as_hash ($db) {
        # Create a base hash with only the fields that exist
        my $json = {};
        
        # Add basic fields if they exist
        $json->{slug} = $slug if $slug;
        $json->{description} = $description if $description;
        $json->{label} = $label if $label;
        $json->{class} = $class if $class;
        $json->{metadata} = _yaml_values($metadata) if %$metadata;
        
        # Get outcome definition information if it exists
        if ($outcome_definition_id) {
            my $outcome_obj = Registry::DAO::OutcomeDefinition->find($db, { id => $outcome_definition_id });
            if ($outcome_obj) {
                $json->{'outcome-definition'} = $outcome_obj->name;
            }
        }
        
        return $json;
    }

    # jsonb decodes true and false to JSON::PP::Boolean objects, which YAML
    # dumps as tagged Perl objects; the file says true and false.
    sub _yaml_values ($value) {
        return { map { $_ => _yaml_values( $value->{$_} ) } keys %$value }
          if ref $value eq 'HASH';
        return [ map { _yaml_values($_) } @$value ] if ref $value eq 'ARRAY';
        return $value ? builtin::true : builtin::false
          if ref $value && $value isa JSON::PP::Boolean;
        return $value;
    }

    method workflow ($db) {
        Registry::DAO::Workflow->find( $db, { id => $workflow_id } );
    }

    method process ( $db, $data, $run = undef ) {
        # Expand Rails-style bracketed param names (e.g. team_members[0][name])
        # into nested hashrefs so run data contains proper structures.
        $data = $self->expand_form_params($data);

        # Always validate input
        my $validation = $self->validate($db, $data);
        if (!$validation->{valid}) {
            return { _validation_errors => $validation->{errors} };
        }

        # What the steps after this one, which use the answers, have against them. The page shows what was typed again.
        my %seen = ( $id => 1 );
        for ( my $later = $self->next_step($db); $later && !$seen{ $later->id }++; $later = $later->next_step($db) ) {
            my @wrong = $later->refuse_answers( $slug, $data ) or next;
            return { errors => \@wrong, typed => $data };
        }

        # Default implementation - simple passthrough
        return $data;
    }
}
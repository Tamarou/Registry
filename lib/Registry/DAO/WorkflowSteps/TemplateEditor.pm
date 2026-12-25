# ABOUTME: Workflow step that powers the admin template editor tool.
# ABOUTME: Supports listing, editing, saving, and reverting tenant templates.
use 5.42.0;
use Object::Pad;

use Registry::DAO::Tenant;

class Registry::DAO::WorkflowSteps::TemplateEditor :isa(Registry::DAO::WorkflowStep) {

    method process ($db, $form_data, $run = undef) {
        $run //= do { my ($w) = $self->workflow($db); $w->latest_run($db) };

        my $action = $form_data->{action} // 'list';

        # Template text is .ep, compiled as Perl on the server, and registry's
        # templates are every tenant's fallback: writing it is the platform
        # operator's alone, in registry's own schema. Checked here, not only by
        # the workflow's roles, since this step can be composed elsewhere.
        if ( ( $action eq 'save' || $action eq 'revert' ) && !$self->may_change( $db, $run ) ) {
            return { stay => 1, errors => ['Only a platform operator administrator can change templates'] };
        }

        # Nothing shows the row of a page that is Markdown now, so a change to it would be lost.
        my $asked        = $form_data->{template_id} && Registry::DAO::Template->find($db, { id => $form_data->{template_id} });
        my $is_converted = $asked && Registry::DAO::Template->converted_names->{ $asked->name };
        if ( $is_converted && ( $action eq 'save' || $action eq 'revert' ) ) {
            return { stay => 1, template_data => { view => 'list', flash => 'converted', %{$self->prepare_template_data($db, $run)} } };
        }

        # Any other id gets the list.
        if ( $action eq 'edit' && $asked && !$is_converted ) {
            return {
                stay          => 1,
                template_data => {
                    view     => 'edit',
                    editing_template => $asked,
                    %{$self->prepare_template_data($db, $run)},
                },
            };
        }

        if ($action eq 'save') {
            my $template_id = $form_data->{template_id};
            my $content     = $form_data->{content} // '';

            if ($template_id) {
                $db->update(
                    'templates',
                    { content => $content, updated_at => \'now()' },
                    { id      => $template_id },
                );
            }

            my $template = $template_id
                ? Registry::DAO::Template->find($db, { id => $template_id })
                : undef;

            return {
                stay          => 1,
                template_data => {
                    view     => 'edit',
                    editing_template => $template,
                    flash    => 'saved',
                    %{$self->prepare_template_data($db, $run)},
                },
            };
        }

        if ($action eq 'revert') {
            my $template_id = $form_data->{template_id};

            if ($template_id) {
                my $template = Registry::DAO::Template->find($db, { id => $template_id });

                if ($template) {
                    # Fetch the canonical content from the registry (platform) schema
                    my $row = $db->query(
                        'SELECT content FROM registry.templates WHERE name = ?',
                        $template->name,
                    )->hash;

                    if ($row) {
                        $db->update(
                            'templates',
                            { content => $row->{content}, updated_at => \'now()' },
                            { id      => $template_id },
                        );
                    }

                    my $refreshed = Registry::DAO::Template->find($db, { id => $template_id });

                    return {
                        stay          => 1,
                        template_data => {
                            view     => 'edit',
                            editing_template => $refreshed,
                            flash    => 'reverted',
                            %{$self->prepare_template_data($db, $run)},
                        },
                    };
                }
            }
        }

        # Default: list view
        return {
            stay          => 1,
            template_data => {
                view => 'list',
                %{$self->prepare_template_data($db, $run)},
            },
        };
    }

    # May the run's user change template text here? Only an admin of the
    # operator holder, in registry's own schema.
    method may_change ( $db, $run ) {
        $db = $db->db if $db isa Registry::DAO;
        my $user = $run && ref $run->data->{user} eq 'HASH' ? $run->data->{user} : {};
        return $db->query('SELECT current_schema()')->array->[0] eq 'registry'
            && Registry::DAO::Tenant->admin_of_holder( $db, $user->{id}, 'operator' ) ? 1 : 0;
    }

    method prepare_template_data ($db, $run, $params = {}) {
        $db = $db->db if $db isa Registry::DAO;

        my $rows = $db->select('templates', '*', {}, { -asc => 'name' })->hashes;

        my $converted = Registry::DAO::Template->converted_names;
        my @templates = map {
            Registry::DAO::Template->new( %$_ )
        } grep { !$converted->{ $_->{name} } } @$rows;

        return { templates => \@templates, may_change => $self->may_change( $db, $run ) };
    }
}

# ABOUTME: Base controller class for Registry application using Object::Pad
# ABOUTME: Provides common functionality like workflow handling and template rendering
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller :isa(Mojolicious::Controller) {
    use Carp ();
    use File::Spec ();

    method log { $self->app->log }


    method workflow ( $slug = $self->param('workflow') ) {
        return $slug if $slug isa Registry::DAO::Workflow;
        Carp::confess "Missing workflow parameter" unless $slug;

        my $dao      = $self->dao;
        my $workflow = $dao->find( Workflow => { slug => $slug } );
        unless ($workflow) {
            Carp::confess sprintf 'Workflow %s not found in tenant %s', $slug,
              $dao->current_tenant;
        }
        return $workflow;
    }

    # TODO make this smarter about Registry things like workflows and steps etc.
    method render(@args) {
        # Handle Mojolicious's include helper which passes a positional
        # template name as the first argument (odd arg count).
        unshift @args, 'template' if @args % 2;
        my %args = @args;
        my $dao = $self->dao;

        if ( $args{workflow} ) {
            if ( my $workflow = $self->workflow( $args{workflow} ) ) {
                $args{step} //=
                  $self->workflow($workflow)->first_step( $dao->db );
            }
        }

        if ( my $step = $args{step} ) {
            unless ( $step isa Registry::DAO::WorkflowStep ) {
                my $workflow = $self->workflow( $args{workflow} );
                die "no workflow" unless $workflow;
                $step = $workflow->get_step( $dao->db, { slug => $step } );
            }
            $args{template} //= $step->template( $dao->db );
        }

        if ( my $template = $args{template} ) {
            my $is_stored = $template isa Registry::DAO::Template;

            # A page of the theme takes the place of any template of its name. A caller may name another
            # handler for a file, but the text of a stored template is never compiled in place of a page.
            my $name = $is_stored ? $template->name : $template;
            if ( ( $is_stored || !defined( $args{handler} // $self->stash('handler') ) ) && $self->page_for($name) ) {
                return $self->SUPER::render( %args, template => $name, handler => 'page' );
            }

            unless ($is_stored) {
                # Template resolution (filesystem and DB) is handled by
                # Mojolicious::Plugin::DBTemplates in the renderer pipeline.
                return $self->SUPER::render( template => $template, %args );
            }
            # Direct Template object (from step->template) -- render inline
            return $self->SUPER::render( inline => $template->content, %args );
        }

        $self->SUPER::render(%args);
    }
}

1;

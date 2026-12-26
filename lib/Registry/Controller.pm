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

    # A page of the theme takes the place of the .ep file of its name, unless the caller names a handler.
    method render(@args) {
        # Mojolicious's include helper passes the template's name first, alone.
        unshift @args, 'template' if @args % 2;
        my %args = @args;

        # The slug of a stored step is part of a name, and must not lead to a file that is no template.
        Carp::croak "the template name $args{template} leads out of the folder of templates" if ( $args{template} // '' ) =~ m{(?:\A|/)\.\.(?:/|\z)};

        if ( $args{template} && !defined( $args{handler} // $self->stash('handler') ) && $self->page_for( $args{template} ) ) {
            $args{handler} = 'page';
        }
        $self->SUPER::render(%args);
    }
}

1;

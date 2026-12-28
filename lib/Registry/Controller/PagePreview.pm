# ABOUTME: Shows an admin a page as somebody else would see it, before it is saved: the real page for an invented person.
# ABOUTME: Every answer goes into the frame beside the editor's text box, where no script runs; nothing is stored.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::PagePreview :isa(Registry::Controller) {
    use Crypt::URandom qw(urandom);
    use List::Util     qw(any);
    use Mojo::DOM;
    use Mojo::Path;
    use Mojo::Util qw(encode);
    use Registry::DAO::Tenant;
    use Registry::DAO::ThemePage;
    use Registry::DAO::WorkflowSteps::PageEditor;
    use Registry::PageFormat;
    use Registry::PageFormat::Mistakes;
    use Registry::PageReader;

    # How many previews all admins of a tenant may ask for in a minute, together. Everybody waits while one is written.
    my $MOST_IN_A_MINUTE = 10;

    # Answers with a page of its own that says why there is no preview: { why } or { errors }. It holds no form, which
    # would begin a session.
    my sub tell ( $c, $status, %told ) {
        $c->render( template => 'page-editor/preview', format => 'html', status => $status, told => \%told );
        return 1;
    }

    # Whether an admin of this tenant is asking, who has the editor. The gate of its workflow does not stand before this route.
    my sub may_ask ($c) { return $c->has_role('admin') && $c->may_start_workflow('page-editor') }

    # Refuses whoever is no admin here with the editor, and an admin whose token ended. The CSRF hook asks this too. Somebody
    # may be signed in who is not known to this tenant.
    sub refuse ( $class, $c ) {
        return tell( $c, 403, why => may_ask($c) || !$c->stash('current_user') && !$c->session('user_id') ? 'signed_out' : 'no_admin' );
    }

    # An id that no row has, because it is made here and now, as a version 4 uuid.
    my sub new_uuid () {
        my $bytes = urandom(16);
        vec( $bytes, 6, 8 ) = vec( $bytes, 6, 8 ) & 0x0f | 0x40;
        vec( $bytes, 8, 8 ) = vec( $bytes, 8, 8 ) & 0x3f | 0x80;
        return join '-', unpack 'H8 H4 H4 H4 H12', $bytes;
    }

    # The invented person with this role, as current_user holds one. A visitor is nobody.
    my sub made_up ($role) {
        return undef if $role eq 'visitor';
        return { id => new_uuid(), username => 'sample', name => 'Sample Person', email => 'sample@example.com', user_type => $role, role => $role };
    }

    # The HTML without an address in any link, because a sandbox does not stop those. A stylesheet keeps its own.
    my sub without_addresses ($html) {
        my $page = Mojo::DOM->new($html);
        delete @{ $_->attr }{qw(href xlink:href ping)} for $page->find('a, area')->each;
        return "$page";
    }

    # The page $page, which is at $address, as $role sees it. While it is written this request is that person's: what was
    # remembered of the admin is put away, and comes back whatever happens. An offer that waits for the admin stays in the session. The tenant is held, because it may hang on who asks.
    method _written ( $page, $address, $role ) {
        my $stash = $self->stash;
        my $here  = [ $self->tenant, 'preview' ];
        local @$stash{qw( current_user registry.made_up_role registry.may_start_workflow registry.pages registry.host_tenant no_offers )}
            = ( made_up($role), $role, undef, { $page->{name} => $page }, $here, 1 );

        # The menu marks where one is, and lists send their filters there.
        local $self->req->url->{path} = Mojo::Path->new($address);
        return $self->render_to_string( template => $page->{name}, format => 'html', handler => 'page', action => $address );
    }

    # POST /page-editor/preview, with the page, its text (source) and the role to see it as. The text is read as a save
    # would read it, in the same line, and only there: this process gets the tree of a page without a mistake.
    method show () {
        $self->stash( 'registry.frame' => 'inside' );
        return Registry::Controller::PagePreview->refuse($self) if !may_ask($self);

        # Before anything is read or written, and only of who may ask, so that nobody else uses up a tenant's previews.
        if ( my $seconds = $self->rate_limiter->seconds_to_wait( 'preview:' . $self->tenant, $MOST_IN_A_MINUTE ) ) {
            $self->res->headers->header( 'Retry-After' => $seconds );
            return tell( $self, 429, why => 'wait' );
        }

        # Of a request that was cut, any field may be what is missing.
        return tell( $self, 413, why => 'cut' ) if $self->req->is_limit_exceeded;
        my ( $name, $role, $source ) = map { $self->req->body_params->param($_) // '' } qw(page as source);

        my $db = $self->dao->db;
        my ( $page, $theme ) = Registry::DAO::WorkflowSteps::PageEditor->page_called( $db, $name );
        return tell( $self, 404, why => 'no_page' ) if !$page;
        return tell( $self, 400, why => 'no_role' ) if !any { $_ eq $role } $page->{seen_by}->@*;

        # Before anything goes through the text.
        my $too_long = Registry::PageFormat->too_long($source);
        return tell( $self, 200, errors => [ { message => $too_long->{message} } ] ) if $too_long;
        $source = Registry::PageReader->with_lf($source);

        # The controller holds its transaction weakly, and the browser may leave.
        my $tx = $self->render_later->tx;
        return Registry::PageReader->read_p(
            [ { version => $theme->number, name => $name, source => $source } ],
            { tenant => Registry::DAO::Tenant->schema_slug($db), tree => 1 },
        )->then( sub ($answers) {
            my ( $errors, $tree, $hints ) = $answers->[0]->@{qw(errors tree hints)};
            my $read = $tree && $theme->page_of( $name, $tree );
            $errors = Registry::DAO::ThemePage->missing_records( $db, $read ) if $read;
            return tell( $self, 200, errors => Registry::PageFormat::Mistakes->with_quotes( $errors, $source ) ) if @$errors;

            my $html = $self->_written( { %$read, theme => $theme, revision => undef, is_example => 1 }, $page->{address}, $role );

            # Set here and not rendered, so that no hook puts a token into its forms.
            $self->res->headers->content_type('text/html;charset=UTF-8');
            $html = without_addresses($html);
            if ($hints) {
                my $told = $self->render_to_string( 'page-editor/_hints', format => 'html', hints => Registry::PageFormat::Mistakes->with_quotes( $hints, $source ) );
                $html =~ s/<body[^>]*>\K/$told/;
            }
            $self->res->body( encode 'UTF-8', $html );
            $self->rendered(200);
        } )->catch( sub ($death) {

            # Only its first line: the others may hold what was typed.
            $self->app->log->error( "The page $name was not previewed: " . substr "$death" =~ s/\R.*//sr, 0, 200 );
            tell( $self, 500, why => 'failed' );
        } )->finally( sub { undef $tx } );
    }
}

1;

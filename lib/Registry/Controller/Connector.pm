# ABOUTME: The Claude connector's endpoint, /mcp, and the pages that it reads: written for the person of the token, without a run.
# ABOUTME: While a page is written for the connector nothing can be stored, no session is there, and nothing private is written.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::Connector :isa(Registry::Controller) {
    use Carp             qw(croak);
    use Scalar::Util     qw(blessed);
    use Mojo::Parameters ();
    use Mojo::URL        ();
    use Registry::DAO::WorkflowRun;
    use Registry::MCP;
    use Registry::MCP::Stops;
    use Registry::Refusal;
    use Registry::WorkflowScreen;

    method serve () { return Registry::MCP->handle($self) }

    # The HTML of the first page of $workflow, as the person of this request would see it with these filters, each a text.
    # It is undef when they may not see it, when the page is closed to the connector, and when a filter asks for
    # a part that the page does not have.
    method page_html ( $workflow, $filters = {} ) {
        my $slug = $workflow->slug;
        return undef unless Registry::MCP::Stops->is_page($slug) && $self->may_start_workflow($slug);

        return $self->written( $slug, $filters, sub {
            my $db   = $self->dao->db;
            my $step = $workflow->first_step($db);
            return undef if !$step || Registry::MCP::Stops->reason( $db, $workflow, $step );
            return Registry::WorkflowScreen::of_landing( $self, $workflow, $step, params => $filters )
                if Registry::WorkflowScreen::has_landing( $self, $slug );

            # What a run that they began would have, but for their address.
            my $runner = $self->runner( remote_address => undef );
            my $run    = Registry::DAO::WorkflowRun->unsaved( $workflow, $runner->server_owned( {} ) );
            return Registry::WorkflowScreen::of_step( $self, $runner, $run, $step,
                template_data => $runner->page_data( $step, $run, $filters ) );
        } );
    }

    # The HTML of the page of $step in $run, as the person of this request would see it with these errors, a list of texts.
    # It is undef when the step is closed to the connector or has nothing to show. Whose run it is and whether they may go
    # on with it, the caller has asked.
    method step_html ( $run, $step, $errors = [] ) {
        my $workflow = $run->workflow( $self->dao->db );
        return $self->written( $workflow->slug, {}, sub {
            return undef if Registry::MCP::Stops->reason( $self->dao->db, $workflow, $step, $run );
            return Registry::WorkflowScreen::of_step( $self, $self->runner, $run, $step, errors => $errors );
        } );
    }

    # The HTML of a page of the workflow $slug, written for the connector. $code gives the arguments for render, as
    # Registry::WorkflowScreen does. Without any, or with a Registry::Refusal, given or thrown, the answer is undef.
    #
    # $code and the templates find a request for that page and nothing else: with a stash and an empty session of its own,
    # and of the address, the form and the filters of the real request nothing. registry.for_connector in that stash
    # makes every handle read only (the helper dao) and leaves out what is private (private_details, location_address).
    # Nothing else sets it.
    method written ( $slug, $filters, $code ) {
        for my $name ( sort keys %$filters ) {
            croak "the filter $name is no text" if ref $filters->{$name} || !defined $filters->{$name};
        }
        my $req = $self->req;
        my $url = Mojo::URL->new("/$slug")->base( $req->url->base );
        $url->query(%$filters) if %$filters;

        # The tenant of this address, which is worked out before the address is another one: registry.sessionless
        # says that it is the host's, whichever one an operator is acting as.
        $self->tenant;
        my $stash = $self->stash;
        my %kept  = map { $_ => $stash->{$_} } grep { exists $stash->{$_} } qw( current_user registry.host_tenant registry.brand );

        # A layout makes a token for its forms, and that would begin a session: Claude would get a cookie.
        delete @$stash{qw( mojo.session mojo.active_session )};

        local @$req{qw( url params body_params )} = ( $url, $url->query->clone, Mojo::Parameters->new );
        local $self->{stash} = {
            $self->app->defaults->%*, %kept,
            'registry.for_connector' => 1,
            'registry.sessionless'   => 1,
            'mojo.session'           => {},
            'mojo.active_session'    => 0,
        };
        my $html;
        try {
            my $page = $code->() // return undef;
            return undef if blessed $page && $page isa Registry::Refusal;
            $html = $self->render_to_string( %$page, format => 'html' ) // croak "there is no template $page->{template}";
        }
        catch ($e) {
            return undef if blessed $e && $e isa Registry::Refusal;
            die $e;
        }
        return "$html";
    }
}

1;

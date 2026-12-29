# ABOUTME: Shows a theme's Markdown pages, or a tenant's own: the template handler `page`, page_for, which finds a name's page, and page_answers.
# ABOUTME: Puts the page's values, answers, errors, forms and platform web components in, and sets its title and layout. page_state says what an admin is told of a page.
use 5.42.0;
use Object::Pad;

class Registry::Plugin::Pages :isa(Mojolicious::Plugin) {
    use Carp       qw(croak);
    use List::Util qw(all any first reduce uniq);
    use Mojo::ByteStream;
    use Mojo::File qw(path);
    use Mojo::URL;
    use Mojo::Util   qw(xml_escape);
    use Scalar::Util qw(blessed);
    use Registry::DAO::Tenant;
    use Registry::DAO::ThemePage;
    use Registry::DAO::ThemeSettings;
    use Registry::DAO::WorkflowSteps::PageEditor;
    use Registry::FormNote;
    use Registry::Guard;
    use Registry::PageFormat::Kinds qw($SEEN);
    use Registry::PageFormat::Mistakes;
    use Registry::PageHtml;
    use Registry::PageReader;
    use Registry::Theme;

    # What a contract's data may give: { name => $text }, { name => [ { value, label } ] },
    # { form => { field => $answer } } and { name => $address }.
    my %GIVES = map { $_ => 1 } qw(values lists fields photos);

    # How many characters the sources of the tenants' own pages that are kept once read may have in all.
    my $MOST_KEPT = 500_000;

    field $theme;              # the newest version of its place
    field %place;              # root and namespace, as Registry::Theme takes them
    field %is_shipped;         # the names of the pages of every version there
    field %is_version;         # and the numbers of those versions
    field %own_pages;          # the own pages that were read, { page, errors }, whose page is undef for a refused one, by tenant and revision
    field %kept;               # by tenant, the key of each of those and the length of its source, oldest first
    field %kept_of;            # and these lengths added up
    field $kept_length = 0;    # and those of all tenants
    field %is_told;            # what was logged once and is not again

    # Loaded again with another theme, it takes the place of what was there.
    method register ( $app, $conf ) {
        my ($unknown) = grep { $_ ne 'theme' } sort keys %$conf;
        croak "Registry::Plugin::Pages takes a theme, not $unknown" if defined $unknown;
        $theme = $conf->{theme} // Registry::Theme->version( Registry::Theme->newest );
        croak 'The theme must be a Registry::Theme' if !( $theme isa Registry::Theme );
        %place      = ( root => $theme->root, namespace => $theme->namespace );
        %is_shipped = map { $_ => 1 } Registry::Theme->shipped_page_names(%place);
        %is_version = map { $_ => 1 } Registry::Theme->numbers(%place);

        # The page this request's tenant sees under this template's name, or undef: { name, document, contract, theme,
        # revision }. theme is the version it comes from, and revision the id of the tenant's own page, or undef for a
        # shipped one. Every request gets the same document and contract, so nothing may change them.
        #
        # The renderer asks for every template, those of the error pages too, which must show without a database: a
        # name that no version ships is answered at once. One request is always given the same answer.
        $app->helper( page_for => sub ( $c, $name ) {
            return undef if !$is_shipped{ $name // '' };
            my $found = $c->stash->{'registry.pages'} //= {};
            $found->{$name} = $self->find_page( $c, $name ) if !exists $found->{$name};
            return $found->{$name};
        } );

        # The answers that the forms of $page hold when its step has prepared $step_data: { form => { field => $answer } }.
        $app->helper( page_answers => sub ( $c, $page, $step_data ) { return $self->answers( $page, $step_data ) } );

        # What an admin is told of the page of this name, as state_of gives it, and the pages that they must look at.
        $app->helper( page_state              => sub ( $c, $name ) { return $self->state_of( $c, $name ) } );
        $app->helper( pages_needing_attention => sub ($c) { return $self->needing_attention($c) } );
        $app->helper( own_pages_told          => sub ( $c, $pages, $when ) { return $self->own_told( $c, $pages, $when ) } );

        # Words on what everyone or visitors see, as they are right for this page of the editor's.
        $app->helper( said_of_page => sub ( $c, $page, $words ) { return Registry::DAO::WorkflowSteps::PageEditor->said_of( $page, $words ) } );

        # The message of a mistake as HTML. What it has between backticks, which may be typed, is code, and all is escaped.
        $app->helper( mistake_told => sub ( $c, $message ) {
            return Mojo::ByteStream->new( xml_escape($message) =~ s{(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)}{'<code>' . trim($2) . '</code>'}gser );
        } );

        # A request that was cut may hold a form that looks whole. A step cannot see the request, so the page editor's form
        # says it. A browser that says so itself is only refused.
        $app->hook( before_dispatch => sub ($c) {
            my $req = $c->req;
            $req->params->append( _is_cut => 1 ) if $req->is_limit_exceeded && defined $req->param('do');
        } );
        $app->add_page_handler( page => sub ( $renderer, $c, $output, $options ) { $$output = $self->show( $c, $options ) } );
        return;
    }

    method log_once ( $c, $about, $message ) {
        $c->app->log->error($message) if !$is_told{$about}++;
        return;
    }

    # The request's tenant, the version of the theme it is on, and whether its own pages go before those of it. A tenant
    # without a schema gets the newest version, and nothing of the platform's.
    method theme_of ($c) {
        my $slug = $c->tenant;

        # The tenant helper serves the platform's site at the subdomain of a tenant that has no schema.
        my ($of_host) = ( $c->stash('registry.host_tenant') // [] )->@*;
        return ( $slug, $theme, 0 ) if $slug eq 'registry' && ( $of_host // $slug ) ne $slug;

        my $db       = $c->dao($slug)->db;
        my $settings = eval { Registry::DAO::ThemeSettings->of($db) } // do {
            my $death = $@;
            die $death if Registry::DAO::Tenant->schema_slug($db) eq $slug;
            $self->log_once( $c, $slug, "Tenant $slug has no schema: it is shown the pages of version @{[ $theme->number ]} of the theme" );
            return ( $slug, $theme, 0 );
        };
        my $number = $settings->version;
        return ( $slug, Registry::Theme->version( $number, %place ), $settings->is_own ) if $is_version{$number};

        $self->log_once( $c, $slug, "Tenant $slug is on version $number of the theme, which is not here: it is shown the pages of version @{[ $theme->number ]}" );
        return ( $slug, $theme, 0 );
    }

    # What theme_of gives, asked once in a request.
    method theme_here ($c) { return @{ $c->stash->{'registry.theme'} //= [ $self->theme_of($c) ] } }

    # What page_for gives for the name of a page that ships.
    method find_page ( $c, $name ) {
        my ( $slug, $version, $is_own ) = $self->theme_here($c);
        my $shipped = $version->page($name) // return undef;
        my $row = $is_own && Registry::DAO::ThemePage->current( $c->dao($slug)->db, $name, $version->number );
        my $own = $row && $self->own_page( $c, $slug, $version, $row )->{page};
        return $own ? { %$own, theme => $version, revision => $row->id } : { %$shipped, theme => $version, revision => undef };
    }

    # Whether the page has lists of programs and none is left: each names a record that is gone, as these errors say.
    my sub lost_every_list ( $page, $missing ) {
        my %is_gone = map { $_->{line} => 1 } @$missing;
        my @lists   = grep { $_->{name} eq 'program-list' } $page->{document}->nodes('component');
        return @lists && all { any { $is_gone{ $_->{line} } } @{ $_->{options} } } @lists;
    }

    # What an admin is told of the page $name: { state, errors, visitors_see, nobody_registers }. state is shipped, own,
    # kept (the tenant has its own version, and its pages are not shown) or attention. Only the last has errors, each with the
    # line it quotes, visitors_see, a sentence, and is_original, when that is the shipped page. A page that is not shown is
    # not read, unless $as_shown asks what would be told if the tenant's own pages were shown.
    method state_of ( $c, $name, $as_shown = 0 ) {
        my ( $slug, $version, $is_own ) = $self->theme_here($c);
        $is_own ||= $as_shown;
        my $shipped = $version->source($name) // croak "Version @{[ $version->number ]} of the theme has no page called $name";
        my $told    = sub ( $state, %more ) { return { state => $state, errors => [], visitors_see => undef, is_original => 0, nobody_registers => 0, %more } };

        my $db  = $c->dao($slug)->db;
        my $row = Registry::DAO::ThemePage->current( $db, $name, $version->number );
        return $told->('shipped') if !$row || Registry::PageReader->with_lf( $row->source ) eq Registry::PageReader->with_lf($shipped);
        return $told->('kept')    if !$is_own;

        my ( $page, $errors ) = $self->own_page( $c, $slug, $version, $row )->@{qw(page errors)};
        $errors = Registry::DAO::ThemePage->missing_records( $db, $page ) if $page;
        return $told->('own') if !@$errors;
        return $told->( 'attention',
            errors           => Registry::PageFormat::Mistakes->with_quotes( $errors, $row->source ),
            visitors_see     => $page ? 'Visitors see this page without that part' : 'Visitors see the original page',
            is_original      => $page ? 0 : 1,
            nobody_registers => $page && lost_every_list( $page, $errors ) ? 1 : 0,
        );
    }

    # How own_told begins, by $when, and what it says when visitors get none of the pages.
    my %OWN_TOLD = (
        now     => [ 'Everyone sees your versions of',                          'Your own pages are in use now.' ],
        pressed => [ 'If you press this, everyone sees your versions of',       'If you press this, your own pages are in use again.' ],
        also    => [ 'Visitors will also see your versions of' ],
    );

    # What visitors get of these pages, as the page editor lists them, whose text the tenant changed: now, once a button is
    # pressed, or also, besides the page that is saved. In words, and nothing is promised that a mistake or a switch keeps
    # from them.
    method own_told ( $c, $pages, $when ) {
        my ( @seen, @original );
        for my $page (@$pages) {
            next if !$c->may_start_workflow( $page->{workflow} );
            my $is_original = $self->state_of( $c, $page->{page}, 1 )->{is_original};
            push @{ $is_original ? \@original : \@seen }, $page;
        }
        my ( $start, $none ) = $OWN_TOLD{$when}->@*;
        my $see = $when eq 'now' ? 'see' : 'will see';

        # Of several pages in one sentence, one that everyone can open decides.
        my $about  = 'Registry::DAO::WorkflowSteps::PageEditor';
        my ($widest) = ( ( grep { !defined $_->{seen_only_by} } @seen ), @seen );
        return join ' ',
            ( @seen ? $about->said_of( $widest, "$start: " ) . join( ', ', map { $_->{title} } @seen ) . '.' : $none // () ),
            map { qq{Your version of "$_->{title}" has a problem, so } . $about->said_of( $_, "visitors $see the original." ) } @original;
    }

    # The pages of the request's tenant in the state attention, as the page editor lists them, each with what state_of says.
    # While the tenant's own pages are not shown, none is, and nothing more is asked.
    method needing_attention ($c) {
        my ( $slug, $version, $is_own ) = $self->theme_here($c);
        return [] if !$is_own;
        my $pages = Registry::DAO::WorkflowSteps::PageEditor->pages_of( $c->dao($slug)->db, $version );
        return [ grep { $_->{state} eq 'attention' } map { { %$_, $self->state_of( $c, $_->{page} )->%* } } @$pages ];
    }

    # What was read of this row of the tenant $slug: { page, errors }, whose page is undef when it does not keep its
    # contract. A revision never changes, so each is read once while it is kept, also one that is refused. Two tenants
    # may have revisions of the same id.
    method own_page ( $c, $slug, $version, $row ) {
        my $key  = "$slug " . $row->id;
        return $own_pages{$key} // do {
            my ( $errors, $page ) = $version->read_source( $row->page, $row->source );
            $self->log_once( $c, $key, "Tenant $slug has its own page @{[ $row->page ]}, which cannot be shown, so the shipped one is:"
                    . " revision @{[ $row->id ]}, line $errors->[0]{line}: $errors->[0]{message}" ) if !$page;
            $self->keep( $slug, $key, length $row->source, { page => $page, errors => $errors } );
        };
    }

    # Keeps what was read from a source of this length and gives it back. When there is no room, the oldest goes of the
    # tenant whose pages take the most, so that nobody's long pages push out the short ones of another. What is longer than
    # all that may be kept takes no place.
    method keep ( $slug, $key, $length, $read ) {
        return $read if $length > $MOST_KEPT;
        $own_pages{$key} = $read;
        push $kept{$slug}->@*, [ $key, $length ];
        $kept_of{$slug} += $length;
        $kept_length += $length;
        while ( $kept_length > $MOST_KEPT ) {
            my $most = reduce { $kept_of{$b} > $kept_of{$a} ? $b : $a } sort keys %kept_of;
            my ( $oldest, $its_length ) = @{ shift $kept{$most}->@* };
            delete $own_pages{$oldest};
            $kept_of{$most} -= $its_length;
            $kept_length -= $its_length;
            delete $_->{$most} for $kept{$most}->@* ? () : ( \%kept, \%kept_of );
        }
        return $read;
    }

    # What a visitor sent may have come back from a run as a list, when its name was sent twice, or as a
    # hash, when it was sent as name[x]. The last of a list counts, and a hash is no answer.
    my sub is_text ($sent) { return !ref $sent || blessed $sent }
    my sub as_text ($sent) {
        $sent = $sent->[-1] if ref $sent eq 'ARRAY';
        return is_text($sent) ? $sent : '';
    }

    # A field may have several answers.
    my sub as_answer ($sent) { return ref $sent eq 'ARRAY' ? [ grep { is_text($_) } @$sent ] : as_text($sent) }

    # The kinds of field that a browser sends nothing for when nothing in them is ticked.
    my %IS_TICKED = map { $_ => 1 } qw(checkbox select-multi);

    # The form of $document that a refusal is about, or undef when nothing says which: the one that a valid
    # note names, or the only one there is.
    my sub refused_form ( $document, $refused ) {
        my @forms = $document->nodes('form');
        return @forms == 1 ? $forms[0] : undef if !defined $refused->{form};
        return first { $_->{id} eq $refused->{form} } @forms;
    }

    # What was typed in the form $node, by field, to take the place of its answers so far, %$answers.
    my sub typed_in ( $node, $refused, $answers ) {
        my $typed    = $refused->{typed};
        my %is_blank = map { $_ => 1 } @{ $refused->{shown} // [] }, map {/\A([^\[]+)\[/} keys %$typed;

        # Without a note nothing says whether a box was shown and left blank. An answer it has already is
        # kept, but a default of the page must not tick what a person may have cleared.
        my @fields = @{ $node->{fields} };
        if ( !$refused->{shown} && any { exists $typed->{ $_->{id} } } @fields ) {
            $is_blank{$_} = 1 for grep { !exists $answers->{$_} } map { $_->{id} } grep { $IS_TICKED{ $_->{kind} } } @fields;
        }
        return map { exists $typed->{$_} ? ( $_ => as_answer( $typed->{$_} ) ) : $is_blank{$_} ? ( $_ => '' ) : () } map { $_->{id} } @fields;
    }

    # An address on this site. A browser drops line breaks and tabs, and takes what starts with two slashes,
    # of either kind, for another site.
    my $OURS = qr{\A/(?![/\\])[^\x00-\x20]*\z};

    # The address that the page's forms are sent to, or undef. When the controller gave none, the route may
    # have put the name of its method under this key.
    my sub action_of ($c) {
        my $action = $c->stash('action') // return undef;
        return $action isa Mojo::URL || $action =~ $OURS ? "$action" : undef;
    }

    # The path of the page's own address. A visitor chose it, so one that leads elsewhere becomes the front page's.
    my sub path_of ($c) {
        my $path = $c->req->url->path->to_string;
        return $path =~ $OURS ? $path : '/';
    }

    # What $code gives. A refusal has a class of its own and goes on as it is; any other death names what died.
    my sub naming ( $what, $code ) {
        my $result;
        return $result if eval { $result = $code->(); 1 };
        my $death = $@;
        die ref $death && ref $death ne 'Mojo::Exception' ? $death : "$what: $death";
    }

    # What the forms, values and components of an example page are made of, in place of what a step prepared: invented,
    # and nothing at all where the contract has no example.
    my sub example_data ( $contract, $db ) {
        my $example = $contract->{example} // return {};
        my $data    = $example->($db);
        croak q{the contract's example gave no hash} if ref $data ne 'HASH';
        return $data;
    }

    # What the page's contract gives for what its step prepared, with each answer as the text, or the list of
    # text, that the page shows. Its fields are a copy, because a contract may give the same hashes to everyone.
    method given ( $contract, $step_data ) {
        my $given = $contract->{data} ? $contract->{data}->($step_data) : {};
        croak q{the contract's data gave no hash} if ref $given ne 'HASH';
        my ($unknown) = grep { !$GIVES{$_} } sort keys %$given;
        croak "nothing reads the key $unknown that the contract's data gave" if defined $unknown;

        my %answers = %{ $given->{fields} // {} };
        for my $form ( sort keys %answers ) {
            croak "the contract has no form $form, which its data gave answers of" if !( $contract->{forms} // {} )->{$form};
            my $sent = $answers{$form};
            $answers{$form} = { map { $_ => as_answer( $sent->{$_} ) } keys %$sent };
        }
        return { %$given, fields => \%answers };
    }

    method answers ( $page, $step_data ) {
        return naming( "page $page->{name}", sub { $self->given( $page->{contract}, $step_data )->{fields} } );
    }

    # The page as the renderer takes it. The stash gets the page's title and layout only once all of it is
    # written, so that an error page has nothing of a page that failed.
    method show ( $c, $options ) {
        my $stash = $c->stash;

        # The layout is rendered with the handler that is here.
        delete $stash->{handler};

        # The check of who may see a page looks at no name beside an inline template.
        my $name = defined $options->{inline} ? undef : $options->{template};
        my $page = $c->page_for($name) // croak 'There is no page called ' . ( $name // 'nothing' );
        my ( $html, %of_page ) = naming( "page $name", sub { [ $self->write( $c, $page ) ] } )->@*;
        @$stash{ keys %of_page } = values %of_page;
        return $html;
    }

    # The HTML of the page, and what its layout reads from the stash. A page with is_example shows what its contract and its
    # components invent for people, and nothing of a run or of a form that was refused. Only who gives the page can set that:
    # find_page never does, and nothing that is sent is asked.
    method write ( $c, $page ) {
        my $contract    = $page->{contract};
        my $is_full     = $contract->{frame} eq 'full';
        my $is_fragment = $c->stash('_htmx_fragment');
        my $step_data   = $page->{is_example} ? example_data( $contract, $c->dao->db ) : $c->stash('step_data') // {};
        my $action      = action_of($c);
        my ( $run, $refused, $errors ) = $page->{is_example} ? () : @{ $c->stash }{qw(run refused errors)};

        my $given   = $self->given( $contract, $step_data );
        my %answers = %{ $given->{fields} };

        # A copy, because a contract may give the same hash to everyone.
        my %values = ( %{ $given->{values} // {} }, 'tenant.name' => $c->brand->{display_name} );
        $_ = as_text($_) for values %values;

        # A refused form comes back as it was typed, and the others as they were. When the note says which form it
        # was, it was none of the components'.
        my $refused_form = $refused && refused_form( $page->{document}, $refused );
        my $refused_id   = $refused_form && $refused_form->{id};
        if ($refused_form) {
            my $so_far = $answers{$refused_id} // {};
            $answers{$refused_id} = { %$so_far, typed_in( $refused_form, $refused, $so_far ) };
        }
        my $is_for_components = $refused && !defined $refused->{form};

        my @scripts;
        my $show_component = $self->components( $c, $page, \%values, \@scripts, {
            step_data => $step_data,
            run       => $run,
            action    => $action,
            errors    => $is_for_components ? $refused->{field_errors} : {},
            typed     => $is_for_components ? $refused->{typed} : undef,
        } );

        # The note of which fields a form shows, for a form that a run is waiting for.
        my $sealed = sub ($node) {
            return Registry::FormNote->seal( $c->app->secrets->[0], {
                run      => $run->id,
                page     => $page->{name},
                form     => $node->{id},
                fields   => [ map { $_->{id} } @{ $node->{fields} } ],
                version  => $page->{theme}->number,
                revision => $page->{revision},
            } );
        };
        # Its step refuses these blank, also when an admin took required=yes out of a line.
        my $forms    = $contract->{forms} // {};
        my %required = map {
            my $fields = $forms->{$_}{fields} // {};
            ( $_ => { map { ( $_ => 1 ) } grep { ( $fields->{$_} // {} )->{required} } keys %$fields } )
        } keys %$forms;
        my $written = Registry::PageHtml->render( $page->{document}, {

            # The answer to a form over HTMX goes where the page is, under its heading.
            title_is_shown => $is_fragment ? !!$refused : $contract->{layout} eq 'workflow',
            values         => \%values,
            lists          => $given->{lists},
            fields         => \%answers,
            required       => \%required,
            errors         => {
                form   => [ map { ref eq 'HASH' ? $_->{message} : $_ } @{ ( $refused ? $refused->{errors} : $errors ) // [] } ],
                fields => { $refused_form ? ( $refused_id => $refused->{field_errors} ) : () },
            },
            refused        => { $refused_form ? ( $refused_id => 1 ) : () },
            form           => sub ($node) {
                return {
                    action => $action // croak("the form $node->{id} was given no address to be sent to"),
                    hidden => { blessed $run ? ( _page_note => $sealed->($node) ) : () },
                };
            },
            component      => $show_component,
            photo          => sub ($photo) { return ( $given->{photos} // {} )->{$photo} },
        } );

        # The class tells the styles that an admin wrote what is in it.
        my $class = $is_full ? 'landing-page' : 'page-content';
        my $html  = qq(<div class="$class">\n$written->{html}</div>\n);
        $html .= '<script src="' . xml_escape( $c->static_url . $_ ) . qq(" defer></script>\n) for uniq @scripts;
        return (
            $html,
            title                     => $written->{title} // $contract->{title},
            title_html                => $written->{title_html},
            description               => $contract->{description},
            layout                    => $is_fragment ? undef : $contract->{layout},
            no_container              => $is_full,
            enable_background_effects => $is_full,
        );
    }

    # The code that Registry::PageHtml calls for each block of a component. It adds the scripts of those it
    # shows to @$scripts. $page is theirs, and %$known is what every component on this page is told.
    method components ( $c, $page, $values, $scripts, $known ) {
        my ( $dao, $requester );    # one for the page, asked for by its first component
        my %count;
        $count{ $_->{name} }++ for $page->{document}->nodes('component');
        my $text_of = sub (@nodes) {
            return join '', map { $_->{type} eq 'value' ? $values->{ $_->{name} } // croak "the value $_->{name} is missing" : $_->{text} } @nodes;
        };
        return sub ( $node, $number, $heading_level, $has_title ) {
            my $name      = $node->{name};
            my $component = $page->{theme}->component($name);
            my $roles     = $component->roles;
            $dao       //= $c->dao;
            $requester //= $c->requester;
            return Mojo::ByteStream->new('') if $roles ne 'everyone' && !Registry::Guard::has_role( $dao->db, $requester, @$roles );

            # For the connector a private one is not even asked for its data.
            return $c->private_details( sub { } ) if $component->is_private && $c->stash('registry.for_connector');

            my $is_invented = $page->{is_example} && $roles ne 'everyone';
            my %options     = map { $_->{name} => $text_of->( @{ $_->{parts} } ) } @{ $node->{options} };
            my $heading     = $node->{heading} && $text_of->( @{ $node->{heading} } );
            return naming( "the platform web component $name", sub {
                my %request = (
                    %$known,
                    tenant        => $requester->{tenant},
                    person        => $requester->{user} && { $requester->{user}->%* },
                    roles         => [ grep { length } $requester->{role} // '' ],
                    path          => path_of($c),
                    query         => { $c->req->query_params->pairs->@* },    # of a name sent twice, the last
                    number        => $number,
                    count         => $count{$name},
                    heading_level => $heading_level,
                    has_title     => $has_title,

                    # Its own copies, as %$known is every component's.
                    errors        => { $known->{errors}->%* },
                    typed         => $known->{typed} && { $known->{typed}->%* },
                );
                my @asked_with = ( $dao->db, \%options, \%request );
                my $data       = $is_invented ? $component->example(@asked_with) : $component->data(@asked_with);
                if ( !defined $data ) {
                    $c->log->warn("The page $page->{name} of the tenant $requester->{tenant} is shown without the platform web component $name: it had nothing to show");
                    return Mojo::ByteStream->new('');
                }
                croak 'its ' . ( $is_invented ? 'example' : 'data' ) . ' is no hash' if ref $data ne 'HASH';

                push @$scripts, $component->script // ();
                return Mojo::ByteStream->new( "<$name>\n" . $self->component_html( $c, $page, $name, {
                    %$data,
                    heading       => defined $heading && $heading =~ $SEEN ? $heading : undef,
                    heading_level => $heading_level,
                    number        => $number,
                    options       => \%options,
                } ) . "</$name>\n" );
            } );
        };
    }

    # The component's template, given this data in a stash of its own: what the application keeps there for
    # the request, and nothing of the page. The text of the theme's file is handed over, not a name, because
    # the renderer finds names in templates/ and not in a theme.
    method component_html ( $c, $page, $name, $data ) {
        my $file  = $page->{theme}->component_file($name);
        my $text  = path($file)->slurp('UTF-8') // croak "$file is not saved as UTF-8";
        my $stash = $c->stash;
        local $c->{stash} = {
            %$data,
            %$stash{ grep { /\./ || $_ eq 'current_user' || $_ eq '_htmx_fragment' } keys %$stash },
            'mojo.content' => {},
        };
        my $renderer = $c->app->renderer;
        $renderer->handlers->{ep}->( $renderer, $c, \my $html, { inline => $text } );
        return $html;
    }
}

1;

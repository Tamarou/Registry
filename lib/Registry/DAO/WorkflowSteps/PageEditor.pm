# ABOUTME: The page editor's one step, which never completes: every answer is one of its screens.
# ABOUTME: It asks first whether the workflow is Registry's own and who is there, because any workflow may name this class.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PageEditor :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'not yet';
    use DateTime::Format::Pg;
    use List::Util qw(any first uniq);
    use Registry::DAO::Tenant;
    use Registry::DAO::ThemePage;
    use Registry::DAO::ThemeSettings;
    use Registry::DAO::User;
    use Registry::DAO::Workflow;
    use Registry::Guard;
    use Registry::PageFormat;
    use Registry::PageFormat::Kinds qw(cut);
    use Registry::PageFormat::Mistakes;
    use Registry::PageReader;
    use Registry::Theme;
    use Registry::Refusal;
    use Registry::Theme::Help;

    # The workflow whose page is a tenant's front page, unless / shows another.
    my $STOREFRONT = 'tenant-storefront';

    # How many characters of a refused text are shown again. Every tenant waits while the server writes them, and a request
    # may hold sixteen million. What is longer is still in the browser, one step back.
    my $MOST_SHOWN = 500_000;

    # How often all admins of a tenant may save a page or put one back in a minute, together. A text that is refused is read
    # like any other.
    my $MOST_PRESSED = 20;

    # What Registry::WorkflowRunner limits for this form, or undef. It says _must_wait when there were more.
    sub most_in_a_minute ( $self, $form ) { return ( $form->{do} // '' ) =~ /\A(?:save|put-back|start-again)\z/ ? $MOST_PRESSED : undef }

    # How many versions of a page its history lists.
    my $MOST_LISTED = 50;

    # A POST to the workflow's own address would start a run and drop the promise of a save, so it is
    # answered 405. A form posts to its run. A GET starts a run, because there is no landing page.
    sub page_only ($class) { 1 }

    # The workflow that Registry ships for this step. No tenant can take its slug.
    my $EDITOR = 'page-editor';

    # Dies with a refusal unless $workflow is Registry's own editor, because a tenant can put this step into a workflow
    # that it makes, whether it has the editor or not, and unless $user, whom the server named, is an admin of the tenant
    # whose schema $db is on.
    my sub refuse_unless_editing ( $db, $workflow, $user ) {
        die Registry::Refusal->for_guard($EDITOR) if !$workflow || $workflow->slug ne $EDITOR || $workflow->authored_by ne 'registry';
        $user //= {};
        my $tenant  = Registry::DAO::Tenant->schema_slug($db);
        my $role    = Registry::DAO::Tenant->role_in( $db, $tenant, $user->{id} );
        my $refusal = Registry::Guard::step_refusal( $db, { user => $user, role => $role, tenant => $tenant }, 'admin' );
        die $refusal if $refusal;
        return;
    }

    # Every kind of person who may open a page, in the order in which the preview offers them.
    my @ANYONE = qw(visitor parent student staff admin);

    # Who sees a page that not everyone can open, as these of @ANYONE, in words: Staff and admins.
    my %MANY = ( parent => 'parents', student => 'students', staff => 'staff', admin => 'admins' );
    my sub in_words (@roles) {
        my @who  = map { $MANY{$_} } @roles;
        my $last = pop @who // return undef;
        return ucfirst( @who ? join( ', ', @who ) . " and $last" : $last );
    }

    # said_of( $page, $words ) -> these words, which say what everyone or visitors see, with those who can open the page in
    # their place. $page is as pages_of gives it.
    sub said_of ( $class, $page, $words ) {
        my $who = $page->{seen_only_by} // return $words;
        return $words =~ s{\b(everyone|visitors)( (?:will |also |already )*)sees?\b}{ ( $1 eq lc $1 ? lcfirst $who : $who ) . "$2see" }egir;
    }

    # pages_of( $db, $theme ) -> the pages of this version whose workflow the tenant has, each { page, title, workflow,
    # address, has_other_front, seen_by, seen_only_by }: first the one at /, then by the workflow's slug and in the order of its steps. address
    # is where it is seen, or where the way to it starts. has_other_front says that / shows another page than this one,
    # which is made to be the front page. seen_by has each kind of person who can open it, of @ANYONE, and seen_only_by says
    # it in words, or is undef when visitors can.
    sub pages_of ( $class, $db, $theme ) {
        $db = $db->db if $db isa Registry::DAO;
        my $tenant = Registry::DAO::Tenant->find( $db, { slug => Registry::DAO::Tenant->schema_slug($db) } );
        my $front  = Registry::DAO::Workflow->storefront( $db, $tenant ) // '';

        my %steps;    # by workflow, those that have a page
        for my $name ( $theme->page_names->@* ) {
            my ( $slug, $step ) = split m{/}, $name;
            push $steps{$slug}->@*, $step;
        }
        my @pages;
        for my $slug ( sort { ( $b eq $front ) <=> ( $a eq $front ) || $a cmp $b } keys %steps ) {
            my $workflow = Registry::DAO::Workflow->find( $db, { slug => $slug } ) // next;
            my $ordered  = $workflow->get_ordered_steps($db);
            my %place    = map { $ordered->[$_]{slug} => $_ } keys @$ordered;
            my %may_open = map { $_ => 1 } $workflow->public ? @ANYONE : @{ $workflow->roles // [] };
            for my $step ( sort { ( $place{$a} // @$ordered ) <=> ( $place{$b} // @$ordered ) || $a cmp $b } $steps{$slug}->@* ) {
                my $contract  = $theme->contract("$slug/$step");
                my $has_other = $slug eq $STOREFRONT && $front && $front ne $slug;
                push @pages, {
                    page            => "$slug/$step",
                    title           => $has_other ? $contract->{title} : $contract->{describe}{page},
                    workflow        => $slug,
                    address         => $slug eq $front ? '/' : "/$slug",
                    has_other_front => $has_other ? 1 : 0,
                    seen_by         => [ grep { $may_open{$_} } @ANYONE ],
                    seen_only_by    => $workflow->public ? undef : in_words( grep { $may_open{$_} } @ANYONE ),
                };
            }
        }
        return \@pages;
    }

    # The version of the theme whose pages are edited, whether people see the tenant's own, and whether the tenant is on
    # that version. One that is not in this release is shown as Registry::Plugin::Pages shows it.
    my sub theme_of ($db) {
        my $settings = Registry::DAO::ThemeSettings->of($db);
        my $is_here  = any { $_ eq $settings->version } Registry::Theme->numbers;
        my $theme    = Registry::Theme->version( $is_here ? $settings->version : Registry::Theme->newest );
        return ( $theme, $is_here && $settings->is_own ? 1 : 0, $is_here );
    }

    # page_called( $db, $name ) -> the page of this name as pages_of gives it, and the version of the theme in which it is
    # edited, or nothing when the tenant has none of that name.
    sub page_called ( $class, $db, $name ) {
        my ($theme) = theme_of($db);
        my $page    = first { $_->{page} eq $name } $class->pages_of( $db, $theme )->@*;
        return $page ? ( $page, $theme ) : ();
    }

    # The name of the user $id in the tenant's own users, or undef when they are not there.
    my sub name_of ( $db, $id ) {
        my $user = Registry::DAO::User->find( $db, { id => $id } );
        return $user && ( $user->name || $user->username );
    }

    # A time of the database as { iso, words }.
    my sub time_of ($saved_at) {
        my $at = DateTime::Format::Pg->parse_timestamptz($saved_at)->set_time_zone('UTC');
        return { iso => $at->strftime('%Y-%m-%dT%H:%M:%SZ'), words => $at->strftime('%B %d, %Y at %I:%M %p UTC') };
    }

    # Who saved this revision, and when.
    my sub saved ( $db, $revision ) { return { by => name_of( $db, $revision->saved_by ), at => time_of( $revision->saved_at ) } }

    # The same with its number in the history of its page.
    my sub version_of ( $db, $revision ) { return { saved( $db, $revision )->%*, number => Registry::DAO::ThemePage->number_of( $db, $revision ) } }

    # Whether this revision, if there is one, is another text than the shipped one.
    my sub is_changed ( $theme, $revision ) {
        return $revision && $revision->source ne Registry::PageReader->with_lf( $theme->source( $revision->page ) );
    }

    # The list of pages. What state each is in, the page itself asks (page_state), because only Registry::Plugin::Pages
    # keeps the pages that were read.
    my sub list_screen ( $class, $db ) {
        my ( $theme, $is_own, $is_here ) = theme_of($db);
        my @pages = $class->pages_of( $db, $theme )->@*;
        my @changed;
        for my $page (@pages) {
            my $revision = Registry::DAO::ThemePage->current( $db, $page->{page}, $theme->number );
            $page->{saved} = $revision && saved( $db, $revision );
            push @changed, $page if is_changed( $theme, $revision );
        }
        return { name => 'list', title => 'Pages', is_own => $is_own, pages => \@pages, changed => \@changed, come_back => $is_own || !$is_here ? [] : \@changed };
    }

    # The pages besides $page whose changes visitors may see once the tenant's own are shown. None while they are.
    my sub come_back ( $db, $theme, $is_own, $page, $pages ) {
        return [] if $is_own;
        return [ grep { $_ != $page && is_changed( $theme, Registry::DAO::ThemePage->current( $db, $_->{page}, $theme->number ) ) } @$pages ];
    }

    # What the page of this name may use (Registry::Theme::Help), and the records that it may name, each { name, typed }.
    # One that no page can name is left out.
    my sub help_of ( $db, $theme, $name ) {
        my %is_kind = map { $_ => 1 } grep {defined} map { $_->{of} } map { values $_->{options}->%* } values $theme->contract($name)->{components}->%*;
        my ( %records, @named );
        for my $kind ( sort keys %is_kind ) {
            $records{$kind} = [ map { { name => $_->name, slug => $_->slug } } Registry::DAO::ThemePage->records( $db, $kind )->@* ];
            push @named, grep { defined $_->{typed} } map { { name => $_->{name}, typed => scalar Registry::Theme::Help->typed( $_->{slug} ) } } $records{$kind}->@*;
        }
        return { Registry::Theme::Help->of( $theme, $name, \%records )->%*, records => \@named, writing => Registry::Theme::Help->writing };
    }

    # The screen of the page $name, or undef when the tenant has none of that name. %form is what stands in its form, text
    # and opened, and what is said of it.
    my sub edit_screen ( $class, $db, $name, %form ) {
        my ( $theme, $is_own ) = theme_of($db);
        my $pages  = $class->pages_of( $db, $theme );
        my $page   = first { $_->{page} eq $name } @$pages or return undef;
        return {
            name      => 'edit',
            title     => $page->{title},
            page      => $page,
            is_own    => $is_own,
            come_back => come_back( $db, $theme, $is_own, $page, $pages ),
            help      => help_of( $db, $theme, $name ),
            %form,
        };
    }

    # The page as people see it, to be edited, or undef. The form holds the id of the newest revision even when it is not
    # what people see, or one's own save would be called somebody else's.
    my sub opened_screen ( $class, $db, $name ) {
        my ( $theme, $is_own ) = theme_of($db);
        return undef if ref $name || !$theme->contract($name);
        my $newest   = Registry::DAO::ThemePage->current( $db, $name, $theme->number );
        my $is_shown = $newest && $is_own;
        return edit_screen( $class, $db, $name,
            text      => Registry::PageReader->with_lf( $is_shown ? $newest->source : $theme->source($name) ),
            opened    => $newest ? $newest->id : '',
            is_opened => 1,
            kept      => !$is_own && is_changed( $theme, $newest ) ? version_of( $db, $newest ) : undef,
        );
    }

    # The history of the page $name, or undef when the tenant has none of that name: its newest versions without their
    # texts, or the version $revision alone, with its text. %more is what is said, and opened, when it is not the newest now.
    my sub history_screen ( $class, $db, $name, $revision = undef, %more ) {
        my ( $theme, $is_own ) = theme_of($db);
        my $pages  = $class->pages_of( $db, $theme );
        my $page   = first { $_->{page} eq $name } @$pages or return undef;
        my $newest = Registry::DAO::ThemePage->current( $db, $name, $theme->number );
        my %screen = (
            name   => 'history',
            title  => qq{History of "$page->{title}"},
            page   => $page,
            is_own => $is_own,
            newest => $newest ? $newest->id : '',
            opened => $newest ? $newest->id : '',
        );
        if ($revision) {
            return { %screen, version => { id => $revision->id, text => $revision->source, is_original => !is_changed( $theme, $revision ), version_of( $db, $revision )->%* }, come_back => come_back( $db, $theme, $is_own, $page, $pages ), %more };
        }
        my @saves = Registry::DAO::ThemePage->saves( $db, $name, $MOST_LISTED + 1, Registry::PageReader->with_lf( $theme->source($name) ) )->@*;
        my $left  = @saves > $MOST_LISTED && pop @saves;
        my %name  = map { $_ => name_of( $db, $_ ) } uniq map { $_->{saved_by} } @saves;
        return {
            %screen,
            versions     => [ map { { $_->%{qw(id is_original number same_as)}, by => $name{ $_->{saved_by} }, at => time_of( $_->{saved_at} ) } } @saves ],
            most         => $left ? $MOST_LISTED : undef,
            has_original => $is_own && is_changed( $theme, $newest ) ? 1 : 0,
            %more,
        };
    }

    # What a screen has when its page says that nothing was done. The record of processed steps calls that refused.
    my @REFUSALS = qw(asks errors failed is_gone is_missing is_too_much must_wait newer no_page);

    my sub answer ($screen) {
        return { stay => 1, template_data => { screen => $screen }, ( any { defined $screen->{$_} } @REFUSALS ) ? ( step_outcome => 'refused' ) : () };
    }

    # What an address with a view asks for: a page's history, or one version of it. Undef when there is no such thing.
    my sub asked_history ( $class, $db, $params ) {
        my ( $name, $view, $id ) = @$params{qw(page view revision)};
        return undef if $view ne 'history';
        my $revision = exists $params->{revision} ? Registry::DAO::ThemePage->revision( $db, $name, $id ) // return undef : undef;
        return history_screen( $class, $db, $name, $revision );
    }

    # The first line of what a save died of, for the log. The lines after it may hold what was typed.
    my sub reason_of ($death) { return substr "$death" =~ s/\R.*//sr, 0, 200 }

    # Saves the page of the form. Whatever comes of it, the answer has the typed text, because it is nowhere else. One
    # that is too long for a page is only shown again: nothing here goes through it.
    my sub save ( $class, $db, $form ) {
        my $name     = $form->{page};
        my $too_long = Registry::PageFormat->too_long( $form->{source} );
        my $text     = $too_long ? $form->{source} : Registry::PageReader->with_lf( $form->{source} );
        my ( $theme, $was_own ) = theme_of($db);

        my $is_ticked = ( $form->{make_own} // '' ) eq '1';
        my $opened    = '';

        # The text is in the box and nowhere else, until it says otherwise.
        my $told = sub (%more) {
            return answer( edit_screen( $class, $db, $name, text => $text, opened => $opened, is_unsaved => 1, is_ticked => $is_ticked, %more )
                    // { name => 'edit', title => 'Pages', page => undef, text => $text, is_unsaved => 1, no_page => cut($name) } );
        };
        return $told->() if !any { $_->{page} eq $name } $class->pages_of( $db, $theme )->@*;

        # An id that names no revision of this page says that none was seen.
        my $seen = Registry::DAO::ThemePage->revision( $db, $name, ref $form->{opened} ? undef : $form->{opened} );
        $opened = $seen->id if $seen;
        return $told->( must_wait => 1 ) if $form->{_must_wait};

        # The question, and what is wrong with the text besides, so that nobody ticks the box only to be refused again.
        my $asks = !$was_own && !$is_ticked;
        return $told->( asks => $asks, errors => [ { message => $too_long->{message} } ] ) if $too_long;
        my $quoted = sub ($found) { return Registry::PageFormat::Mistakes->with_quotes( $found // [], $text ) };
        my $failed = sub ($death) { return $told->( failed => reason_of($death) ) };
        return Registry::DAO::ThemePage->read_p( $db, { page => $name, source => $text, base_version => $theme->number } )
            ->then( sub ($read) { return $told->( asks => 1, errors => $quoted->( $read->{errors} ) ) }, $failed ) if $asks;

        return Registry::DAO::ThemePage->save_p( $db, {
            page         => $name,
            source       => $text,
            base_version => $theme->number,
            saved_by     => $form->{user}{id},
            opened       => $opened || undef,

            # Not when they are shown already: somebody may go back to the shipped pages while this one is read.
            make_own => !$was_own,
        } )->then(
            sub ($result) {
                return $told->( errors => $quoted->( $result->{errors} ) ) if $result->{errors};
                if ( my $newer = $result->{newer} ) {
                    return $told->( opened => $newer->id, newer => { version_of( $db, $newer )->%*, text => $newer->source, is_yours => $newer->saved_by eq $form->{user}{id} } );
                }
                my $page = $result->{page};
                return $told->( opened => $page ? $page->id : '', is_unsaved => 0, is_ticked => 0, done => $page ? 'saved' : $was_own ? 'nothing' : 'shown', hints => $quoted->( $result->{hints} ) );
            },
            $failed,
        );
    }

    # Saves an earlier version of the form's page again, or its original text. Whatever comes of it, the answer is the
    # history as it is then, or the version alone while its question waits for a tick.
    my sub go_back ( $class, $db, $form, $is_original ) {
        my $name = $form->{page} // '';
        my ( $theme, $was_own ) = theme_of($db);
        my $told = sub (%more) { return answer( history_screen( $class, $db, $name, undef, %more ) // { list_screen( $class, $db )->%*, is_gone => 1 } ) };
        return $told->() if !any { $_->{page} eq $name } $class->pages_of( $db, $theme )->@*;

        return $told->( must_wait => 1 ) if $form->{_must_wait};

        # An id that names no revision of this page says that none was seen.
        my $seen   = Registry::DAO::ThemePage->revision( $db, $name, $form->{opened} );
        my $opened = $seen ? $seen->id : '';
        my ( $text, $number );
        if ($is_original) {
            return $told->( done => 'original already' ) if !$was_own || !is_changed( $theme, Registry::DAO::ThemePage->current( $db, $name, $theme->number ) );
            $text = $theme->source($name);
        }
        else {
            my $revision = Registry::DAO::ThemePage->revision( $db, $name, $form->{revision} ) // return $told->( is_missing => 1 );
            return answer( history_screen( $class, $db, $name, $revision, opened => $opened, asks => 1 ) ) if !$was_own && ( $form->{make_own} // '' ) ne '1';
            $text   = $revision->source;
            $number = Registry::DAO::ThemePage->number_of( $db, $revision );
        }
        return Registry::DAO::ThemePage->save_p( $db, {
            page         => $name,
            source       => $text,
            base_version => $theme->number,
            saved_by     => $form->{user}{id},
            opened       => $opened || undef,
            make_own     => !$was_own,
        } )->then(
            sub ($result) {
                return $told->( chosen => $number, errors => Registry::PageFormat::Mistakes->with_quotes( $result->{errors}, $text ) ) if $result->{errors};
                if ( my $newer = $result->{newer} ) {
                    return $told->( newer => { version_of( $db, $newer )->%*, is_yours => $newer->saved_by eq $form->{user}{id} } );
                }
                return $told->( done => 'original' ) if $is_original;
                my $page = $result->{page};
                return $told->( done => $was_own && $page->id eq $opened ? 'same' : 'put back', chosen => $number, now => Registry::DAO::ThemePage->number_of( $db, $page ) );
            },
            sub ($death) { return $told->( failed => reason_of($death) ) },
        );
    }

    # Shows visitors the tenant's own pages, or the original ones, and answers with the list, which says which. For the
    # whole site, so no page is opened and nothing is lost when somebody saves meanwhile.
    my sub show_pages ( $class, $db, $is_own ) {
        my $settings = Registry::DAO::ThemeSettings->of($db);
        my $screen   = list_screen( $class, $db );
        return answer( { %$screen, has_none => 1 } ) if $is_own && !$screen->{is_own} && !$screen->{come_back}->@*;
        if ( $screen->{is_own} != $is_own ) {
            Registry::DAO::ThemeSettings->save( $db, { version => $settings->version, is_own => $is_own } );
            $screen = list_screen( $class, $db );
        }
        return answer( { %$screen, done => $screen->{is_own} ? 'own' : 'original' } );
    }

    # What each word of a form that has no text does.
    my %DOES = (
        'put-back'    => sub ( $class, $db, $form ) { return go_back( $class, $db, $form, 0 ) },
        'start-again' => sub ( $class, $db, $form ) { return go_back( $class, $db, $form, 1 ) },
        'use-shipped' => sub ( $class, $db, $ ) { return show_pages( $class, $db, 0 ) },
        'use-own'     => sub ( $class, $db, $ ) { return show_pages( $class, $db, 1 ) },
    );

    # A form says in `do` what it asks for. One that lacks what its word needs is none of the editor's: it gets the list.
    method process ( $db, $form, $run = undef ) {
        refuse_unless_editing( $db, $self->workflow($db), $form->{user} );    # the controller's; it drops a posted one
        return answer( { list_screen( ref $self, $db )->%*, is_too_much => 1 } ) if $form->{_is_cut};
        if ( my $does = $DOES{ $form->{do} // '' } ) { return $does->( ref $self, $db, $form ) }
        my $is_whole = !grep { !defined || ref } @$form{qw(page source)};
        my $is_shown = $is_whole && length $form->{source} <= $MOST_SHOWN;
        return save( ref $self, $db, $form ) if ( $form->{do} // '' ) eq 'save' && $is_shown;
        return answer( { list_screen( ref $self, $db )->%*, is_too_much => $is_whole && !$is_shown ? 1 : undef } );
    }

    # All under one key, because an .ep page gets each key as a variable, and some names are taken.
    method prepare_template_data ( $db, $run, $params = {} ) {
        refuse_unless_editing( $db, $self->workflow($db), $run && $run->data->{user} );    # the controller's too, which no form can send
        return { screen => list_screen( ref $self, $db ) } if !exists $params->{page};
        my $screen = exists $params->{view} ? asked_history( ref $self, $db, $params ) : opened_screen( ref $self, $db, $params->{page} );
        return $screen ? { screen => $screen } : { _not_found => 1 };
    }
}

1;

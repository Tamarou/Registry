# ABOUTME: The page editor's one step, which never completes: every answer is one of its screens.
# ABOUTME: It asks again who is there before it does or shows anything, because any workflow may name this class.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PageEditor :isa(Registry::DAO::WorkflowStep) {
    use DateTime::Format::Pg;
    use List::Util qw(any first);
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
    use Registry::Theme::Help;

    # The workflow whose page is a tenant's front page, unless / shows another.
    my $STOREFRONT = 'tenant-storefront';

    # How many characters of a refused text are shown again. Every tenant waits while the server writes them, and a request
    # may hold sixteen million. What is longer is still in the browser, one step back.
    my $MOST_SHOWN = 500_000;

    # A POST to the workflow's own address would start a run and drop the promise of a save, so it is
    # answered 405. A form posts to its run. A GET starts a run, because there is no landing page.
    sub page_only ($class) { 1 }

    # Dies with a refusal unless $user, whom the server named, is an admin of the tenant whose schema $db is on.
    my sub refuse_unless_admin ( $db, $user ) {
        $user //= {};
        my $tenant  = Registry::DAO::Tenant->schema_slug($db);
        my $role    = Registry::DAO::Tenant->role_in( $db, $tenant, $user->{id} );
        my $refusal = Registry::Guard::step_refusal( $db, { user => $user, role => $role, tenant => $tenant }, 'admin' );
        die $refusal if $refusal;
        return;
    }

    # pages_of( $db, $theme ) -> the pages of this version whose workflow the tenant has, each { page, title, workflow,
    # address, has_other_front }: first the one at /, then by the workflow's slug and in the order of its steps. address
    # is where it is seen, or where the way to it starts. has_other_front says that / shows another page than this one,
    # which is made to be the front page.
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
            for my $step ( sort { ( $place{$a} // @$ordered ) <=> ( $place{$b} // @$ordered ) || $a cmp $b } $steps{$slug}->@* ) {
                my $contract  = $theme->contract("$slug/$step");
                my $has_other = $slug eq $STOREFRONT && $front && $front ne $slug;
                push @pages, {
                    page            => "$slug/$step",
                    title           => $has_other ? $contract->{title} : $contract->{describe}{page},
                    workflow        => $slug,
                    address         => $slug eq $front ? '/' : "/$slug",
                    has_other_front => $has_other ? 1 : 0,
                };
            }
        }
        return \@pages;
    }

    # The version of the theme whose pages are edited, and whether people see the tenant's own. One that is not in this
    # release is shown as Registry::Plugin::Pages shows it.
    my sub theme_of ($db) {
        my $settings = Registry::DAO::ThemeSettings->of($db);
        my $is_here  = any { $_ eq $settings->version } Registry::Theme->numbers;
        my $theme    = Registry::Theme->version( $is_here ? $settings->version : Registry::Theme->newest );
        return ( $theme, $is_here && $settings->is_own ? 1 : 0 );
    }

    # Who saved this revision, by the name in the tenant's own users or undef when they are not there, and when: { iso, words }.
    my sub saved ( $db, $revision ) {
        my $user = Registry::DAO::User->find( $db, { id => $revision->saved_by } );
        my $at   = DateTime::Format::Pg->parse_timestamptz( $revision->saved_at )->set_time_zone('UTC');
        return {
            by => $user && ( $user->name || $user->username ),
            at => { iso => $at->strftime('%Y-%m-%dT%H:%M:%SZ'), words => $at->strftime('%B %d, %Y at %I:%M %p UTC') },
        };
    }

    # Whether this revision, if there is one, is another text than the shipped one.
    my sub is_changed ( $theme, $revision ) {
        return $revision && $revision->source ne Registry::PageReader->with_lf( $theme->source( $revision->page ) );
    }

    # The list of pages. What state each is in, the page itself asks (page_state), because only Registry::Plugin::Pages
    # keeps the pages that were read.
    my sub list_screen ( $class, $db ) {
        my ( $theme, $is_own ) = theme_of($db);
        my @pages = $class->pages_of( $db, $theme )->@*;
        for my $page (@pages) {
            my $revision = Registry::DAO::ThemePage->current( $db, $page->{page}, $theme->number );
            $page->{saved} = $revision && saved( $db, $revision );
        }
        return { name => 'list', title => 'Pages', is_own => $is_own, pages => \@pages };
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
        return { Registry::Theme::Help->of( $theme, $name, \%records )->%*, records => \@named };
    }

    # The screen of the page $name, or undef when the tenant has none of that name. %form is what stands in its form, text
    # and opened, and what is said of it.
    my sub edit_screen ( $class, $db, $name, %form ) {
        my ( $theme, $is_own ) = theme_of($db);
        my $pages  = $class->pages_of( $db, $theme );
        my $page   = first { $_->{page} eq $name } @$pages or return undef;
        my @others = $is_own ? () : grep { is_changed( $theme, Registry::DAO::ThemePage->current( $db, $_->{page}, $theme->number ) ) } grep { $_ != $page } @$pages;
        return {
            name      => 'edit',
            title     => $page->{title},
            page      => $page,
            is_own    => $is_own,
            come_back => [ map { $_->{title} } @others ],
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
            kept      => !$is_own && is_changed( $theme, $newest ) ? saved( $db, $newest )->{at} : undef,
        );
    }

    my sub answer ($screen) { return { stay => 1, template_data => { screen => $screen } } }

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
        return $told->( asks => 1 ) if !$was_own && !$is_ticked;
        return $told->( errors => [ { message => $too_long->{message} } ] ) if $too_long;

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
                return $told->( errors => Registry::PageFormat::Mistakes->with_quotes( $result->{errors}, $text ) ) if $result->{errors};
                if ( my $newer = $result->{newer} ) {
                    return $told->( opened => $newer->id, newer => { saved( $db, $newer )->%*, text => $newer->source, is_yours => $newer->saved_by eq $form->{user}{id} } );
                }
                my $page = $result->{page};
                return $told->( opened => $page ? $page->id : '', is_unsaved => 0, is_ticked => 0, done => $page ? 'saved' : $was_own ? 'nothing' : 'shown' );
            },
            sub ($death) { return $told->( failed => reason_of($death) ) },
        );
    }

    # A form says in `do` what it asks for. One that lacks what its word needs is none of the editor's: it gets the list.
    method process ( $db, $form, $run = undef ) {
        refuse_unless_admin( $db, $form->{user} );    # the controller's; it drops a posted one
        my $is_whole = !grep { !defined || ref } @$form{qw(page source)};
        my $is_shown = $is_whole && length $form->{source} <= $MOST_SHOWN;
        return save( ref $self, $db, $form ) if ( $form->{do} // '' ) eq 'save' && $is_shown;
        return answer( { list_screen( ref $self, $db )->%*, is_too_much => $is_whole && !$is_shown } );
    }

    # All under one key, because an .ep page gets each key as a variable, and some names are taken.
    method prepare_template_data ( $db, $run, $params = {} ) {
        refuse_unless_admin( $db, $run && $run->data->{user} );    # the controller's too, which no form can send
        return { screen => list_screen( ref $self, $db ) } if !exists $params->{page};
        my $screen = opened_screen( ref $self, $db, $params->{page} );
        return $screen ? { screen => $screen } : { _not_found => 1 };
    }
}

1;

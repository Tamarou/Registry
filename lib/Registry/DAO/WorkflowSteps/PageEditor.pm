# ABOUTME: The page editor's one step, which never completes: every answer is one of its screens.
# ABOUTME: It asks again who is there before it does or shows anything, because any workflow may name this class.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::PageEditor :isa(Registry::DAO::WorkflowStep) {
    use List::Util qw(any);
    use Registry::DAO::Tenant;
    use Registry::DAO::ThemePage;
    use Registry::DAO::ThemeSettings;
    use Registry::DAO::User;
    use Registry::DAO::Workflow;
    use Registry::Guard;
    use Registry::Theme;

    # The workflow whose page is a tenant's front page, unless / shows another.
    my $STOREFRONT = 'tenant-storefront';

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

    # Who saved the newest revision of the page, by the name in the tenant's own users or undef when they are not there, and when.
    my sub saved ( $db, $theme, $name ) {
        my $revision = Registry::DAO::ThemePage->current( $db, $name, $theme->number ) // return undef;
        my $user     = Registry::DAO::User->find( $db, { id => $revision->saved_by } );
        return { by => $user && ( $user->name || $user->username ), at => $revision->saved_at };
    }

    # The list of pages. What state each is in, the page itself asks (page_state), because only Registry::Plugin::Pages
    # keeps the pages that were read. A version that is not in this release is shown as that plugin shows it.
    my sub list_screen ( $class, $db ) {
        my $settings = Registry::DAO::ThemeSettings->of($db);
        my $is_here  = any { $_ eq $settings->version } Registry::Theme->numbers;
        my $theme    = Registry::Theme->version( $is_here ? $settings->version : Registry::Theme->newest );
        return {
            name   => 'list',
            is_own => $is_here && $settings->is_own ? 1 : 0,
            pages  => [ map { { %$_, saved => saved( $db, $theme, $_->{page} ) } } $class->pages_of( $db, $theme )->@* ],
        };
    }

    # A form says in `do` what it asks for. Nothing is built yet, so the answer is always the list.
    method process ( $db, $form, $run = undef ) {
        refuse_unless_admin( $db, $form->{user} );    # the controller's; it drops a posted one
        return { stay => 1, template_data => { screen => list_screen( ref $self, $db ) } };
    }

    # All under one key, because an .ep page gets each key as a variable, and some names are taken.
    method prepare_template_data ( $db, $run, $params = {} ) {
        refuse_unless_admin( $db, $run && $run->data->{user} );    # the controller's too, which no form can send
        return { screen => list_screen( ref $self, $db ) };
    }
}

1;

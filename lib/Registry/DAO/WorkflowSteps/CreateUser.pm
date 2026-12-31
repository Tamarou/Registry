# ABOUTME: user-creation's last step: creates the account from its name, email and type, and can send its invitation.
# ABOUTME: Refuses an address someone here already has, and an administrator made by anyone but one.
use 5.42.0;
use utf8;
use Object::Pad;

use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::User;
use Registry::DAO::Workflow;

class Registry::DAO::WorkflowSteps::CreateUser :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'access';
    use experimental 'keyword_any';

    # What is wrong with this name and address, each a text, or nothing. Sign-in is by a link sent to the
    # address, so an account without one is an account nobody can use.
    my sub wrong ( $name, $email ) {
        return 'Give their name.' if !length $name;
        return 'Give an email address they can sign in with.' if $email !~ /\A[^\s\@]+\@[^\s\@]+\.[^\s\@]+\z/;
        return;
    }
    my sub given ($data) { return map { ref $_ ? '' : trim( $_ // '' ) } $data->@{qw( name email )} }

    # The page that asks for them is a plain step.
    method refuse_answers ( $slug, $data ) { return $slug eq 'info' ? wrong( given($data) ) : () }

    method process ( $db, $form_data, $run = undef ) {
        $run //= do { my ($w) = $self->workflow($db); $w->latest_run($db) };

        # The review page may correct the name and address, and nothing else: the
        # account type is the one the earlier page asked for.
        my $data = { $run->data->%* };
        !ref $form_data->{$_} && length( $form_data->{$_} // '' ) and $data->{$_} = $form_data->{$_} for qw( name email );
        my ( $name, $email ) = given($data);

        my ($why) = wrong( $name, $email );
        $why //= "Someone here already has the address $email." if Registry::DAO::User->email_taken( $db, $email, schema => $data->{__tenant_slug} );
        # What the review page shows again. An invitation that was unticked stays so.
        my %typed = ( typed => { $form_data->%{qw( name email )}, send_invitation => $form_data->{send_invitation} ? 1 : 0 } );
        return { stay => 1, errors => [$why], %typed } if $why;

        my %user_data = (
            __tenant_slug  => $data->{__tenant_slug},
            name           => $name,
            email          => $email,
            username       => Registry::DAO::User->username_for_email( $db, $email, schema => $data->{__tenant_slug} ),
            invite_pending => 1,
        );

        # The form chooses what kind of account this is; without it every
        # account created here is a parent, because that is the column
        # default. The value is client-supplied and users.user_type is
        # CHECK-constrained, so anything outside the constraint is dropped
        # rather than handed to the database as an exception.
        #
        # Granting a role is not the same as choosing one. user-creation is
        # open to admin AND staff, so copying the requested type through
        # unchecked would let a staff member mint themselves an administrator
        # -- inert while nothing copied the field, a privilege escalation the
        # moment it did. Only an admin may create an admin; anyone else asking
        # for one is refused rather than quietly downgraded, because silently
        # handing back a lesser account than the one just requested is how an
        # operator ends up not knowing who can do what.
        if ( defined $data->{user_type}
            && any { $_ eq $data->{user_type} } qw(parent student staff admin) )
        {
            my $caller = $data->{user} // {};
            # The caller's role in this tenant, not their global user_type.
            my $caller_type = $caller->{role} // '';

            if ( $data->{user_type} eq 'admin' && $caller_type ne 'admin' ) {
                return {
                    next_step => $self->id,
                    errors    => ['Only an administrator can create an administrator account.'],
                    %typed,
                };
            }

            $user_data{user_type} = $data->{user_type};
        }

        my $user = Registry::DAO::User->create( $db, \%user_data );
        Registry::DAO::Tenant->admit_new_account( $db, $user, $data->{__tenant_slug} );
        $run->update_data( $db, { id => $user->id } );

        # Asked for on the review page. A send that fails leaves the account marked
        # as not invited, and the people page offers to send it again.
        if ( $form_data->{send_invitation} ) {
            my $slug   = $data->{__tenant_slug} // $db->query('SELECT current_schema()')->array->[0];
            my $tenant = Registry::DAO::Tenant->find( $db, { slug => $slug } );
            my $caller = ref $data->{user} eq 'HASH' ? $data->{user} : {};
            $tenant->invite_user( $db, $user, $caller->{name} || $caller->{username} || '' ) if $tenant;
        }

        return { user => $user->id };
    }
}

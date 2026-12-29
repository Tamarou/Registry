use 5.42.0;
# ABOUTME: Workflow step that attaches a contact person to the pending
# ABOUTME: location and commits it. Accepts an existing user or creates one inline.

use Object::Pad;

class Registry::DAO::WorkflowSteps::LocationContact :isa(Registry::DAO::WorkflowStep) {
use constant CONNECTOR => 'access';

use Registry::DAO::Location;
use Registry::DAO::User;

# The page makes "the location's details" a link to that step.
use constant NAME_TAKEN_SINCE => 'Another location now has this name, so nothing was saved. '
    . "Go back to the location's details and give this one another name.";

# The earlier step that can be answered again from here, until the location is saved.
method revises ($run) { return 'location-details' }

method process ($db, $form_data, $run = undef) {
    $run //= do { my $w = $self->workflow($db); $w->latest_run($db) };

    return { stay => 1 } unless exists $form_data->{contact_mode};

    my $pending = $run->data->{location_pending};
    return { errors => ['Missing location details; restart the workflow.'] }
        unless $pending && ref $pending eq 'HASH';

    # A new contact person is kept only if the location is saved.
    my $raw = $db isa Registry::DAO ? $db->db : $db;
    my $tx  = $raw->dbh->{AutoCommit} ? $raw->begin : undef;

    my ($contact_id, @errors);

    if (($form_data->{contact_mode} // '') eq 'existing') {
        my $id = $form_data->{contact_id} // '';
        my ($chosen) = grep { $_->{id} eq $id } $self->_candidates($db)->@*;
        push @errors, 'Choose the contact person from the list, or add a new one' unless $chosen;
        $contact_id = $chosen->{id} if $chosen;
    }
    elsif (($form_data->{contact_mode} // '') eq 'new') {
        my $name  = $form_data->{contact_name}  // '';
        my $email = trim( $form_data->{contact_email} // '' );
        push @errors, 'Contact name is required'  unless length $name;
        push @errors, 'Contact email is required' unless length $email;

        unless (@errors) {
            # Pre-check: if a user already has this email, point Victoria
            # at the existing-user picker instead of hitting the DB
            # unique-constraint error.
            if ( Registry::DAO::User->email_taken( $raw, $email ) ) {
                push @errors,
                  "A user with email $email already exists. "
                  . "Pick them from the existing-contact list instead.";
            }
            else {
                my $user = eval {
                    Registry::DAO::User->create($db, {
                        name      => $name,
                        username  => Registry::DAO::User->username_for_email( $db, $email ),
                        email     => $email,
                        user_type => 'staff',
                    });
                };
                if ( $user ) {
                    require Registry::DAO::Tenant;
                    Registry::DAO::Tenant->admit_new_account( $db, $user );
                }
                if (my $e = $@) {
                    my $msg = "$e";
                    if ($msg =~ /duplicate key|unique constraint|already exists/i) {
                        push @errors,
                          "A user with that email already exists. "
                          . "Pick them from the existing-contact list instead.";
                    }
                    else {
                        push @errors, "Failed to create contact user: $msg";
                    }
                }
                else {
                    $contact_id = $user->id;
                }
            }
        }
    }
    else {
        push @errors, 'Choose an existing contact or enter new-user details';
    }

    return { errors => \@errors } if @errors;

    my %data = %$pending;
    $data{contact_person_id} = $contact_id;

    my $editing_id = $run->data->{editing_location_id};
    my $existing;
    if ($editing_id) {
        $existing = Registry::DAO::Location->find($db, { id => $editing_id });
        return { errors => ['Location no longer exists'] } unless $existing;
    }

    # The name was free when the details were accepted, and may be taken since.
    Registry::DAO::Location->hold_names($db);
    return { errors => [NAME_TAKEN_SINCE] }
        if Registry::DAO::Location->name_taken( $db, $data{name}, $existing );
    $existing ? $existing->update($db, \%data) : Registry::DAO::Location->create($db, \%data);

    # Clear pending state on success.
    $run->update_data($db, {
        location_pending     => undef,
        editing_location_id  => undef,
    });
    $tx->commit if $tx;

    return { next_step => 'complete' };
}

# The staff and admins whom the form offers as contact person, and the only ones whom it takes. Who is one is asked as
# Registry::DAO::Tenant->role_in asks it: the role in this tenant counts, and user_type only for an account that is in
# this schema alone. An operator who acts for the tenant is not among its people, and is not offered.
method _candidates ($db) {
    my $raw = $db isa Registry::DAO ? $db->db : $db;
    return $raw->query(
        q{SELECT u.id, coalesce(nullif(up.name, ''), u.username) AS name, up.email
          FROM users u
          LEFT JOIN user_profiles up ON up.user_id = u.id
          LEFT JOIN registry.tenants t ON t.slug = current_schema()
          LEFT JOIN registry.tenant_users tu ON tu.tenant_id = t.id AND tu.user_id = u.id
          WHERE coalesce(tu.role, CASE WHEN NOT EXISTS (SELECT 1 FROM registry.users r WHERE r.id = u.id)
                                       THEN u.user_type END) IN ('admin', 'staff')
          ORDER BY 2, u.id}
    )->hashes->to_array;
}

method prepare_template_data ($db, $run, $params = {}) {
    my $pending    = $run->data->{location_pending} // {};
    my $candidates = $self->_candidates($db);

    # Whom the location that is being edited has now, who may be nobody, or somebody whom the form does not offer.
    my $editing_id = $run->data->{editing_location_id};
    my $location   = $editing_id && Registry::DAO::Location->find($db, { id => $editing_id });
    my $now_id     = $location && $location->contact_person_id;
    my $now        = $now_id && Registry::DAO::User->find($db, { id => $now_id });

    return {
        candidates    => $candidates,
        is_editing    => $location ? 1 : 0,
        contact_now   => $now && {
            id         => $now->id,
            name       => $now->name || $now->username,
            is_offered => ( grep { $_->{id} eq $now->id } @$candidates ) ? 1 : 0,
        },
        pending_name  => $pending->{name} // '',
    };
}

}

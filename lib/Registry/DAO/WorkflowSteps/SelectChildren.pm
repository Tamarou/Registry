use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::SelectChildren :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'people';
    use Carp qw( croak );
    use Mojo::JSON qw( decode_json encode_json );
    
    # Identity is resolved here, not in the template. The template used to call
    # list_children with the run's user_id itself and render whatever came back
    # -- name, age, grade, allergies, each beside a ready-made child_<id>
    # checkbox. Run data is client-shapable, so that made a template the widest
    # door onto other families' children, in the one layer with no way to refuse.
    method prepare_template_data ($db, $run, $params = {}) {
        my $data = $run->data || {};
        my $user_id = $data->{user_id};

        # list_children croaks on a non-scalar family id. Nothing should reach
        # it with one now that the controller strips bracketed server-owned
        # keys, so treat it as "no children to offer" rather than a 500 on a
        # page whose whole job is to list them.
        return { %$data, children => [] }
            unless defined $user_id && !ref $user_id;

        require Registry::DAO::Family;
        return {
            %$data,
            children => Registry::DAO::Family->list_children( $db, $user_id ),
        };
    }

    method process ($db, $form_data, $run = undef) {
        $run //= do { my $w = $self->workflow($db); $w->latest_run($db) };

        # Get user_id from run data (set by account-check step)
        my $user_id = $run->data->{user_id};
        unless ($user_id) {
            return {
                stay => 1,
                errors => ['User not logged in. Please go back to account setup.']
            };
        }
        
        my $action = $form_data->{action} || '';
        
        if ($action eq 'add_child') {
            # Add a new child to the family
            my $child_data = {
                child_name => $form_data->{new_child_name},
                birth_date => $form_data->{new_birth_date},
                grade => $form_data->{new_grade},
                medical_info => {
                    allergies => $form_data->{new_allergies} ? 
                        [ grep { length } map { trim($_) } split /,/, $form_data->{new_allergies} ] : [],
                    medications => $form_data->{new_medications} ? 
                        [ grep { length } map { trim($_) } split /,/, $form_data->{new_medications} ] : [],
                    notes => $form_data->{new_medical_notes} || '',
                },
                emergency_contact => {
                    name => $form_data->{new_emergency_name},
                    phone => $form_data->{new_emergency_phone},
                    relationship => $form_data->{new_emergency_relationship},
                },
            };
            
            # Validate child data
            my $errors = $self->_validate_child_data($child_data);
            if ($errors) {
                return {
                    stay => 1,
                    errors => $errors,
                };
            }
            
            # Add the child
            try {
                require Registry::DAO::Family;
                my $child = Registry::DAO::Family->add_child($db, $user_id, $child_data);

                # If HTMX request (header or body field), return just the new child row
                if ($form_data->{'HX-Request'}) {
                    return {
                        htmx_response => 1,
                        child => $child,
                    };
                }
            }
            catch ($e) {
                return {
                    stay => 1,
                    errors => ["Failed to add child: $e"]
                };
            }

            # Stay on page after adding child so the new child appears in the list.
            return { stay => 1 };
        }
        elsif ($action eq 'continue') {
            # Process selected children
            my @selected_child_ids;
            
            # Collect selected child IDs from checkboxes
            for my $key (keys %$form_data) {
                if ($key =~ /^child_(.+)$/ && $form_data->{$key}) {
                    push @selected_child_ids, $1;
                }
            }
            
            unless (@selected_child_ids) {
                return {
                    stay => 1,
                    errors => ['Please select at least one child to enroll']
                };
            }

            # Every id must belong to this family. The checkboxes were taken at
            # face value, so a cart naming another family's child enrolled that
            # child under the payer's parent_id: a seat consumed in the victim's
            # name, their child's name, birth date and grade copied into the
            # attacker's run data and rendered back on the payment page, and --
            # if that child already held a seat -- a fabricated cancelled row
            # with drop_reason 'duplicate_seat_refunded' written against them.
            #
            # Refused entire rather than filtered down to the owned subset: a
            # cart that silently drops half its contents still charges for what
            # is left, and hides that the attempt happened. Waitlist.pm:53
            # already refuses this shape on its own path.
            require Registry::DAO::Family;
            my %owned = map { $_->id => 1 }
              @{ Registry::DAO::Family->list_children( $db, $user_id ) };

            if ( grep { !$owned{$_} } @selected_child_ids ) {
                return {
                    stay   => 1,
                    errors => ['One or more selected children are not in your family.'],
                };
            }
            
            # Store selected children in run data
            $run->update_data($db, {
                selected_child_ids => \@selected_child_ids,
                enrollment_count => scalar(@selected_child_ids),
            });
            
            # Move to next step
            return { next_step => 'session-selection' };
        }
        else {
            # First visit or refresh - just display the page
            return { stay => 1 };
        }
    }
    
    method _validate_child_data ($child_data) {
        my @errors;
        
        push @errors, 'Child name is required' 
            unless $child_data->{child_name};
        push @errors, 'Birth date is required' 
            unless $child_data->{birth_date};
        push @errors, 'Emergency contact name is required' 
            unless $child_data->{emergency_contact}{name};
        push @errors, 'Emergency contact phone is required' 
            unless $child_data->{emergency_contact}{phone};
        
        # Validate birth date format
        if ($child_data->{birth_date} && 
            $child_data->{birth_date} !~ /^\d{4}-\d{2}-\d{2}$/) {
            push @errors, 'Birth date must be in YYYY-MM-DD format';
        }
        
        return @errors ? \@errors : undef;
    }
    
    method validate ($db, $form_data) {
        my $action = $form_data->{action} || '';
        
        if ($action eq 'add_child') {
            return $self->_validate_child_data({
                child_name => $form_data->{new_child_name},
                birth_date => $form_data->{new_birth_date},
                emergency_contact => {
                    name => $form_data->{new_emergency_name},
                    phone => $form_data->{new_emergency_phone},
                },
            });
        }
        elsif ($action eq 'continue') {
            # Check if at least one child is selected
            my $has_selection = 0;
            for my $key (keys %$form_data) {
                if ($key =~ /^child_.+$/ && $form_data->{$key}) {
                    $has_selection = 1;
                    last;
                }
            }
            
            unless ($has_selection) {
                return ['Please select at least one child to enroll'];
            }
        }
        
        return;
    }
}
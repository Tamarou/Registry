# ABOUTME: Test helper making a session, one finite resource whose days are its events, and offers selling it.
# ABOUTME: Makes the project, location and teacher it needs; tests override only what they are about.
use 5.42.0;
use warnings;

package Test::Registry::Sessions;

use Exporter 'import';
our @EXPORT_OK = qw( make_session session_offer cart_run add_cart_line cart_at_hold held_cart makeup_use makeup_occurrence book_child );

use Test::Registry::Fixtures;
use Test::Registry::Offers qw( offer_terms );
use Test::Registry::Helpers qw( as_platform_copy );
use Mojo::File;
use Registry::DAO::Workflow;
use Registry::DAO::Resource;
use Registry::DAO::Entitlement;
use Registry::DAO::Offer;
use Registry::Terms;

# Numbered from the process id: browser setup scripts call these helpers in a new
# process against one shared database, and unique names must not repeat across them.
my $made = $$ * 1000;

# make_session($db, %overrides): a session of three days from 2027-06-07,
# 09:00 for 420 minutes, twelve seats, no waitlist. time_zone names the zone
# of the location made for it (default America/New_York).
sub make_session ( $db, %o ) {
    my $n  = ++$made;
    my $tz = delete $o{time_zone} // 'America/New_York';
    $o{project_id} //= Test::Registry::Fixtures::create_project( $db,
        { name => "Session program $n", slug => "session-program-$n" } )->id;
    $o{location_id} //= Test::Registry::Fixtures::create_location( $db,
        { name => "Session room $n", slug => "session-room-$n", time_zone => $tz } )->id;
    $o{teacher_id} //= Test::Registry::Fixtures::create_user( $db, { username => "session-teacher-$n" } )->id;
    return Registry::DAO::Resource->create_session( $db, {
        name     => "Session $n",
        capacity => 12,
        waitlist => { kind => 'none' },
        days     => [qw( 2027-06-07 2027-06-08 2027-06-09 )],
        start    => '09:00',
        minutes  => 420,
        %o,
    } );
}

# session_offer($db, $session, %terms): a published version of a new offer
# selling $session, its terms offer_terms' overridden by %terms.
sub session_offer ( $db, $session, %terms ) {
    my $n = ++$made;
    return Registry::DAO::Offer->create( $db, { name => "Session offer $n" } )
        ->draft( $db, offer_terms( $session->id, %terms ) )->publish($db);
}

# makeup_use($db, %o): a make-up use policy whose credits buy a new class offer.
sub makeup_use ( $db, %o ) {
    my $n     = ++$made;
    my $class = Test::Registry::Fixtures::create_project( $db, { name => "Make-up class $n", slug => "makeup-class-$n" } );
    my $offer = Registry::DAO::Offer->create( $db, { name => "Make-up offer $n" } )
        ->draft( $db, offer_terms( undef, class_project_id => $class->id ) )->publish($db);
    return { kind => 'makeup', offer_id => $offer->offer_id, credit_days => 30, %o };
}

# makeup_occurrence($db, $use, $teacher_id): the resource of a new occurrence,
# tomorrow, of the class that make-up policy $use's credits buy.
sub makeup_occurrence ( $db, $use, $teacher_id ) {
    my $class = $db->select( 'offer_versions', 'class_project_id', { offer_id => $use->{offer_id} } )->hash->{class_project_id};
    my $event = $db->insert( 'events', {
        project_id => $class, teacher_id => $teacher_id, duration => 60, capacity => 4, status => 'published',
        location_id => Test::Registry::Fixtures::create_location( $db, { name => 'Make-up room ' . ++$made, slug => 'makeup-room-' . $made } )->id,
        time => \"now() + interval '1 day'",
    }, { returning => 'id' } )->hash->{id};
    return Registry::DAO::Resource->for_occurrence( $db, $event );
}

# book_child($db, $session, $version, $payer_id, $child_id): the entitlement
# of one child's place in $session, bought under offer version $version.
sub book_child ( $db, $session, $version, $payer_id, $child_id ) {
    return Registry::DAO::Entitlement->grant( $db, {
        holder_family_member_id => $child_id, payer_user_id => $payer_id,
        offer_version_id => $version->id, payment_plan_id => 'pay',
        starts_at => '2020-01-01T00:00:00Z', ends_at => ( $session->occurrence_window($db) )[1],
        resource_id => $session->id, units => 1,
    } );
}

# cart_run($dao, $payer_id, @child_ids): a session-checkout run whose signed-in
# payer is $payer_id with @child_ids chosen, and its cart step. Imports the
# workflow into $dao's schema.
sub cart_run ( $dao, $payer_id, @child_ids ) {
    my $db       = $dao->db;
    my $workflow = $dao->find( Workflow => { slug => 'session-checkout' } )
        // Registry::DAO::Workflow->from_yaml( $dao, Mojo::File->new('workflows/session-checkout.yml')->slurp );
    $workflow = as_platform_copy( $dao, $workflow );    # in a studio's schema it is registry's workflow, copied
    my $run      = $workflow->new_run($db);
    $run->update_data( $db, { user_id => $payer_id, selected_child_ids => \@child_ids } );
    return ( $run, $workflow->get_step( $db, { slug => 'cart' } ) );
}

# add_cart_line($db, $run, $step, %line): posts a line to the cart as its page
# does (family_member_id, resource_id, choice); returns the step's result.
sub add_cart_line ( $db, $run, $step, %line ) {
    return $run->process( $db, $step, { action => 'add_line', %line } );
}

# cart_at_hold($dao, $payer_id, @lines): a session-checkout run whose cart has
# @lines, each [ $child_id, $session_id, $version_id, $plan_id ], checked out
# with the /terms agreed, and its hold step. Dies if the cart refuses a line.
sub cart_at_hold ( $dao, $payer_id, @lines ) {
    my %children = map { $_->[0] => 1 } @lines;
    my ( $run, $cart ) = cart_run( $dao, $payer_id, sort keys %children );
    my $db = $dao->db;
    for my $line (@lines) {
        my ( $child, $session, $version, $plan ) = @$line;
        my $added = add_cart_line( $db, $run, $cart, family_member_id => $child, resource_id => $session,
            choice => "$version/$plan" );
        die "line refused: $added->{errors}[0]\n" if $added->{errors};
    }
    my $out = $run->process( $db, $cart, { action => 'checkout', agree_to_terms => 1,
        terms_version_shown => Registry::Terms::VERSION } );
    die "checkout refused: $out->{errors}[0]\n" if $out->{errors};
    return ( $run, $dao->find( Workflow => { slug => 'session-checkout' } )->get_step( $db, { slug => 'hold' } ) );
}

# held_cart($dao, $payer_id, @lines): a run as cart_at_hold makes it, sold by
# $dao's schema's tenant, with every line's seat held and the cart's charge
# owed, and its payment step. Dies if the hold refuses.
sub held_cart ( $dao, $payer_id, @lines ) {
    my ( $run, $hold ) = cart_at_hold( $dao, $payer_id, @lines );
    my $db = $dao->db;
    $run->update_data( $db, { __tenant_slug => $dao->schema } );
    my $out = $run->process( $db, $hold, {} );
    die "hold refused: $out->{errors}[0]\n" if $out->{errors};
    return ( $run, $dao->find( Workflow => { slug => 'session-checkout' } )->get_step( $db, { slug => 'payment' } ) );
}

1;

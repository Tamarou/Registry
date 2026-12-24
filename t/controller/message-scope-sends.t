#!/usr/bin/env perl
# ABOUTME: Sending a message from the admin dashboard or the compose page reaches only the scope chosen.
# ABOUTME: Posts each form as its page does; an unrecognised scope reaches nobody rather than everybody.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::Mojo;
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as join_tenant );
use Test::Registry::Sessions qw( make_session session_offer book_child );
use Registry::DAO::Family;
use Registry::DAO::Message;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;

my $t     = Test::Registry::Mojo->new('Registry');
my $admin = $dao->create( User => {
    username => 'send_admin', name => 'Send Admin', email => 'send_admin@test.local',
    user_type => 'admin',
} );
join_tenant( $dao, $admin );
authenticate_as( $t, $admin );

my $made = 0;
sub parent (%o) {
    $made++;
    return Test::Registry::Fixtures::create_user( $db, {
        username => "ss-$made", name => "Payer $made", user_type => 'parent', email => "ss$made\@test.com", %o } );
}

# A program (the project of a session) with one booked payer.
sub program_with_payer ($payer_id) {
    my $session = make_session($db);
    my $version = session_offer( $db, $session );
    my $child   = Registry::DAO::Family->add_child( $db, $payer_id, {
        child_name => 'Kid ' . ++$made, birth_date => '2018-01-01', grade => '3',
        medical_info => {}, emergency_contact => { name => 'Parent', phone => '555' },
    } );
    book_child( $db, $session, $version, $payer_id, $child->id );
    my $project = $db->select( 'events', 'project_id', { session_resource_id => $session->id } )->hash->{project_id};
    return ( $project, $session );
}

my ( $mine, $theirs ) = ( parent(), parent() );
my ( $project, $session ) = program_with_payer( $mine->id );
my ($other_project)       = program_with_payer( $theirs->id );

sub got ($message_id) {
    return [ sort map { $_->{recipient_id} } $db->select( 'message_recipients', 'recipient_id', { message_id => $message_id } )->hashes->each ];
}

my %json = ( Accept => 'application/json' );

subtest 'a program-scoped send from the dashboard reaches only that program\'s payers' => sub {
    $t->post_ok( '/admin/dashboard/send_bulk_message', \%json => form => {
        scope => "program_$project", subject => 'Hi', message => 'Program note', message_type => 'announcement' } )
      ->status_is(200)->json_is( '/recipients_count' => 1 );
    is_deeply got( $t->tx->res->json->{message_id} ), [ $mine->id ], 'only that program\'s payer was sent it';
};

subtest 'an unrecognised scope reaches nobody' => sub {
    my $before = $db->select( 'messages', 'count(*)' )->array->[0];
    for my $scope ( 'program_12', 'program_', 'bogus', "program_$project; DROP", 'everyone' ) {
        $t->post_ok( '/admin/dashboard/send_bulk_message', \%json => form => {
            scope => $scope, subject => 'Hi', message => 'Nope', message_type => 'announcement' } )
          ->status_is(400)->json_like( '/error' => qr/No recipients/, "$scope is refused" );
    }
    is $db->select( 'messages', 'count(*)' )->array->[0], $before, 'and no message was created';
};

subtest 'a program send from the compose page reaches that program\'s payers' => sub {
    $t->get_ok('/messages')->status_is(200);
    # Post every field the page has, in page order, as a browser does: each select at its first option,
    # then the user's choice in the program chooser.
    my %posted;
    for my $field ( $t->tx->res->dom->find('#compose-form [name]')->each ) {
        next if ( $field->attr('type') // '' ) eq 'checkbox';
        my $value = $field->tag eq 'select' ? ( $field->at('option[selected]') // $field->at('option') )->attr('value') // '' : $field->attr('value') // '';
        $value = $project if ( $field->attr('id') // '' ) eq 'program_id';
        push @{ $posted{ $field->attr('name') } }, $value;
    }
    ok exists $posted{program_id} || ( $posted{scope_id} && @{ $posted{scope_id} } > 1 ), 'the page has a chooser for each id' or diag explain \%posted;
    $posted{scope}        = ['program'];
    $posted{message_type} = ['announcement'];
    $posted{subject}      = ['Compose'];
    $posted{body}         = ['From the compose page'];
    $posted{send_now}     = [1];

    $t->post_ok( '/messages', \%json => form => \%posted )->status_is(200)->json_is( '/recipients_count' => 1 );
    is_deeply got( $t->tx->res->json->{message_id} ), [ $mine->id ], 'it reached that program\'s payer only';

    $t->get_ok( '/messages/preview_recipients?scope=program&scope_id=' . $other_project )->status_is(200)->json_is( '/count' => 1 );
};

# Posts the compose form with $scheduled_for, as the page does: its one button is named send_now.
sub schedule ($scheduled_for) {
    return $t->post_ok( '/messages', \%json => form => { scope => 'program', program_id => $project, subject => 'Later',
        body => 'Not yet', message_type => 'announcement', send_now => 1, scheduled_for => $scheduled_for } );
}

subtest 'a scheduled message waits for its time and then goes' => sub {
    schedule('2099-07-01T14:30:00.000Z')->status_is(200)->json_is( '/sent_now' => 0 );
    my $id  = $t->tx->res->json->{message_id};
    my $row = $db->query( q{SELECT sent_at, extract(epoch FROM scheduled_for)::bigint AS at FROM messages WHERE id = ?}, $id )->hash;
    is $row->{sent_at}, undef, 'not marked sent';
    is $row->{at}, 4086599400, 'due at the instant given';
    my $made = sub { $db->query( q{SELECT count(*) FROM notifications WHERE metadata->>'message_id' = ?}, $id )->array->[0] };
    is $made->(), 0, 'nobody is told yet';

    $db->update( 'messages', { scheduled_for => \"now() - interval '1 minute'" }, { id => $id } );
    is_deeply( Registry::DAO::Message->send_due_scheduled($db), { sent => 1, held => 0 }, 'it is sent when due' );
    ok $made->(), 'and the recipient is told';
};

subtest 'a time that is not one instant in the future is refused' => sub {
    my $before = $db->select( 'messages', 'count(*)' )->array->[0];
    for my $bad ( '2099-07-01T14:30', '2099-13-01T14:30:00Z', 'tomorrow', '2020-01-01T00:00:00Z' ) {
        schedule($bad)->status_is( 400, "$bad is refused" )->json_like( '/error' => qr/time/ );
    }
    is $db->select( 'messages', 'count(*)' )->array->[0], $before, 'and no message was created';
};

subtest 'the compose page shows recipient names as text' => sub {
    $t->get_ok('/messages')->status_is(200);
    unlike $t->tx->res->body, qr/innerHTML[^;]*\$\{r\.(?:name|email)\}/s, 'names are not put into innerHTML';
};

subtest 'a payer with no email is skipped by email, not an error' => sub {
    my $bare = $db->insert( 'users', { username => 'ss-bare', user_type => 'parent' }, { returning => 'id' } )->hash;
    my ($p) = program_with_payer( $bare->{id} );
    my @warned;
    local $SIG{__WARN__} = sub { push @warned, @_ };
    $t->post_ok( '/admin/dashboard/send_bulk_message', \%json => form => {
        scope => "program_$p", subject => 'Hi', message => 'No email here', message_type => 'announcement' } )
      ->status_is(200)->json_is( '/recipients_count' => 1 );
    is_deeply got( $t->tx->res->json->{message_id} ), [ $bare->{id} ], 'the payer is still a recipient';
    is scalar(@warned), 1, 'the only noise is the one skipped email';
    like $warned[0], qr/No email found for user \Q$bare->{id}\E/, 'which names the payer it could not email';
};

done_testing;

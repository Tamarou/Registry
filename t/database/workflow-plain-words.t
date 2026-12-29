#!/usr/bin/env perl
# ABOUTME: workflow-plain-words gives the stored copies of the shipped workflows the names and descriptions of their files.
# ABOUTME: Words that a tenant chose are kept and named, the verify fails on words of an earlier release, and revert brings those back.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;
use App::Sqitch;
use Mojo::File qw( path tempfile );
use Mojo::Pg;
use Test::Registry::Postgres;
use YAML::XS ();

my $CHANGE = 'workflow-plain-words';
my $sqitch = App::Sqitch->new();
my $pg     = test_postgresql() or die $Test::PostgreSQL::errstr;

# Runs a sqitch command with its output captured, as psql's notices are on stderr. Returns ( ok, output ).
sub sqitch_captured (@args) {
    my $file = tempfile;
    open my $out, '>&', \*STDOUT or die $!;
    open my $err, '>&', \*STDERR or die $!;
    open STDOUT, '>', "$file" or die $!;
    open STDERR, '>&', \*STDOUT or die $!;
    my $ok    = eval { $sqitch->run( 'sqitch', @args ); 1 };
    my $error = $@;
    open STDOUT, '>&', $out or die $!;
    open STDERR, '>&', $err or die $!;
    return ( $ok, $file->slurp . ( $ok ? '' : "$error" ) );
}

$sqitch->run( 'sqitch', 'deploy', '-t', $pg->uri, '--to', "$CHANGE^" );
my $db = Mojo::Pg->new( $pg->uri )->db;

# What the release before had, from the change itself: each workflow with its old words, those of the last release first.
my ($values) = path("sql/deploy/$CHANGE.sql")->slurp =~ /^INSERT INTO plain_words VALUES\n(.*?);$/ms;
my @words    = $db->query("SELECT * FROM (VALUES $values) AS w (slug, old_name, new_name, old_description, new_description)")->hashes->each;
my %shipped  = map { $_->{slug} => $_ } map { YAML::XS::Load( $_->slurp ) } path('workflows')->list_tree->grep(qr/\.ya?ml\z/)->each;

sub store ( $schema, $slug, $name, $description, $author = 'registry' ) {
    $db->query( qq{INSERT INTO "$schema".workflows (slug, name, description, roles, authored_by) VALUES (?, ?, ?, '{admin}', ?)}, $slug, $name, $description, $author );
}
sub words_of ( $schema, $slug ) { return $db->query( qq{SELECT name, description FROM "$schema".workflows WHERE slug = ?}, $slug )->array }

for my $slug (qw( wpw_copy wpw_own wpw_taken wpw_other_case )) {
    $db->query( 'INSERT INTO registry.tenants (name, slug) VALUES (?, ?)', $slug, $slug );
    $db->query( 'SELECT registry.clone_schema(?)', $slug );
}
$db->query(q{INSERT INTO registry.tenants (name, slug) VALUES ('Bare', 'wpw_bare')});    # it has no table of workflows
$db->query('CREATE SCHEMA wpw_bare');

my %seen;
for my $schema (qw( registry wpw_copy )) {
    store( $schema, @$_{qw( slug old_name old_description )} ) for grep { !$seen{$schema}{ $_->{slug} }++ } @words;
}

# As a file with "|" was stored, and the words of the release before that one.
my ( $last, $earlier ) = grep { $_->{slug} eq 'admin-dashboard' } @words;
$db->query( q{UPDATE registry.workflows SET description = ? WHERE slug = 'admin-dashboard'}, $last->{old_description} =~ s/, /,\n/gr . "\n" );
$db->query( q{UPDATE wpw_copy.workflows SET description = ? WHERE slug = 'admin-dashboard'}, $earlier->{old_description} );

# A tenant that chose a name, one that chose a description, and a workflow of its own with a slug that Registry has.
store( wpw_own => 'offer-publishing', 'Our prices', 'Name an offer for one of your resources, price it and publish it' );
store( wpw_own => 'user-creation', 'User Creation', 'Who works at the workshop' );
store( wpw_own => 'location-management', 'Location Management', 'Create or edit the locations where programs are held', 'wpw_own' );

# Two that built workflows with names that Registry's are given now. A name is taken only when it is the same in every letter.
sub store_old ( $schema, @slugs ) { store( $schema, @$_{qw( slug old_name old_description )} ) for map { my $slug = $_; grep { $_->{slug} eq $slug } @words } @slugs }
store( wpw_taken => 'our-payments', 'Payments', 'Ours', 'wpw_taken' );
store( wpw_taken => 'our-people', 'People', 'Ours', 'wpw_taken' );
store_old( wpw_taken => qw( offer-publishing user-creation location-management ) );
store( wpw_other_case => 'our-payments', 'payments', 'Ours', 'wpw_other_case' );
store_old( wpw_other_case => 'offer-publishing' );

my ( $deployed, $output ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );
sub verify () { return sqitch_captured( 'verify', '-t', $pg->uri, '--from', $CHANGE, '--to', $CHANGE ) }

subtest 'every copy has the words of its file' => sub {
    ok $deployed, 'it is deployed' or diag $output;
    is keys %{ $seen{registry} }, 19, 'nineteen workflows are described';
    for my $schema (qw( registry wpw_copy )) {
        is_deeply words_of( $schema, $_ ), [ @{ $shipped{$_} }{qw( name description )} ], "$schema: $_" for sort keys %{ $seen{registry} };
    }
};

subtest 'words that a tenant chose are kept' => sub {
    is_deeply words_of( wpw_own => 'offer-publishing' ), [ 'Our prices', $shipped{'offer-publishing'}{description} ], 'its name, beside the new description';
    is_deeply words_of( wpw_own => 'user-creation' ), [ 'People', 'Who works at the workshop' ], 'its description, beside the new name';
    is_deeply words_of( wpw_own => 'location-management' ), [ 'Location Management', 'Create or edit the locations where programs are held' ], 'and all of a workflow of its own';
    is_deeply [ $output =~ /kept the words of ([\w.-]+),/g ], [qw( wpw_own.offer-publishing wpw_own.user-creation )], 'the deploy names what it kept';
};

subtest 'a name that another workflow has is not taken from it' => sub {
    my ($payments) = grep { $_->{slug} eq 'offer-publishing' } @words;
    is_deeply words_of( wpw_taken => 'offer-publishing' ), [ $payments->@{qw( old_name new_description )} ], "Registry's keeps its old name, with the new description";
    is_deeply words_of( wpw_taken => 'user-creation' ), [ 'User Creation', $shipped{'user-creation'}{description} ], 'so does a second one';
    is_deeply words_of( wpw_taken => 'location-management' ), [ $shipped{'location-management'}->@{qw( name description )} ], 'and the others have both';
    is_deeply words_of( wpw_taken => 'our-payments' ), [ 'Payments', 'Ours' ], "the tenant's own is as it was";
    is_deeply { $output =~ /kept the name of (\S+), because another workflow there is called ([^\n]+)/g },
        { 'wpw_taken.offer-publishing' => 'Payments', 'wpw_taken.user-creation' => 'People' }, 'and the deploy names both';
    is words_of( wpw_other_case => 'offer-publishing' )->[0], 'Payments', 'a name in other letters is another name';

    # So no row of the migration waits for a name that another one gives up, whatever the order.
    my %new = map { $_->{new_name} => 1 } grep { $_->{new_name} ne $_->{old_name} } @words;
    is_deeply [ grep { $new{ $_->{old_name} } } @words ], [], 'no new name is the old name of another';
};

subtest 'the verify looks at the words' => sub {
    my ( $ok, $said ) = verify();
    ok $ok, 'it passes, also with words that were kept' or diag $said;
    for my $of ( [ name => 'Location Management' ], [ description => "Create or edit the locations\nwhere programs are held" ] ) {
        my ( $column, $old ) = @$of;
        my $new = $shipped{'location-management'}{$column};
        $db->query( qq{UPDATE wpw_copy.workflows SET $column = ? WHERE slug = 'location-management'}, $old );
        ( $ok, $said ) = verify();
        ok !$ok, "it fails on an old $column";
        like $said, qr/wpw_copy\.location-management has the words of an earlier release/, 'and says where';
        $db->query( qq{UPDATE wpw_copy.workflows SET $column = ? WHERE slug = 'location-management'}, $new );
    }
};

# Since the deploy a tenant has built one with an old name, which was free.
store( wpw_copy => 'our-places', 'Location Management', 'Ours', 'wpw_copy' );

subtest 'revert brings back the words of the release before' => sub {
    my ( $ok, $said ) = sqitch_captured( 'revert', '-y', '-t', $pg->uri, '--to', "$CHANGE^" );
    ok $ok, 'it is reverted' or diag $said;
    is_deeply words_of( wpw_copy => 'user-creation' ), [ 'User Creation', 'A workflow to create new users' ], 'a copy has them';
    is_deeply words_of( wpw_copy => 'admin-dashboard' ), [ @$last{qw( old_name old_description )} ], 'those of the last release';
    is_deeply words_of( wpw_own => 'offer-publishing' ), [ 'Our prices', 'Name an offer for one of your resources, price it and publish it' ], 'and a name that a tenant chose is still there';
    is_deeply words_of( wpw_copy => 'location-management' ), [ 'Locations', 'Create or edit the locations where programs are held' ], 'a name that is taken by now is not given back';
    is_deeply words_of( wpw_copy => 'our-places' ), [ 'Location Management', 'Ours' ], 'and stays with whoever has it';
    like $said, qr/kept the name of wpw_copy\.location-management, because another workflow there is called Location Management/, 'which the revert says';

    ( $ok, $said ) = sqitch_captured( 'deploy', '-t', $pg->uri, '--to', $CHANGE );
    ok $ok, 'and it can be deployed again' or diag $said;
    is words_of( wpw_copy => 'location-management' )->[1], $shipped{'location-management'}{description}, 'with the words of the files';
};

done_testing;

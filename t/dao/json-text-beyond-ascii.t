# ABOUTME: Text such as "café" or a curly quote in a JSON column can be read back by every way there is to read the row.
# ABOUTME: Covers program types, family members and projects; a storefront once died of one accent.
use 5.42.0;
use utf8;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Fixtures;

use Registry::DAO::Family;
use Registry::DAO::FamilyMember;
use Registry::DAO::ProgramType;
use Registry::DAO::Project;

my $TEXT = "The child\x{2019}s café day, 茶";

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

# The row as PostgreSQL gives it, with its JSON columns still text.
sub row_of ($object) {
    return $db->select( $object->table, '*', { id => $object->id } )->hash;
}

subtest 'a program type' => sub {
    my $type = Registry::DAO::ProgramType->create( $db, { name => 'Tea', slug => 'tea', config => { description => $TEXT } } );
    is $type->config->{description}, $TEXT, 'as created';
    is Registry::DAO::ProgramType->find_by_slug( $db, 'tea' )->config->{description}, $TEXT, 'by its slug';
    my ($listed) = grep { $_->slug eq 'tea' } Registry::DAO::ProgramType->list($db)->@*;
    is $listed->config->{description}, $TEXT, 'in the list';
};

subtest 'a child' => sub {
    my $parent = Test::Registry::Fixtures::create_user( $db, { username => 'tea_parent' } );
    my $child  = Registry::DAO::Family->add_child( $db, $parent->id, {
        child_name        => 'Zoë',
        birth_date        => '2018-03-01',
        medical_info      => { notes => $TEXT },
        emergency_contact => { name  => 'José' },
    } );
    my ($listed) = Registry::DAO::Family->list_children( $db, $parent->id )->@*;
    is $listed->medical_info->{notes},     $TEXT,  'medical notes in the list of children';
    is $listed->emergency_contact->{name}, 'José', 'the emergency contact too';
    is Registry::DAO::FamilyMember->new( row_of($child)->%* )->medical_info->{notes}, $TEXT, 'from the plain row';
};

subtest 'a program' => sub {
    my $program = Registry::DAO::Project->create( $db, { name => 'Tea time', metadata => { notes => $TEXT } } );
    is Registry::DAO::Project->new( row_of($program)->%* )->metadata->{notes}, $TEXT, 'from the plain row';
};

done_testing;

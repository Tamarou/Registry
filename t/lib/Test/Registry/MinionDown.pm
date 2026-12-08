# ABOUTME: Test helper making Minion refuse to enqueue, for real: a trigger on the jobs table rejects every insert.
# ABOUTME: The guard drops the trigger when it goes out of scope, so the refusal lasts only as long as the test holds it.
use 5.42.0;
use warnings;

package Test::Registry::MinionDown;

use Exporter 'import';
our @EXPORT_OK = qw( minion_down );

# minion_down($minion): a guard; while it lives, the minion's enqueue dies
# with "minion is down" from the database.
sub minion_down ($minion) {
    my $db = $minion->backend->pg->db;
    $db->query(q{CREATE OR REPLACE FUNCTION test_minion_down() RETURNS trigger LANGUAGE plpgsql
                 AS $$ BEGIN RAISE EXCEPTION 'minion is down'; END $$});
    $db->query(q{CREATE TRIGGER test_minion_down BEFORE INSERT ON minion_jobs
                 FOR EACH ROW EXECUTE FUNCTION test_minion_down()});
    return bless { minion => $minion }, __PACKAGE__ . '::Guard';
}

package Test::Registry::MinionDown::Guard;

sub DESTROY ($self) {
    local ( $@, $? );
    my $db = $self->{minion}->backend->pg->db;
    $db->query('DROP TRIGGER IF EXISTS test_minion_down ON minion_jobs');
    $db->query('DROP FUNCTION IF EXISTS test_minion_down()');
}

1;

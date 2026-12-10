# ABOUTME: Registry::DAO create and query do their work in void context, as in scalar and list.
# ABOUTME: A statement-position create must write its row; the guard that skipped it silently hid fixtures.
use 5.42.0;
use lib          qw(lib t/lib);
use experimental qw(defer);

use Test::More import => [qw(done_testing is ok)];

defer { done_testing };

use Registry::DAO;
use Test::Registry::DB;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;

$dao->create( Location => { time_zone => 'America/New_York', name => 'Void Place', slug => 'void-place' } );
ok $dao->find( Location => { slug => 'void-place' } ), 'a void-context create writes its row';

$dao->query( q{UPDATE locations SET name = ? WHERE slug = ?}, 'Renamed', 'void-place' );
is $dao->find( Location => { slug => 'void-place' } )->name, 'Renamed', 'a void-context query runs its statement';

# ABOUTME: Test helpers for the after-school and camp acceptance test: staff_in, a staff member of a tenant, set up as signup does.
# ABOUTME: Keeps the acceptance file free of raw SQL: the copy_user call a tenant's staff need lives here, not there.
use 5.42.0;
use warnings;

package Test::Registry::AfterSchool;

use Exporter 'import';
our @EXPORT_OK = qw( staff_in );

use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( join_tenant );

# staff_in($dao, $slug, %user): a staff member of tenant $slug, as signup makes its team: a user of the
# registry, copied into the tenant's schema (where session teachers are listed from), and a member of it.
sub staff_in ( $dao, $slug, %user ) {
    my $who = Test::Registry::Fixtures::create_user( $dao, { user_type => 'staff', %user } );
    $dao->db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', $slug, $who->id );
    join_tenant( $dao, $who, 'staff', $slug );
    return $who;
}

1;

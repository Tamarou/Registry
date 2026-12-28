# ABOUTME: Tenants that sign up at the same moment all get their tenant: one waits for the other.
# ABOUTME: Each once held the row it added to registry.tenants while building its schema, which wants the table: a deadlock.
use 5.42.0;
use lib qw(lib t/lib);

use Test::More;
use Test::Registry::DB;
use Test::Registry::Fork qw( forget_inherited_handles reap );
use Registry::DAO;
use Registry::DAO::Tenant;

my $SIGNUPS = 6;    # by each process, one straight after the other, so that some overlap
my @WHO     = qw( clay kiln glaze );

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

my %pid;
for my $who (@WHO) {
    my $pid = $pid{$who} = fork // die "fork: $!";
    next if $pid;

    forget_inherited_handles();
    my $failed = 0;
    my $mine   = Registry::DAO->new( url => $test_db->uri )->db;
    for my $n ( 1 .. $SIGNUPS ) {
        eval { Registry::DAO::Tenant->provision( $mine, { name => "$who $n", slug => "${who}_$n", users => [] } ); 1 } or $failed++;
    }
    require POSIX;
    POSIX::_exit($failed);
}
for my $who (@WHO) {
    reap( $pid{$who} );
    is $? >> 8, 0, "none of ${who}'s signups failed";
    is $? & 127, 0, 'and it ended by itself';
}

my @wanted = sort map { my $who = $_; map {"${who}_$_"} 1 .. $SIGNUPS } @WHO;
is_deeply [ sort $db->query(q{SELECT slug FROM registry.tenants WHERE slug ~ '^(clay|kiln|glaze)_'})->arrays->flatten->@* ], \@wanted, 'each has its tenant';
is_deeply [ sort $db->query(q{SELECT schemaname FROM pg_tables WHERE tablename = 'program_types' AND schemaname ~ '^(clay|kiln|glaze)_'})->arrays->flatten->@* ],
    \@wanted, 'and its schema';

done_testing;

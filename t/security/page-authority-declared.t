#!/usr/bin/env perl
# ABOUTME: Every template the page-authority code list names declares that guard first, in its file and in every stored row.
# ABOUTME: The check itself fails on a tenant row missing the declaration and on a list entry naming no template.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Mojo::File;
use Test::More;
use Test::Registry::DB;
use Test::Registry::PageAuthority qw( declaration_problems declared_guard );
use Registry::DAO::Tenant;
use Registry::DAO::Template;
use Registry::Guard;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;

# Registry's stored rows, as the boot import writes them, and a tenant schema with copies of them.
Registry::DAO::Template->import_from_file( $dao, $_ )
    for Mojo::File->new('templates')->list_tree->grep(qr/\.html\.ep\z/)->each;
my $tenant = Registry::DAO::Tenant->provision( $db, { name => 'Declared Tenant', slug => 'declaredtenant', users => [] } );
my %LIST = %Registry::Guard::PAGE_AUTHORITY;
for my $name ( sort keys %LIST ) {
    $db->query( 'INSERT INTO declaredtenant.templates (name, slug, content, metadata)
                 SELECT name, slug, content, metadata FROM registry.templates r WHERE r.name = ?
                    AND NOT EXISTS ( SELECT 1 FROM declaredtenant.templates t WHERE t.name = r.name )', $name );
}

subtest 'the code list is not empty and names known guards' => sub {
    ok exists $LIST{'tenant-signup/index'}, 'tenant-signup/index is listed';
    is $LIST{'tenant-signup/index'}, 'request_on_platform', '...under request_on_platform';
    ok exists $Registry::Guard::GUARD{$_}, "guard $_ exists" for sort { $a cmp $b } keys %{ { reverse %LIST } };
};

subtest 'every listed template declares its guard in its file and every stored row' => sub {
    my $rows = $db->query( 'SELECT count(*) FROM declaredtenant.templates WHERE name = ANY(?)', [ keys %LIST ] )->array->[0];
    is $rows, scalar keys %LIST, 'the tenant schema holds a copy of every listed template';
    is_deeply [ declaration_problems( $db, \%LIST ) ], [], 'no template lacks its declaration';
};

subtest 'declaration test catches missing rows and stale entries' => sub {
    my $name = 'tenant-signup/index';
    my ($content) = $db->query( 'SELECT content FROM declaredtenant.templates WHERE name = ?', $name )->array->@*;
    is declared_guard($content), 'request_on_platform', 'the copy declares its guard';
    ( my $bare = $content ) =~ s/^% page_requires.*\n//m;
    $db->query( 'UPDATE declaredtenant.templates SET content = ? WHERE name = ?', $bare, $name );
    my @problems = declaration_problems( $db, \%LIST );
    ok( ( grep { /\Q$name\E: the declaredtenant row declares nothing/ } @problems ), "a tenant row without the declaration is caught" )
        or diag explain \@problems;
    $db->query( 'UPDATE declaredtenant.templates SET content = ? WHERE name = ?', $content, $name );

    @problems = declaration_problems( $db, { %LIST, 'tenant-signup/no-such-page' => 'request_on_platform' } );
    ok( ( grep { m{tenant-signup/no-such-page: the list names a template that does not exist} } @problems ),
        'a list entry naming no template is caught' ) or diag explain \@problems;

    my %short = %LIST;
    delete $short{$name};
    @problems = declaration_problems( $db, \%short );
    ok( ( grep { /\Q$name\E: the file declares request_on_platform, which the list does not name/ } @problems ),
        'a declaring file the list leaves out is caught' ) or diag explain \@problems;

    @problems = declaration_problems( $db, { %LIST, $name => 'operator' } );
    ok( ( grep { /\Q$name\E: the file declares request_on_platform, not operator/ } @problems ),
        'a file declaring another guard is caught' ) or diag explain \@problems;

    is_deeply [ declaration_problems( $db, \%LIST ) ], [], 'restored, the list and every copy agree again';
};

done_testing;

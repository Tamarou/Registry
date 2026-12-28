#!/usr/bin/env perl
# ABOUTME: Every template the page-authority code list names declares that guard first in its file, and no other file declares one.
# ABOUTME: The check itself fails on a file missing the declaration and on a list entry naming no template.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Mojo::File qw( path tempdir );
use Test::More;
use Test::Registry::PageAuthority qw( declaration_problems declared_guard );
use Registry::Guard;

my %LIST = %Registry::Guard::PAGE_AUTHORITY;

subtest 'the code list is not empty and names known guards' => sub {
    ok exists $LIST{'tenant-signup/index'}, 'tenant-signup/index is listed';
    is $LIST{'tenant-signup/index'}, 'request_on_platform', '...under request_on_platform';
    ok exists $Registry::Guard::GUARD{$_}, "guard $_ exists" for sort { $a cmp $b } keys %{ { reverse %LIST } };
};

subtest 'every listed template declares its guard in its file' => sub {
    is_deeply [ declaration_problems( \%LIST ) ], [], 'no template lacks its declaration';
};

subtest 'declaration test catches missing declarations and stale entries' => sub {
    my $name = 'tenant-signup/index';

    # The shipped templates, less that one's declaration.
    my $root = tempdir;
    for my $file ( path('templates')->list_tree->grep(qr/\.html\.ep\z/)->each ) {
        $file->copy_to( $root->child( $file->to_rel('templates') )->tap( sub { $_->dirname->make_path } ) );
    }
    is_deeply [ declaration_problems( \%LIST, root => $root ) ], [], 'a copy of the files agrees with the list';
    my $page = $root->child("$name.html.ep");
    my $text = $page->slurp('UTF-8');
    is declared_guard($text), 'request_on_platform', 'the file declares its guard';
    $page->spew( $text =~ s/^% page_requires.*\n//mr, 'UTF-8' );
    is_deeply [ declaration_problems( \%LIST, root => $root ) ], ["$name: the file declares nothing, not request_on_platform"],
        'a file without the declaration is caught';

    is_deeply [ declaration_problems( { %LIST, 'tenant-signup/no-such-page' => 'request_on_platform' } ) ],
        ['tenant-signup/no-such-page: the list names a template that does not exist'], 'a list entry naming no template is caught';

    my %short = %LIST;
    delete $short{$name};
    is_deeply [ declaration_problems( \%short ) ], ["$name: the file declares request_on_platform, which the list does not name for it"],
        'a declaring file the list leaves out is caught';

    is_deeply [ declaration_problems( { %LIST, $name => 'no_such_guard' } ) ],
        [ "$name: the list names no guard 'no_such_guard'", "$name: the file declares request_on_platform, not no_such_guard",
          "$name: the file declares request_on_platform, which the list does not name for it" ], 'a guard that does not exist is caught';

    ok( ( grep { $_ eq "$name: the file declares request_on_platform, not operator" } declaration_problems( { %LIST, $name => 'operator' } ) ),
        'a file declaring another guard is caught' );
};

done_testing;

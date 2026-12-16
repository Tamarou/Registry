# ABOUTME: Checks the page-authority code list against the shipped templates and every stored copy of them.
# ABOUTME: declaration_problems names each template that lacks its guard's declaration, in a file or a schema's row.
use 5.42.0;

package Test::Registry::PageAuthority;

use Exporter 'import';
use Mojo::File;
use Registry::DAO::Tenant;

our @EXPORT_OK = qw( declaration_problems declared_guard );

# The guard a template's text declares: its first line that is not a `%#` comment, when that is a
# page_requires call. undef otherwise.
sub declared_guard ($text) {
    my ($first) = grep { !/\A%#/ } split /\n/, $text // '';
    return undef unless defined $first;
    return $first =~ /\A%\s*page_requires\(\s*'(\w+)'\s*\)/ ? $1 : undef;
}

# Every problem with the code list $list (template name => guard name), read against the files under
# $root and the `templates` rows of registry and every tenant schema in $db:
#   - a listed name with no file (a stale entry), or a guard with no predicate;
#   - a file, or any stored row of that name, whose declaration is missing or names another guard;
#   - a file that declares a guard the list does not name it under.
# Returns a list of strings; empty when the list and every copy agree.
sub declaration_problems ( $db, $list, %opt ) {
    my $root  = Mojo::File->new( $opt{root} // 'templates' );
    my $guard = $opt{guards} // \%Registry::Guard::GUARD;
    my @problems;

    my @schemas = ( 'registry', map { $_->{slug} } grep { $_->{present} }
        Registry::DAO::Tenant->slugs_with_schema_presence($db) );

    for my $name ( sort keys %$list ) {
        my $want = $list->{$name};
        push @problems, "$name: the list names no guard '$want'" unless exists $guard->{$want};
        my $file = $root->child("$name.html.ep");
        if ( !-f $file ) {
            push @problems, "$name: the list names a template that does not exist";
            next;
        }
        my $got = declared_guard( $file->slurp('UTF-8') );
        push @problems, "$name: the file declares @{[ $got // 'nothing' ]}, not $want"
            unless ( $got // '' ) eq $want;

        for my $schema (@schemas) {
            my $q = $db->dbh->quote_identifier($schema);
            next unless $db->query( 'SELECT to_regclass(?)', "$q.templates" )->array->[0];
            for my $row ( $db->query( "SELECT content FROM $q.templates WHERE name = ?", $name )->hashes->each ) {
                my $stored = declared_guard( $row->{content} );
                push @problems, "$name: the $schema row declares @{[ $stored // 'nothing' ]}, not $want"
                    unless ( $stored // '' ) eq $want;
            }
        }
    }

    for my $file ( $root->list_tree->grep(qr/\.html\.ep\z/)->each ) {
        my $name     = $file->to_rel($root) =~ s/\.html\.ep\z//r;
        my $declared = declared_guard( $file->slurp('UTF-8') ) // next;
        push @problems, "$name: the file declares $declared, which the list does not name for it"
            unless ( $list->{$name} // '' ) eq $declared;
    }

    return @problems;
}

1;

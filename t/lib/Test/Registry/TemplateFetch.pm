package Test::Registry::TemplateFetch;
# ABOUTME: Finds templates that fetch data themselves (the dao helper, a database handle, a DAO class)
# ABOUTME: among landing, step, layout and partial templates, reading only their Perl, never their HTML.
use 5.42.0;
use warnings;
use experimental qw(signatures);

use Exporter 'import';
use Mojo::File qw( path );

our @EXPORT_OK = qw( fetch_lines scanned_templates fetch_problems workflow_slugs );

# A fetch in template Perl: the dao helper however it is reached (dao->,
# dao('x'), $c->dao, app->dao), a handle off an object (->db, $self->app->db),
# a handle in a variable ($db->, $dao->, $tenant_db->), or a DAO class method
# (Registry::DAO::Foo->find).
my $FETCH = qr{
      (?<![\w\$])dao\b
    | ->\s*(?:db|dao)\b
    | \$\w*(?:db|dao)\b\s*->
    | \bRegistry::DAO\b(?:::\w+)*\s*->
}x;

# The Perl of a Mojo::Template: each `%` line (not `%#`, not an escaped `%%`)
# and each `<% %>`, `<%= %>` or `<%== %>` tag outside those lines (not `<%#`).
# Returns [line number, code] pairs.
sub _code ($text) {
    my @code;
    my @lines = split /\n/, $text, -1;
    my $html  = '';
    my @start;    # line number of each character run of $html, by offset
    for my $i ( 0 .. $#lines ) {
        my $line = $lines[$i];
        if ( $line =~ /\A\s*%(?![%#])(.*)\z/ ) {
            push @code, [ $i + 1, $1 ];
            $html .= "\n";
        }
        else {
            $html .= "$line\n";
        }
        push @start, length $html;
    }
    while ( $html =~ /<%(?!#)(?:==?)?(.*?)%>/gs ) {
        my $body   = $1;
        my $offset = $-[0];
        my $n      = 1;
        $n++ while $n <= @start && $start[ $n - 1 ] <= $offset;
        push @code, [ $n, $body ];
    }
    return @code;
}

# The template's lines that fetch, as "line N: code".
sub fetch_lines ($text) {
    return map { "line $_->[0]: " . ( $_->[1] =~ s/\A\s+|\s+\z//gr ) }
        sort { $a->[0] <=> $b->[0] }
        grep { $_->[1] =~ $FETCH } _code($text);
}

# The slug of each shipped workflow: a template in its directory is one a step renders.
sub workflow_slugs ( $dir = 'workflows' ) {
    return sort map { $_->slurp =~ /^slug:\s*['"]?([\w-]+)/m ? $1 : () }
        path($dir)->list->grep(qr/\.ya?ml\z/)->each;
}

# Every landing (`index`) template, every template under a workflow's
# directory, every layout, and every partial (`_*`), at any depth. Globbed, so
# a new file is scanned without editing a list.
sub scanned_templates ( $root, @workflow_slugs ) {
    my %step_dir = map { $_ => 1 } @workflow_slugs;
    $root = path($root);
    return sort grep {
        my $rel   = path($_)->to_rel($root);
        my @parts = @{ $rel->to_array };
        my $name  = $parts[-1];
        $name eq 'index.html.ep'
            || $name =~ /\A_/
            || $parts[0] eq 'layouts'
            || ( @parts > 1 && $step_dir{ $parts[0] } )
    } map { "$_" } $root->list_tree->grep(qr/\.html\.ep\z/)->each;
}

# "file: line N: code" for each fetch in the given files. An empty list is
# itself a problem, so a scan that found nothing to read cannot pass.
sub fetch_problems (@files) {
    return 'no templates to scan' unless @files;
    return map {
        my $file = $_;
        map {"$file: $_"} fetch_lines( path($file)->slurp('UTF-8') );
    } @files;
}

1;

# ABOUTME: Test helper: the app's route table as leaf routes a browser can GET, in dispatch order, with full paths.
# ABOUTME: Shared by the reach and coverage tests and by the Playwright fixture's route patterns.
use 5.42.0;
use experimental qw(signatures);

package Test::Registry::RouteTable;

use Exporter 'import';
our @EXPORT_OK = qw( get_routes );

# Every leaf route that answers GET (a GET route, or one taking any method), depth first, which is
# the order the router tries them: [ { name, path } ]. A path keeps its placeholders (/messages/:id);
# the root is '/', and no other path ends in a slash.
sub get_routes ($app) {
    my @routes;
    my $walk;
    $walk = sub ( $route, $prefix ) {
        my $path = $prefix . ( $route->pattern->unparsed // '' );
        my @kids = @{ $route->children };
        if (@kids) { $walk->( $_, $path ) for @kids; return }
        my $via = $route->methods;
        return if $via && !grep { $_ eq 'GET' } @$via;
        $path = '/' unless length $path;
        $path =~ s{(?<=.)/\z}{};
        push @routes, { name => $route->name, path => $path };
    };
    $walk->( $_, '' ) for @{ $app->routes->children };
    return @routes;
}

1;

# ABOUTME: Validates the path a person returns to after signing in, so the
# ABOUTME: stored value can never become an open redirect: same-host paths only.
use 5.42.0;
use utf8;

package Registry::Utility::ReturnTo;

use Mojo::URL;
use Mojo::Util qw(url_unescape);

# Returns the value when it is a path on this host, undef otherwise. Checked
# raw and decoded, because the router and a browser act on the decoded path.
sub safe ($value) {
    return undef unless defined $value && length($value) <= 2048;
    return undef if $value =~ m{\A(?!/)} || $value =~ m{\A/[/\\]} || $value =~ m{[\\[:cntrl:]]} || $value =~ m{://};

    my $url = Mojo::URL->new($value);
    return undef if defined $url->scheme || defined $url->host;

    # The path decoded once, as Mojolicious routes it; the query is data.
    my ($path) = split /[?#]/, $value, 2;
    my $decoded = url_unescape($path);
    return undef if $decoded =~ m{\A/[/\\]} || $decoded =~ m{[\\[:cntrl:]]};
    return undef if url_unescape($value) =~ m{[[:cntrl:]]};

    return $value;
}

1;

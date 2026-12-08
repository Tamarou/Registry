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

    # Printable ASCII only, so the cookie stays small and no lookalike or control
    # character gets through; the raw \A/[/\\] and Mojo::URL scheme/host checks
    # below overlap on purpose, as defence in depth.
    return undef if $value =~ m{[^\x21-\x7e]} || $value =~ m{\A(?!/)} || $value =~ m{\A/[/\\]} || $value =~ m{\\} || $value =~ m{://};

    my $url = Mojo::URL->new($value);
    return undef if defined $url->scheme || defined $url->host;

    # The decoded forms, as Mojolicious routes the path and a browser reads it.
    # The query is data, so a space (%20) is fine there but nothing else non-printable.
    my ( $path, $query ) = split /[?#]/, $value, 2;
    return undef if url_unescape($path) =~ m{[^\x21-\x7e]|\A/[/\\]|\\};
    return undef if defined $query && url_unescape($query) =~ m{[^\x20-\x7e]};

    return $value;
}

1;

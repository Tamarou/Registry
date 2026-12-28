# ABOUTME: The one definition of what counts as inline script in a template's text: what the browser policy stops or a page may not hold.
# ABOUTME: Matches the whole text, ignoring case, so a tag or attribute split over lines is found, at the line where it starts.
package Test::Registry::InlineScript;
use 5.42.0;

use Mojo::DOM;

# A template tag may hold quotes and > of its own, so it is passed over whole.
my $EP = qr/<%.*?%>/s;

# The rest of a <script tag, up to the > that ends it: one in a quoted value does not.
my $TAG_REST = qr/(?=[\s\/>])(?:$EP|=\s*"(?:$EP|[^"])*+"|=\s*'(?:$EP|[^'])*+'|[^>])*+>/s;

# An attribute's name and value may also be a tag helper's: 'hx-vals' => '...'.
my $IS = qr/["']?\s*=>?\s*/;

# In hx-trigger a [ opens a filter, except in the CSS selector of from:, target: or root:.
my $SELECTOR = qr/\b(?:from|target|root):(?:(?:closest|find|next|previous)\s+)?[^\s,"']*+/;

# An event attribute may follow a space, a slash or the quote that ends the one before it, or be a helper's
# quoted key. HTMX runs hx-vars whatever it holds. Each capture's name is a key of %WHAT.
my $PATTERN = qr{
      (?<script>  <script (?=(?<rest>$TAG_REST)) )
    | (?<event>   (?<=[\s"'/]) on[a-z]+ ["']? \s* = )
    | (?<hx_on>   \b hx-on (?![a-z]) )
    | (?<hx_js>   \b hx-(?: vars $IS | (?:vals|headers|request) $IS ["']? \s* (?:js|javascript): ) )
    | (?<filter>  \b hx-trigger $IS (?: "(?:$SELECTOR|[^"\[])*+ | '(?:$SELECTOR|[^'\[])*+ | [^\s>"'\[]*+ ) \[ )
    | (?<address> javascript: )
}xi;

my %WHAT = (
    script  => 'inline script',
    event   => 'event attribute',
    hx_on   => 'hx-on',
    hx_js   => 'script in an HTMX attribute',
    filter  => 'hx-trigger filter',
    address => 'javascript: address',
);

# Whether the browser would run what stands between this <script> tag and its
# end: not when the tag names a file, nor when it holds linked data. A tag that
# cannot be read is taken as one that runs.
my sub _runs ($tag) {
    my $script = Mojo::DOM->new( $tag =~ s/$EP/x/gr )->at('script') // return 1;
    return !exists $script->attr->{src} && lc( $script->attr->{type} // '' ) ne 'application/ld+json';
}

# find($text) -> a list of { line => $n, what => $name }, in the order they stand.
sub find ($text) {
    $text //= '';
    my @found;
    while ( $text =~ /$PATTERN/g ) {
        my $start = $-[0];
        my ($kind) = grep { defined $+{$_} } keys %WHAT;
        next if $kind eq 'script' && !_runs("<script$+{rest}");
        push @found, { line => 1 + substr( $text, 0, $start ) =~ tr/\n//, what => $WHAT{$kind} };
    }
    return @found;
}

1;

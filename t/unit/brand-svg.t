# ABOUTME: Tests that uploaded SVG logos pass an element and attribute allowlist or are refused.
# ABOUTME: Covers scripts, styles, event handlers, external references, entity attacks and evasions.
use 5.42.0;
use Test::More;
use Time::HiRes qw(time);

use Registry::Brand::Svg qw(clean);

my $NS = 'xmlns="http://www.w3.org/2000/svg"';

sub svg ($body, $attrs = '') { qq{<svg $NS viewBox="0 0 10 10"$attrs>$body</svg>} }

sub refused ($input, $named, $name) {
    my $out = eval { clean($input) };
    ok !defined $out, "$name: nothing returned";
    like $@, $named, "$name: refused naming the construct";
    return $@;
}

subtest 'a plain logo passes unchanged' => sub {
    my $logo = qq{<svg $NS xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 100 40" width="100" height="40">}
        . qq{<title>Audit Arts</title>}
        . qq{<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="0">}
        . qq{<stop offset="0" stop-color="#bf349a"/><stop offset="1" stop-color="#4c3fb8"/>}
        . qq{</linearGradient><symbol id="dot"><circle cx="5" cy="5" r="4"/></symbol></defs>}
        . qq{<g transform="translate(2 2)" fill="url(#g)">}
        . qq{<path d="M0 0L10 0L10 10Z" fill-rule="evenodd"/><rect x="12" y="0" width="8" height="8" rx="2"/>}
        . qq{<use href="#dot" x="30"/><use xlink:href="#dot" x="40"/>}
        . qq{<text x="50" y="20" font-family="sans-serif" font-size="12">A<tspan dx="1">A</tspan></text>}
        . qq{</g></svg>};
    is clean($logo), $logo, 'the cleaned logo is the logo';
    is clean(qq{<?xml version="1.0" encoding="UTF-8"?>\n$logo\n}), $logo,
        'an XML declaration and trailing whitespace are dropped';
    my $accented = svg("<title>Caf\xc3\xa9 Arts</title>");
    is clean($accented), $accented, 'non-ASCII text comes back as the same UTF-8 bytes';
};

subtest 'refuses the listed constructs' => sub {
    refused svg('<script>alert(1)</script>'), qr/element <script>/, '<script>';
    refused svg('<foreignObject><p>hi</p></foreignObject>'), qr/element <foreignObject>/, '<foreignObject>';
    refused svg('<style>rect { fill: red }</style>'), qr/element <style>/, '<style>';
    refused svg('<rect style="fill: red"/>'), qr/attribute style= on <rect>/, 'style=';
    refused svg('<rect onclick="alert(1)"/>'), qr/attribute onclick= on <rect>/, 'onclick=';
    refused svg('', ' onload="alert(1)"'), qr/attribute onload= on <svg>/, 'onload= on the root';
    refused svg('<use href="other.svg#a"/>'), qr/href "other\.svg#a" on <use>/, 'an external href';
    refused svg('<a href="https://example.com/"><rect/></a>'), qr/element <a>/, 'a link';
    refused qq{<!DOCTYPE svg>} . svg(''), qr/<!DOCTYPE/, '<!DOCTYPE';
    refused qq{<!ENTITY x "y">} . svg(''), qr/<!ENTITY/, '<!ENTITY outside a DOCTYPE';
    refused svg('<rect fill="url(https://example.com/x.svg#g)"/>'), qr/url\(\) .* on <rect>/,
        'a url() that leaves the document';
};

subtest 'refuses XXE, external DTD and entity bombs' => sub {
    my %attack = (
        'external entity' => qq{<?xml version="1.0"?>\n<!DOCTYPE svg [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>\n}
            . svg('<text>&xxe;</text>'),
        'external DTD' => qq{<!DOCTYPE svg SYSTEM "http://127.0.0.1:9/evil.dtd">} . svg(''),
        'billion laughs' => qq{<!DOCTYPE svg [<!ENTITY a "aaaaaaaaaa">}
            . join('', map { my $p = chr(ord('a') + $_ - 1); qq{<!ENTITY } . chr(ord('a') + $_)
                . qq{ "} . "&$p;" x 10 . qq{">} } 1 .. 9)
            . qq{]>} . svg('<text>&j;</text>'),
        'doctype in lower case' => qq{<!doctype svg [<!entity x SYSTEM "file:///etc/passwd">]>} . svg('<text>&x;</text>'),
    );
    for my $name (sort keys %attack) {
        my $start = time;
        my $err = refused $attack{$name}, qr/<!DOCTYPE/i, $name;
        ok time - $start < 1, "$name: refused promptly";
        unlike $err, qr/root:|aaaaaaaaaaaaaaaaaaaa/, "$name: no expanded text in the error";
    }
};

subtest 'refuses allowlist evasions' => sub {
    refused svg('<SCRIPT>alert(1)</SCRIPT>'), qr/element <SCRIPT>/, 'upper-case <SCRIPT>';
    refused svg('<svg:script xmlns:svg="http://www.w3.org/2000/svg">alert(1)</svg:script>'),
        qr/element <svg:script>/, 'a namespace-prefixed <svg:script>';
    refused svg('<rect onLoad="alert(1)"/>'), qr/attribute onLoad= on <rect>/, 'mixed-case onLoad';
    refused svg('<use xmlns:xlink="http://www.w3.org/1999/xlink" xlink:href="javascript:alert(1)"/>'),
        qr/href "javascript:alert\(1\)" on <use>/, 'xlink:href to javascript:';
    refused svg('<use href=" javascript:alert(1)"/>'), qr/href " javascript:alert\(1\)" on <use>/,
        'an href with leading whitespace';
    refused svg('<use href="data:image/svg+xml;base64,PHN2Zy8+"/>'), qr/href "data:/, '<use href="data:...">';
    refused svg('<animate attributeName="href" to="javascript:alert(1)"/>'), qr/element <animate>/,
        '<animate> targeting href';
    refused svg('<set attributeName="href" to="javascript:alert(1)"/>'), qr/element <set>/, '<set> targeting href';
    refused qq{<?xml-stylesheet href="evil.css"?>} . svg(''), qr/processing instruction <\?xml-stylesheet\?>/,
        '<?xml-stylesheet?>';
    refused svg('<xi:include xmlns:xi="http://www.w3.org/2001/XInclude" href="file:///etc/passwd"/>'),
        qr/element <xi:include>/, '<xi:include>';
    refused svg('<text><![CDATA[<script>alert(1)</script>]]></text>'), qr/CDATA section/, 'script in CDATA';
    refused svg('<rect xmlns:x="urn:x" x:onclick="alert(1)"/>'), qr/attribute x:onclick= on <rect>/,
        'an attribute in a foreign namespace';
    refused qq{<svg viewBox="0 0 10 10"><rect/></svg>}, qr/root .*SVG namespace/, 'an svg root with no namespace';
};

subtest 'refuses CSS-escaped url()' => sub {
    # Presentation attributes are parsed as CSS, where a backslash escape can spell url(.
    refused svg('<rect fill="\75rl(https://example.com/x.svg#g)"/>'), qr/backslash in fill=.* on <rect>/,
        'a hex-escaped u';
    refused svg('<rect fill="\000075rl(https://example.com/x.svg#g)"/>'), qr/backslash in fill=.* on <rect>/,
        'a six-digit hex-escaped u';
    refused svg('<rect fill="u\rl(https://example.com/x.svg#g)"/>'), qr/backslash in fill=.* on <rect>/,
        'an escaped literal r';
    refused svg('<rect stroke="\55 RL(https://example.com/x.svg#g)"/>'), qr/backslash in stroke=.* on <rect>/,
        'an upper-case escape with its terminating space';
    refused svg('<g clip-path="\75rl(https://example.com/x.svg#c)"/>'), qr/backslash in clip-path=.* on <g>/,
        'an escape in clip-path';
    refused svg('<text font-family="a\,b">A</text>'), qr/backslash in font-family=.* on <text>/,
        'a backslash in font-family';
    refused svg('<rect fill="&#92;75rl(https://example.com/x.svg#g)"/>'), qr/backslash in fill=.* on <rect>/,
        'a backslash written as a character reference';
    my $fragment = svg('<defs><linearGradient id="grad"/></defs><rect fill="url(#grad)"/>');
    is clean($fragment), $fragment, 'a fragment url(#grad) still passes';
};

subtest 'refuses malformed and non-svg input' => sub {
    refused substr(svg('<rect/>'), 0, -4), qr/not well-formed/, 'truncated XML';
    refused qq{<html xmlns="http://www.w3.org/1999/xhtml"><body/></html>}, qr/root element <html>/, 'an <html> root';
    refused '', qr/empty/, 'the empty string';
    refused undef, qr/empty/, 'undef';
    refused svg("<text>\xff\xfe</text>"), qr/not UTF-8/, 'invalid UTF-8 bytes';
    refused qq{<?xml version="1.0" encoding="ISO-8859-1"?>} . svg(''), qr/encoding/, 'a non-UTF-8 encoding';
    refused svg("<text>a\x00b</text>"), qr/NUL/, 'a NUL byte';
};

done_testing;

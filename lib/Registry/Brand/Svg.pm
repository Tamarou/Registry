# ABOUTME: Accepts an uploaded SVG logo only if every element and attribute is on an allowlist.
# ABOUTME: Parses with network, entity expansion and external DTDs off; refuses rather than strips.
use 5.42.0;

package Registry::Brand::Svg;

use Carp qw(croak);
use Encode qw(decode FB_CROAK LEAVE_SRC);
use Exporter qw(import);
use XML::LibXML;

our @EXPORT_OK = qw(clean);

my $SVG_NS   = 'http://www.w3.org/2000/svg';
my $XLINK_NS = 'http://www.w3.org/1999/xlink';
my $XML_NS   = 'http://www.w3.org/XML/1998/namespace';

# Shapes, text, gradients, clipping and reuse: what a logo needs, and nothing that scripts,
# styles, animates, embeds other markup or links out.
my %ELEMENTS = map { $_ => 1 } qw(
    svg g defs title desc symbol use
    path rect circle ellipse line polyline polygon
    text tspan
    linearGradient radialGradient stop
    clipPath mask
);

my %ATTRIBUTES = map { $_ => 1 } qw(
    id class version baseProfile viewBox preserveAspectRatio width height
    x y x1 y1 x2 y2 cx cy r rx ry fx fy dx dy d points pathLength transform
    fill fill-opacity fill-rule stroke stroke-width stroke-linecap stroke-linejoin
    stroke-miterlimit stroke-dasharray stroke-dashoffset stroke-opacity opacity
    color display visibility overflow vector-effect shape-rendering paint-order
    offset stop-color stop-opacity gradientUnits gradientTransform spreadMethod
    clip-path clip-rule clipPathUnits mask maskUnits maskContentUnits
    font-family font-size font-weight font-style text-anchor dominant-baseline letter-spacing
    role aria-label aria-hidden focusable
    href xlink:href xml:space xml:lang
);

sub _refuse ($what) { croak "SVG logo refused: $what" }

# Returns the logo, re-serialised from the checked tree, as UTF-8 bytes; dies naming the
# first construct outside the allowlist.
sub clean ($svg) {
    croak 'SVG logo is empty' unless defined $svg && length $svg;
    eval { decode('UTF-8', $svg, FB_CROAK | LEAVE_SRC); 1 } or croak 'SVG logo is not UTF-8';
    _refuse('a NUL byte') if $svg =~ /\0/;
    if ($svg =~ /\A<\?xml\b[^?]*?\bencoding\s*=\s*(["'])(.*?)\1/) {
        _refuse(qq{encoding "$2"; it must be UTF-8}) unless lc $2 eq 'utf-8';
    }
    # Refused before parsing, so no entity is ever declared, let alone expanded.
    _refuse('<!DOCTYPE') if $svg =~ /<!DOCTYPE/i;
    _refuse('<!ENTITY')  if $svg =~ /<!ENTITY/i;

    my $parser = XML::LibXML->new(
        no_network      => 1,
        expand_entities => 0,
        load_ext_dtd    => 0,
        expand_xinclude => 0,
        huge            => 0,
    );
    my $doc = eval { $parser->parse_string($svg) };
    unless ($doc) {
        my $err = ref $@ ? $@->message : $@;
        $err =~ s/\s+\z//;
        croak "SVG logo is not well-formed XML: $err";
    }
    _refuse('a document type declaration') if $doc->internalSubset || $doc->externalSubset;

    my $root = $doc->documentElement;
    _refuse('root element <' . $root->nodeName . '>; it must be <svg> in the SVG namespace')
        unless $root->localname eq 'svg' && ($root->namespaceURI // '') eq $SVG_NS;

    _check($_) for $doc->childNodes;

    my $out = $root->toString;
    utf8::encode($out) if utf8::is_utf8($out);
    return $out;
}

sub _check ($node) {
    my $type = $node->nodeType;
    return if $type == XML_TEXT_NODE || $type == XML_COMMENT_NODE;
    _refuse('a CDATA section') if $type == XML_CDATA_SECTION_NODE;
    _refuse('processing instruction <?' . $node->nodeName . '?>') if $type == XML_PI_NODE;
    _refuse('node ' . $node->nodeName) unless $type == XML_ELEMENT_NODE;

    my $tag = $node->nodeName;
    _refuse("element <$tag>")
        unless ($node->namespaceURI // '') eq $SVG_NS && $ELEMENTS{ $node->localname };

    for my $attr ($node->attributes) {
        next if $attr->isa('XML::LibXML::Namespace');    # declarations alone do nothing
        _check_attribute($tag, $attr);
    }
    _check($_) for $node->childNodes;
}

sub _check_attribute ($tag, $attr) {
    my $ns    = $attr->namespaceURI // '';
    my $local = $attr->localname;
    my $name  = $ns eq ''        ? $local
              : $ns eq $XLINK_NS ? "xlink:$local"
              : $ns eq $XML_NS   ? "xml:$local"
              :                    undef;
    _refuse('attribute ' . $attr->nodeName . "= on <$tag>") unless $name && $ATTRIBUTES{$name};

    my $value = $attr->value;
    # Presentation attributes are parsed as CSS, where an escape such as \75rl( spells url(
    # past the check below; no attribute a logo needs has a backslash in it.
    _refuse(qq{a backslash in $name="$value" on <$tag>; CSS escapes are not allowed}) if $value =~ /\\/;
    if ($local eq 'href') {
        _refuse(qq{href "$value" on <$tag>; it must start with #}) unless $value =~ /\A#/;
    }
    _refuse(qq{url() in $name="$value" on <$tag>; it must point within the logo (url(#...))})
        if $value =~ /url\s*\(\s*['"]?(?!#)/i;
}

1;

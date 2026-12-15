# ABOUTME: WCAG contrast maths for tenant brand accents: luminance, ratios, alpha compositing.
# ABOUTME: accent_ok applies ADR 008 decision 6 and derives the accent's dark-scheme variant.
use 5.42.0;

package Registry::Brand::Contrast;

use Carp qw(croak);
use Exporter qw(import);
use List::Util qw(max min);
use POSIX qw(floor);

our @EXPORT_OK = qw(parse_color to_hex ratio composite light_card dark_card accent_ok dark_variant);

# The minimum ratio for normal-size text (WCAG 2 AA).
use constant MIN_RATIO => 4.5;

# How much each lightening step adds to the HSL lightness, and so the most steps it can take.
use constant LIGHTEN_STEP => 0.02;
use constant MAX_STEPS    => 1 / LIGHTEN_STEP;

# The card surfaces from public/css/theme.css: --card-bg composited over --bg-primary,
# in the light scheme and in the dark one.
my $LIGHT_CARD = composite('rgba(255, 255, 255, 0.85)', '#f0e6ff');
my $DARK_CARD  = composite('rgba(26, 8, 41, 0.85)',     '#0a0014');

sub light_card { +{ %$LIGHT_CARD } }
sub dark_card  { +{ %$DARK_CARD } }

# A colour is a hashref { r, g, b, a } with channels in 0..255 (unrounded) and a in 0..1.
# Accepts '#rrggbb', 'rgb(r, g, b)', 'rgba(r, g, b, a)' or such a hashref.
sub parse_color ($c) {
    croak 'colour is undefined' unless defined $c;
    return { r => $c->{r}, g => $c->{g}, b => $c->{b}, a => $c->{a} // 1 } if ref $c eq 'HASH';
    if ($c =~ /\A#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})\z/i) {
        return { r => hex $1, g => hex $2, b => hex $3, a => 1 };
    }
    my $num = qr/\s*(\d+(?:\.\d+)?|\.\d+)\s*/;
    if ($c =~ /\Argba?\($num,$num,$num(?:,$num)?\)\z/i) {
        my %c = (r => $1, g => $2, b => $3, a => $4 // 1);
        croak "colour '$c' has a channel above 255" if grep { $c{$_} > 255 } qw(r g b);
        croak "colour '$c' has an alpha outside 0..1" if $c{a} > 1;
        return \%c;
    }
    croak "colour '$c' is not #rrggbb, rgb() or rgba()";
}

sub to_hex ($c) {
    $c = parse_color($c);
    return sprintf '#%02x%02x%02x', map { floor($c->{$_} + 0.5) } qw(r g b);
}

# Flattens a translucent colour onto an opaque background.
sub composite ($top, $under) {
    $top   = parse_color($top);
    $under = parse_color($under);
    my $a = $top->{a};
    croak "alpha $a is outside 0..1" if $a < 0 || $a > 1;
    croak 'the background must be opaque' unless $under->{a} == 1;
    my %mixed = map { $_ => $top->{$_} * $a + $under->{$_} * (1 - $a) } qw(r g b);
    return { %mixed, a => 1 };
}

sub _luminance ($c) {
    my $lin = sub ($v) {
        $v /= 255;
        return $v <= 0.03928 ? $v / 12.92 : (($v + 0.055) / 1.055)**2.4;
    };
    return 0.2126 * $lin->($c->{r}) + 0.7152 * $lin->($c->{g}) + 0.0722 * $lin->($c->{b});
}

# The WCAG contrast ratio between two opaque colours, unrounded.
sub ratio ($x, $y) {
    my ($hi, $lo) = sort { $b <=> $a } map { _luminance(parse_color($_)) } $x, $y;
    return ($hi + 0.05) / ($lo + 0.05);
}

# Two decimals, truncated, so a ratio just under the minimum never prints as the minimum.
sub _shown ($r) { sprintf '%.2f', floor($r * 100) / 100 }

sub _rgb_to_hsl ($c) {
    my ($r, $g, $b) = map { $c->{$_} / 255 } qw(r g b);
    my ($hi, $lo) = (max($r, $g, $b), min($r, $g, $b));
    my $l = ($hi + $lo) / 2;
    my $d = $hi - $lo;
    return (0, 0, $l) if $d == 0;    # achromatic: no hue, no saturation
    my $s = $d / (1 - abs(2 * $l - 1));
    my $h = $hi == $r ? (($g - $b) / $d) + ($g < $b ? 6 : 0)
          : $hi == $g ? (($b - $r) / $d) + 2
          :             (($r - $g) / $d) + 4;
    return ($h * 60, $s, $l);
}

sub _hsl_to_rgb ($h, $s, $l) {
    my $c = (1 - abs(2 * $l - 1)) * $s;
    my $hp = $h / 60;
    my $x = $c * (1 - abs(($hp - 2 * floor($hp / 2)) - 1));
    my ($r, $g, $b) = $hp < 1 ? ($c, $x, 0)
                    : $hp < 2 ? ($x, $c, 0)
                    : $hp < 3 ? (0, $c, $x)
                    : $hp < 4 ? (0, $x, $c)
                    : $hp < 5 ? ($x, 0, $c)
                    :           ($c, 0, $x);
    my $m = $l - $c / 2;
    return { r => ($r + $m) * 255, g => ($g + $m) * 255, b => ($b + $m) * 255, a => 1 };
}

# The accent lightened in HSL steps until it reaches MIN_RATIO against the dark card.
# Returns '#rrggbb'; dies if lightening reaches white first.
sub dark_variant ($accent) {
    my ($h, $s, $l) = _rgb_to_hsl(parse_color($accent));
    for my $step (0 .. MAX_STEPS) {
        my $candidate = to_hex(_hsl_to_rgb($h, $s, $l));
        return $candidate if ratio($candidate, $DARK_CARD) >= MIN_RATIO;
        last if $l >= 1;
        $l = min(1, $l + LIGHTEN_STEP);
    }
    croak "accent $accent cannot be lightened to "
        . MIN_RATIO . ':1 against the dark card before reaching white';
}

# ADR 008 decision 6. Returns { accent, dark } or dies naming the failed surface and its ratio.
#  1. the accent against the light card;
#  2. white text on the accent (implied by rule 1, since the light card is near-white; kept as
#     a defensive check);
#  3. the dark variant against the dark card.
sub accent_ok ($hex) {
    my $shown = defined $hex ? "'$hex'" : 'undef';
    croak "accent $shown is not a #rrggbb colour"
        unless defined $hex && $hex =~ /\A#[0-9a-f]{6}\z/i;
    my $accent = lc $hex;

    my $on_card = ratio($accent, $LIGHT_CARD);
    croak "accent $accent reaches only " . _shown($on_card)
        . ':1 against the light card; it needs ' . MIN_RATIO . ':1'
        if $on_card < MIN_RATIO;

    my $white = ratio('#ffffff', $accent);
    croak "white text on accent $accent reaches only " . _shown($white)
        . ':1; it needs ' . MIN_RATIO . ':1'
        if $white < MIN_RATIO;

    return { accent => $accent, dark => dark_variant($accent) };
}

1;

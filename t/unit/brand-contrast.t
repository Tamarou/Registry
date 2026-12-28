# ABOUTME: Tests the WCAG contrast helpers and the tenant accent rule (ADR 008 decision 6).
# ABOUTME: Every candidate's ratios were computed first and are recorded beside its case.
use 5.42.0;
use Test::More;
use Mojo::File qw(curfile);

use Registry::Brand::Contrast qw(
    parse_color to_hex ratio composite light_card dark_card accent_ok dark_variant
);

# The warnings a block emits.
sub warnings :prototype(&) ($code) {
    my @caught;
    local $SIG{__WARN__} = sub { push @caught, @_ };
    $code->();
    return @caught;
}

sub close_to ($got, $want, $name) {
    ok abs($got - $want) < 0.0001, $name or diag "got $got, want $want";
}

subtest 'ratio follows the WCAG formula' => sub {
    is ratio('#ffffff', '#000000'), 21, 'white on black is 21:1';
    is ratio('#000000', '#ffffff'), 21, 'the order of the two colours does not matter';
    is ratio('#bf349a', '#bf349a'), 1, 'a colour against itself is 1:1';
    close_to ratio('#ffffff', '#bf349a'), 5.0322, 'white on the default accent';
};

subtest 'composite flattens rgba onto its background' => sub {
    is_deeply composite('rgba(255, 255, 255, 0.85)', '#f0e6ff'),
        { r => 252.75, g => 251.25, b => 255, a => 1 }, 'the light card, unrounded';
    is to_hex(composite('rgba(26, 8, 41, 0.85)', '#0a0014')), '#180726', 'the dark card';
    is to_hex(composite('rgba(0, 0, 0, 0.5)', '#ffffff')), '#808080', 'half black over white is mid grey';
};

subtest 'composite alpha edges' => sub {
    is_deeply composite('rgba(191, 52, 154, 0)', '#f0e6ff'),
        { r => 240, g => 230, b => 255, a => 1 }, 'alpha 0 returns the background';
    is_deeply composite('rgba(191, 52, 154, 1)', '#f0e6ff'),
        { r => 191, g => 52, b => 154, a => 1 }, 'alpha 1 returns the colour';
    eval { composite({ r => 0, g => 0, b => 0, a => -0.1 }, '#ffffff') };
    like $@, qr/alpha -0\.1 is outside 0\.\.1/, 'a negative alpha is refused';
    eval { composite({ r => 0, g => 0, b => 0, a => 1.1 }, '#ffffff') };
    like $@, qr/alpha 1\.1 is outside 0\.\.1/, 'an alpha above 1 is refused';
    eval { composite('rgba(0, 0, 0, 1.5)', '#ffffff') };
    like $@, qr/alpha outside 0\.\.1/, 'an rgba() string with alpha above 1 is refused';
};

subtest 'card surfaces match public/css/theme.css' => sub {
    my $css = curfile->dirname->dirname->dirname->child('public/css/theme.css')->slurp;
    my @card = $css =~ /--card-bg:\s*(rgba\([^)]+\))/g;
    my @page = $css =~ /--bg-primary:\s*(#[0-9a-fA-F]{6})/g;
    is scalar @card, 2, 'theme.css has a light and a dark --card-bg';
    is scalar @page, 2, 'theme.css has a light and a dark --bg-primary';
    is_deeply light_card(), composite($card[0], $page[0]), 'the light card is the light tokens';
    is_deeply dark_card(),  composite($card[1], $page[1]), 'the dark card is the dark tokens';
};

# Recorded ratios (light card / white on accent / dark card):
#   #bf349a  4.8984 / 5.0322 / 3.8104  -> passes; dark variant #cc45a8 at 4.5510
#   #f7e8f2  1.1497 / 1.1811 / 16.2344 -> fails rule 1
subtest 'accent_ok applies ADR 008 decision 6' => sub {
    close_to ratio('#bf349a', light_card()), 4.8984, 'the default accent against the light card';
    close_to ratio('#bf349a', dark_card()),  3.8104, 'the default accent against the dark card';

    my $ok = accent_ok('#bf349a');
    is_deeply $ok, { accent => '#bf349a', dark => '#cc45a8' }, 'the default accent passes';
    close_to ratio($ok->{dark}, dark_card()), 4.5510, 'its dark variant clears 4.5 on the dark card';

    is accent_ok('#BF349A')->{accent}, '#bf349a', 'upper-case hex is accepted and lower-cased';

    close_to ratio('#f7e8f2', light_card()), 1.1497, 'the pale accent against the light card';
    eval { accent_ok('#f7e8f2') };
    like $@, qr/accent #f7e8f2 reaches only 1\.14:1 against the light card; it needs 4\.5:1/,
        'a pale accent dies naming the light card and its ratio';
};

subtest 'no rounding up at the 4.5 boundary' => sub {
    # #188280 is 4.49892:1 against the light card: "4.5" to one decimal, "4.50" to two.
    my $r = ratio('#188280', light_card());
    close_to $r, 4.49892, 'recorded ratio';
    is sprintf('%.1f', $r), '4.5', 'it rounds to 4.5';
    eval { accent_ok('#188280') };
    like $@, qr/accent #188280 reaches only 4\.49:1 against the light card/,
        'it is refused, and the message does not round it up';
};

subtest 'dark variant lightens in HSL steps' => sub {
    is dark_variant('#cc45a8'), '#cc45a8', 'a colour already at 4.5 on the dark card is its own variant';
    my $from = parse_color('#bf349a');
    my $to   = parse_color(dark_variant('#bf349a'));
    ok $to->{$_} >= $from->{$_}, "lightening does not darken the $_ channel" for qw(r g b);
    # White is 19.17:1 on the dark card, so lightening always passes before it would reach
    # white; dark_variant's "reached white" refusal is defensive, like rule 2.
    close_to ratio('#ffffff', dark_card()), 19.1749, 'white on the dark card';
};

subtest 'dark variant terminates for achromatic accents' => sub {
    # #000000: 20.4413 light / 21.0000 white / 1.0952 dark. #595959: 6.8184 / 7.0047 / 2.7374.
    is_deeply accent_ok('#000000'), { accent => '#000000', dark => '#808080' }, 'black';
    is_deeply accent_ok('#595959'), { accent => '#595959', dark => '#7d7d7d' }, 'dark grey';
    is dark_variant('#ffffff'), '#ffffff', 'white needs no lightening';

    my ($checked, $bad) = (0, 0);
    my @warnings = warnings {
        for my $r (map { $_ * 15 } 0 .. 17) {
            for my $g (map { $_ * 15 } 0 .. 17) {
                for my $b (map { $_ * 15 } 0 .. 17) {
                    my $hex  = to_hex({ r => $r, g => $g, b => $b });
                    my $dark = eval { dark_variant($hex) };
                    $checked++;
                    $bad++, diag "$hex: " . ($@ || 'short') unless $dark && ratio($dark, dark_card()) >= 4.5;
                }
            }
        }
    };
    is $checked, 5832, 'swept 18 steps per channel';
    is $bad, 0, 'every swept colour yields a dark variant at 4.5 or more';
    is_deeply \@warnings, [], 'and the sweep emits no warnings';
};

subtest 'rule 1 implies rule 2 (white text on the accent)' => sub {
    # The light card is near-white (luminance below white's), so any colour at 4.5 against it
    # is further still from white. No colour can fail rule 2 alone; accent_ok keeps it as a
    # defensive check.
    my ($passing, $white_fails) = (0, 0);
    for my $r (map { $_ * 15 } 0 .. 17) {
        for my $g (map { $_ * 15 } 0 .. 17) {
            for my $b (map { $_ * 15 } 0 .. 17) {
                my $c = { r => $r, g => $g, b => $b };
                next unless ratio($c, light_card()) >= 4.5;
                $passing++;
                $white_fails++ if ratio('#ffffff', $c) < 4.5;
            }
        }
    }
    ok $passing > 1000, "the sweep has many rule-1 passes ($passing)";
    is $white_fails, 0, 'none of them fails rule 2';
};

subtest 'accent_ok refuses malformed hex' => sub {
    for my $case (['bf349a', qr/'bf349a'/], ['#bf34', qr/'#bf34'/], ['#gggggg', qr/'#gggggg'/],
                  ['', qr/''/], [undef, qr/undef/], ['#bf349a ', qr/'#bf349a '/],
                  ["#bf349a\n", qr/'#bf349a\n'/]) {
        my ($input, $named) = @$case;
        my $label = defined $input ? "'" . ($input =~ s{\n}{\\n}gr) . "'" : 'undef';
        my @warnings = warnings { eval { accent_ok($input) } };
        like $@, qr/accent .* is not a #rrggbb colour/s, "$label is refused";
        like $@, $named, "and the message names $label";
        is_deeply \@warnings, [], "without a Perl warning for $label";
    }
};

done_testing;

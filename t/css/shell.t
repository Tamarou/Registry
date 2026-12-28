# ABOUTME: Checks app.css section 18 (the page shell): its classes, min-width-only layers at 768px and 1280px (and the no-script menu),
# ABOUTME: tokens only, no single-purpose utility classes, a bar of at most 56px and touch targets of at least 44px.
use 5.42.0;
use Test::More;
use Mojo::File qw(curfile);

my $root      = curfile->dirname->dirname->dirname;
my $app_css   = $root->child('public/css/app.css')->slurp('UTF-8');
my $theme_css = $root->child('public/css/theme.css')->slurp('UTF-8');

my @SHELL_CLASSES = qw(
    shell shell-skip shell-bar shell-brand shell-menu-button shell-nav shell-sheet shell-sheet-close
    shell-group shell-link shell-offer shell-main shell-footer
);

my %LAYERS = map { $_ => 1 } ( 768, 1280 );

my $NAMED_COLOUR = qr/\b(?:white|black|red|green|blue|yellow|orange|purple|pink|magenta|cyan|aqua|fuchsia|lime|navy|teal|olive|maroon|silver|gr[ae]y)\b/i;

# Comments removed, so a word in a comment is not read as CSS
sub strip_comments ($css) { $css =~ s{/\*.*?\*/}{}gsr }

# Rules as { media => prelude or '', selector => ..., decls => [[prop, value], ...] }
sub parse_rules ( $css, $media = '' ) {
    my @rules;
    $css = strip_comments($css);
    while ( $css =~ /\G\s*([^{}]+?)\s*\{/gc ) {
        my $prelude = $1;
        my $start   = pos $css;
        my $depth   = 1;
        while ( $depth && $css =~ /\G[^{}]*([{}])/gc ) {
            $depth += $1 eq '{' ? 1 : -1;
        }
        my $body = substr $css, $start, pos($css) - $start - 1;
        if ( $prelude =~ /^\@media\b/ ) {
            push @rules, parse_rules( $body, $prelude );
        }
        else {
            my @decls = map { [ map { s/^\s+|\s+$//gr } split /:/, $_, 2 ] }
                grep {/:/} split /;/, $body;
            push @rules, { media => $media, selector => $prelude =~ s/\s+/ /gr, decls => \@decls };
        }
    }
    return @rules;
}

# What is wrong with a stretch of shell CSS, one line per problem
sub css_problems ($css) {
    my @problems;
    for my $query ( strip_comments($css) =~ /\@media\s*([^{]+?)\s*\{/g ) {
        # The one query that is not a width: the phone's menu without script (no Menu to open a sheet).
        next if $query =~ /^\(\s*scripting\s*:\s*none\s*\)$/;
        push @problems, "max-width query: $query" if $query =~ /max-width/;
        for my $px ( $query =~ /(\d+)px/g ) {
            push @problems, "breakpoint ${px}px is not a shell layer" unless $LAYERS{$px};
        }
        push @problems, "query is not a min-width layer: $query"
            unless $query =~ /^\(\s*min-width\s*:\s*\d+px\s*\)$/;
    }
    my @rules = parse_rules($css);
    my %rules_styling;
    $rules_styling{$_}++ for map { $_->{selector} =~ /(\.[A-Za-z][\w-]*)/g } @rules;
    for my $rule (@rules) {
        for my $decl ( $rule->{decls}->@* ) {
            my ( $prop, $value ) = @$decl;
            push @problems, "hex colour in $rule->{selector} { $prop }"
                if $value =~ /#[0-9a-fA-F]{3,8}\b/;
            push @problems, "colour function in $rule->{selector} { $prop }"
                if $value =~ /\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(/i;
            push @problems, "named colour in $rule->{selector} { $prop }"
                if $value =~ $NAMED_COLOUR && $prop !~ /^--/;
        }
        # One property on a bare class nothing else styles; a layer refining a component is not one
        push @problems, "single-purpose utility class $rule->{selector}"
            if $rule->{selector} =~ /^\.[A-Za-z][\w-]*$/
            && $rule->{decls}->@* == 1
            && $rules_styling{ $rule->{selector} } == 1;
    }
    return @problems;
}

sub section_18 ($css) {
    my ($section) = $css =~ m{(/\*\s*=+\s*18\. PAGE SHELL.*?)(?=/\*\s*=+\s*\d+\.|\z)}s;
    return $section;
}

sub defined_tokens (@css) {
    return map { $_ => 1 } map { /(--[\w-]+)\s*:/g } map { strip_comments($_) } @css;
}

my %TOKENS = defined_tokens( $theme_css, $app_css );
my %TOKEN_VALUE;
for my $rule ( parse_rules($theme_css), parse_rules($app_css) ) {
    for my $decl ( $rule->{decls}->@* ) {
        $TOKEN_VALUE{ $decl->[0] } //= $decl->[1] if $decl->[0] =~ /^--/;
    }
}

# A length in px, through a var() and from rem at the 16px root
sub px ($value) {
    $value = $TOKEN_VALUE{$1} // '' while $value =~ /^var\(\s*(--[\w-]+)\s*\)$/;
    return $1          if $value =~ /^(\d+(?:\.\d+)?)px$/;
    return $1 * 16     if $value =~ /^(\d+(?:\.\d+)?)rem$/;
    return undef;
}

sub base_decls ( $rules, $selector, @props ) {
    my %want = map { $_ => 1 } @props;
    return map { $_->[1] }
        grep { $want{ $_->[0] } }
        map  { $_->{decls}->@* }
        grep { !length $_->{media} && grep { $_ eq $selector } split /\s*,\s*/, $_->{selector} } @$rules;
}

my $shell = section_18($app_css);
ok $shell, 'app.css has section 18, PAGE SHELL' or BAIL_OUT('no section 18');
my @shell_rules = parse_rules($shell);

subtest 'section 18 styles the shell classes' => sub {
    for my $class (@SHELL_CLASSES) {
        ok( ( grep { $_->{selector} =~ /\.\Q$class\E(?![\w-])/ } @shell_rules ),
            ".$class is styled in section 18" );
    }
};

subtest 'section 18 is base-first and tokens only' => sub {
    my @queries = strip_comments($shell) =~ /\@media\s*([^{]+?)\s*\{/g;
    ok scalar @queries, 'section 18 has min-width layers';
    my %seen = map { /(\d+)px/ ? ( $1 => 1 ) : () } @queries;
    is_deeply [ sort { $a <=> $b } keys %seen ], [ 768, 1280 ], 'its layers are at 768px and 1280px';
    is_deeply [ css_problems($shell) ], [], 'no max-width query, other breakpoint, literal colour or utility class';
};

subtest 'checker flags forbidden css' => sub {
    my %bad = (
        'max-width query'    => '@media (max-width: 767px) { .shell-bar { padding: 0; margin: 0; } }',
        '1024px breakpoint'  => '@media (min-width: 1024px) { .shell-bar { padding: 0; margin: 0; } }',
        'other media query'  => '@media (scripting: enabled) { .shell-bar { padding: 0; margin: 0; } }',
        'hex literal'        => '.shell-bar { color: #fff; padding: 0; }',
        'rgb() literal'      => '.shell-bar { background: rgb(0 0 0 / 0.5); padding: 0; }',
        'named colour'       => '.shell-bar { border: 1px solid white; padding: 0; }',
        'utility class'      => '.wrap-anywhere { overflow-wrap: anywhere; }',
    );
    for my $case ( sort keys %bad ) {
        ok scalar css_problems( $bad{$case} ), "flags a $case";
    }
    is_deeply [
        css_problems( <<~'CSS' )
        .shell-bar { color: var(--text-primary); padding: var(--space-2); }
        .shell-main code { overflow-wrap: anywhere; }
        @media (min-width: 768px) { .shell-bar { padding: var(--space-4); gap: var(--space-4); } }
        @media (min-width: 1280px) { .shell-main { padding: var(--space-8); margin: 0 auto; } }
        @media (scripting: none) { .shell-nav { display: block; flex: 1 0 100%; } }
        CSS
    ], [], 'passes tokens, a semantic rule, the two layers and the no-script menu';
};

# The var() names in a stretch of CSS that neither stylesheet defines
sub missing_tokens ($css) {
    return grep { !$TOKENS{$_} } strip_comments($css) =~ /var\(\s*(--[\w-]+)/g;
}

subtest 'tokens are defined' => sub {
    ok scalar( () = $shell =~ /var\(--/g ), 'section 18 uses tokens';
    is_deeply [ missing_tokens($shell) ], [], 'every var() in section 18 names a token theme.css or app.css defines';
    is_deeply [ missing_tokens('.shell-bar { color: var(--text-primry); padding: 0; }') ], ['--text-primry'],
        'a misspelt token is caught';
};

subtest 'bar height and touch targets' => sub {
    my @height = map { px($_) } base_decls( \@shell_rules, '.shell-bar', qw(height block-size max-height max-block-size) );
    ok scalar( grep { defined && $_ <= 56 } @height ), '.shell-bar is held to at most 56px under 768px';
    my @floor = grep { defined && $_ > 56 }
        map { px($_) } base_decls( \@shell_rules, '.shell-bar', qw(min-height min-block-size) );
    is_deeply \@floor, [], 'nothing under 768px sets a floor above 56px';
    is_deeply [ grep { $_->{selector} =~ /\.shell-bar\b/ && $_->{media} =~ /max-width/ } @shell_rules ], [],
        'no max-width layer changes the bar';

    for my $target (qw(.shell-link .shell-menu-button)) {
        my @min = grep {defined} map { px($_) } base_decls( \@shell_rules, $target, qw(min-height min-block-size) );
        ok scalar( grep { $_ >= 44 } @min ), "$target declares a touch target of at least 44px";
    }
};

subtest 'long text in the page wraps on the element that holds it (A15)' => sub {
    ok( ( grep {
                $_->{selector} =~ /\.shell-main\b.*\bcode\b/
                    && grep { $_->[0] eq 'overflow-wrap' && $_->[1] eq 'anywhere' } $_->{decls}->@*
            } @shell_rules ),
        'code in .shell-main wraps anywhere' );
};

subtest 'radio and checkbox labels lay out inline in workflow fieldsets' => sub {
    my @inline = grep {
        $_->{selector} =~ /workflow-content.*fieldset/ && $_->{selector} =~ /checkbox|radio/
    } @shell_rules;
    ok scalar @inline, 'section 18 has a rule for choice controls in workflow fieldsets';
    ok( ( grep { grep { $_->[0] eq 'width' && $_->[1] eq 'auto' } $_->{decls}->@* } @inline ),
        'the control is not stretched to the full width' );
};

done_testing;

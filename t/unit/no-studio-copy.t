#!/usr/bin/env perl
# ABOUTME: Guards the copy rule that the customer organisation is a "tenant", never a "studio": templates outside %# comments
# ABOUTME: and the name/label/description/title values of workflows/*.y*ml may say "in-studio" (a physical class) and the listed exceptions only.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );
use YAML::XS ();
use experimental 'signatures';

# Phrases where "studio" means the artist's workplace, not the customer
# organisation. Each names its file and why it stays; one that no longer
# matches its file fails the run, so the list cannot go stale.
my $WORKPLACE = q{marketing line: the studio is where the artist makes art, not the customer organisation (G13)};
my @EXCEPTIONS = (
    { file => 'templates/index.html.ep',                       phrase => 'get back to the studio',  reason => $WORKPLACE },
    { file => 'templates/index.html.ep',                       phrase => 'More Studio Time',        reason => $WORKPLACE },
    { file => 'templates/index.html.ep',                       phrase => 'More Time in the Studio', reason => $WORKPLACE },
    { file => 'templates/index.html.ep',                       phrase => 'your studio time',        reason => $WORKPLACE },
    { file => 'templates/tenant-signup/index.html.ep',         phrase => 'get back to the studio',  reason => $WORKPLACE },
    { file => 'templates/tenant-signup/landing.html.ep',       phrase => 'get back to the studio',  reason => $WORKPLACE },
    { file => 'templates/registry-storefront/landing.html.ep', phrase => 'More studio time',        reason => $WORKPLACE },
);

# The workflow keys a person reads.
my @COPY_KEYS = qw( name label description title );

# Each use of the word, in any case or form ("Studio", "studios", "studio's"),
# that is not part of "in-studio".
sub studio_words ($text) {
    my $rest = $text =~ s/in-studio//gir;
    return $rest =~ /(\w*studio\w*(?:'s)?)/gi;
}

# Template lines that use the word, skipping %# comment lines, which never reach a page.
sub template_hits ($text) {
    return grep { !/\A\s*%#/ && studio_words($_) } split /\n/, $text;
}

# "key: value" for each copy key, at any depth, whose value uses the word.
# Parsing, not grepping, so a block-scalar value is read whole.
sub yaml_hits ($text) {
    my @hits;
    my $walk;
    $walk = sub ($node) {
        if ( ref $node eq 'HASH' ) {
            for my $key ( sort keys %$node ) {
                my $value = $node->{$key};
                push @hits, "$key: $value" if !ref $value && defined $value && grep( { $_ eq $key } @COPY_KEYS ) && studio_words($value);
                $walk->($value) if ref $value;
            }
        }
        elsif ( ref $node eq 'ARRAY' ) {
            $walk->($_) for @$node;
        }
    };
    $walk->( YAML::XS::Load($text) );
    return @hits;
}

# The file's text with each of its exceptions' phrases removed.
sub without_exceptions ( $rel, $text, $exceptions ) {
    for my $e ( grep { $_->{file} eq $rel } @$exceptions ) {
        $text =~ s/\Q$e->{phrase}\E//g;
    }
    return $text;
}

# Why each exception is not usable: it gives no reason, or its phrase is not in its file.
sub exception_problems ( $exceptions, $texts ) {
    my @problems;
    for my $e (@$exceptions) {
        my $what = "$e->{file}: '$e->{phrase}'";
        push @problems, "$what has no reason" unless length( $e->{reason} // '' );
        push @problems, "$what matches nothing: drop it" unless index( $texts->{ $e->{file} } // '', $e->{phrase} ) >= 0;
    }
    return @problems;
}

subtest 'matcher flags every studio form' => sub {
    ok scalar( studio_words($_) ), "flags '$_'" for 'Studio', 'STUDIO', 'studios', q{studio's}, 'Create My Studio';
    ok !studio_words($_), "does not flag '$_'" for 'in-studio', 'In-Studio', 'IN-STUDIO day view', 'tenant';
    is scalar( template_hits("<p>Your studio</p>\n") ), 1, 'flags a template line';
    is scalar( template_hits("%# the studio's own time\n  %# a studio comment\n") ), 0, 'does not flag a %# comment';
    is scalar( template_hits("<!-- the studio -->\n") ), 1, 'flags an HTML comment, which reaches the page';
    is scalar( yaml_hits("steps:\n  - slug: x\n    description: |\n      Set up the\n      studio's page\n") ), 1,
        'flags studio in a YAML block-scalar description';
    is scalar( yaml_hits("name: In-studio Booking\nsteps:\n  - label: In-Studio day\n") ), 0, 'does not flag in-studio in YAML';
    is scalar( yaml_hits("steps:\n  - class: Registry::DAO::Studio\n    title: Studio\n") ), 1, 'reads copy keys only';
};

my %texts;
$texts{ $_->to_rel('.')->to_string } = $_->slurp('UTF-8') for path('templates')->list_tree->grep(qr/\.ep\z/)->each;
my %workflows;
$workflows{ $_->to_rel('.')->to_string } = $_->slurp('UTF-8') for path('workflows')->list->grep(qr/\.ya?ml\z/)->each;

subtest 'exceptions need a reason and a match' => sub {
    my %sample = ( 'a.ep' => 'get back to the studio' );
    is_deeply [ exception_problems( [ { file => 'a.ep', phrase => 'get back to the studio' } ], \%sample ) ],
        [q{a.ep: 'get back to the studio' has no reason}], 'an exception with no reason fails';
    is_deeply [ exception_problems( [ { file => 'a.ep', phrase => 'More studio time', reason => 'r' } ], \%sample ) ],
        [q{a.ep: 'More studio time' matches nothing: drop it}], 'an exception that matches nothing fails';
    is_deeply [ exception_problems( [ { file => 'a.ep', phrase => 'get back to the studio', reason => 'r' } ], \%sample ) ],
        [], 'a reasoned, matching exception passes';
    is_deeply [ exception_problems( \@EXCEPTIONS, \%texts ) ], [], 'every listed exception has a reason and a match';
};

my @hits;
for my $rel ( sort keys %texts ) {
    push @hits, map {"$rel: $_"} template_hits( without_exceptions( $rel, $texts{$rel}, \@EXCEPTIONS ) );
}
for my $rel ( sort keys %workflows ) {
    push @hits, map {"$rel: $_"} yaml_hits( $workflows{$rel} );
}
is_deeply \@hits, [], 'no template or workflow copy calls the customer organisation a studio'
    or diag join "\n", @hits;

done_testing;

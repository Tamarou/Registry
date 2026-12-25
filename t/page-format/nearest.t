# ABOUTME: The known name nearest to a misspelt one, which a message can then suggest.
# ABOUTME: Near means two letters or fewer to add, take out or change.
use 5.42.0;
use Test::More;
use lib qw(t/lib);
use Test::Registry::CpuTime qw(least_cpu_time);
use Registry::PageFormat::Nearest;

sub nearest (@names) { return scalar Registry::PageFormat::Nearest::nearest(@names) }

for my $case (
    [ 'city',       'a letter too many',         qw(citty name city) ],
    [ 'text-input', 'a letter too few',          qw(txt-input textarea text-input) ],
    [ 'max',        'a capital letter',          qw(Max min max) ],
    [ 'city',       'two letters the wrong way', qw(ctiy name city) ],
    [ 'city',       'the same name',             qw(city cite city) ],
    [ 'cities',     'two letters away',          qw(citi name cities) ],
    [ 'cite',       'the first of a tie',        qw(citx cite city) ],
    [ 'city',       'a letter out at one end and in at the other', qw(xcit name city) ],
    [ 'city',       'a letter changed at each end', qw(xitz name city) ],
    [ 'city',       'a letter too many at each end', qw(xcityz name city) ],
    [ 'city',       'the nearest, not the first near one', qw(citty cite city) ],
    )
{
    my ( $expected, $what, @names ) = @$case;
    is nearest(@names), $expected, $what;
}

is nearest(qw(xylophone name city)), undef, 'nothing near';
is nearest(qw(abcd wxyd)),           undef, 'three letters changed';
is nearest(qw(city city_id)),        undef, 'a name three letters longer is skipped';
is nearest(qw(city_id city)),        undef, '... and one three letters shorter';
is nearest(qw(q x)),                 undef, 'as many letters to change as were typed';
is nearest(qw(ab a)),                'a',   '... but one of two is near';
is nearest(qw(ab ba abcd)),          undef, '... and two of two are not';
is nearest(qw(abc cb)),              'cb',  'two of three are near';
is nearest('city'),                  undef, 'no known name';
is_deeply [ Registry::PageFormat::Nearest::nearest(qw(xylophone city)) ], [undef], 'undef in a list too';

# A check asks this for each of the first 100 mistakes, so it must be quick when thousands of names are alike.
my @alike = map { sprintf 'tenant.value_number_%04d', $_ } 1 .. 5000;
my $look_up = sub { nearest( "tenant.valeu_numbr_$_", @alike ) for 8001 .. 8020 };
cmp_ok least_cpu_time( 2, $look_up ), '<', 2, '20 words are looked up among 5,000 long names that are alike in under 2 seconds';

done_testing;

# ABOUTME: The known name nearest to a misspelt one, which a message can then suggest.
# ABOUTME: Near means two letters or fewer to add, take out or change.
use 5.42.0;
use Test::More;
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
is nearest('city'),                  undef, 'no known name';
is_deeply [ Registry::PageFormat::Nearest::nearest(qw(xylophone city)) ], [undef], 'undef in a list too';

done_testing;

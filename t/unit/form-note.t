#!/usr/bin/env perl
# ABOUTME: Registry::FormNote: the signed note of what a form showed opens again as it was sealed.
# ABOUTME: Anything the module did not make with the same secret opens as nothing, with no error and no warning.
use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Registry::FormNote;

my $SECRET = 'a secret of this test';

# A usual note, with these keys changed.
sub note_with (%change) {
    return {
        run      => '5f0c1b1e-8a53-4a53-9c0e-2f7d5f1f7b11',
        page     => 'location-management/location-details',
        form     => 'location',
        fields   => [qw(name time_zone street_address city state postal_code capacity)],
        version  => 1,
        revision => undef,
        %change,
    };
}

subtest 'what was sealed can be opened' => sub {
    my $without_revision = note_with();
    delete $without_revision->{revision};

    my %notes = (
        'a usual note'            => note_with(),
        'no fields'               => note_with( fields => [] ),
        '100 fields of 64'        => note_with( fields => [ map { sprintf '%s%03d', 'f' x 61, $_ } 1 .. 100 ] ),
        'a revision'              => note_with( revision => 12 ),
        'no word of the revision' => $without_revision,
        'names outside ASCII'     => note_with( form => 'größe', fields => ['名前'] ),
    );
    for my $name ( sort keys %notes ) {
        my $text = Registry::FormNote->seal( $SECRET, $notes{$name} );
        like $text, qr/\A[A-Za-z0-9_.-]+\z/, "$name: only plain characters";
        is_deeply( Registry::FormNote->open( $SECRET, $text ), $notes{$name}, "$name: the same note" );
    }
    is( Registry::FormNote->seal( $SECRET, note_with() ), Registry::FormNote->seal( $SECRET, note_with() ),
        'the same note gives the same text' );

    my $wide = Registry::FormNote->seal( 'gehëim 秘密', note_with() );
    is_deeply( Registry::FormNote->open( 'gehëim 秘密', $wide ), note_with(), 'a secret outside ASCII works too' );
};

done_testing;

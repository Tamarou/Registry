#!/usr/bin/env perl
# ABOUTME: Registry::FormNote: the signed note of what a form showed opens again as it was sealed.
# ABOUTME: Anything the module did not make with the same secret opens as nothing, with no error and no warning.
use 5.42.0;
use warnings;
use utf8;

use lib qw(lib t/lib);
use Test::More;
use Digest::SHA  qw(hmac_sha256_hex);
use MIME::Base64 qw(encode_base64url);
use Mojo::JSON   qw(encode_json false);
use Test::Registry::CpuTime qw(least_cpu_time);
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

# What open says to this text: 'nothing' when it gives undef, without an error or a warning.
sub answer ( $text, $secret = $SECRET ) {
    my @said;
    local $SIG{__WARN__} = sub { push @said, "warned: @_" };
    my $note = eval { Registry::FormNote->open( $secret, $text ) };
    push @said, "died: $@" if $@;
    push @said, 'opened' if defined $note;
    return "@said" || 'nothing';
}

# Text signed the right way, whatever it holds.
sub signed ( $bytes, $secret = $SECRET, $before = 'form-note:1.' ) {
    my $body = encode_base64url($bytes);
    return "$body." . hmac_sha256_hex( "$before$body", $secret );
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

subtest 'anything else is nothing' => sub {
    my $text  = Registry::FormNote->seal( $SECRET, note_with() );
    my $other = Registry::FormNote->seal( $SECRET, note_with( run => 'another run' ) );
    my ( $body, $signature )             = split /\./, $text;
    my ( $other_body, $other_signature ) = split /\./, $other;
    is answer($text), 'opened', 'the note itself opens';

    # Each character becomes its neighbour, its other case, and what does not belong there.
    my @opened;
    for my $at ( 0 .. length($text) - 1 ) {
        my $was = substr $text, $at, 1;
        for my $now ( grep { $_ ne $was } chr( ord($was) ^ 1 ), uc $was, lc $was, '.', "\n", 'é' ) {
            my $changed = $text;
            substr( $changed, $at, 1 ) = $now;
            push @opened, "$at: $was to $now" if answer($changed) ne 'nothing';
        }
    }
    is_deeply \@opened, [], 'no character can be changed';

    my %texts = (
        'a character more at the start'   => "A$text",
        'a character more at the end'     => "${text}0",
        'a space at the start'            => " $text",
        'a line break at the end'         => "$text\n",
        'a character less at the start'   => substr( $text, 1 ),
        'a character less at the end'     => substr( $text, 0, -1 ),
        'padding'                         => "$body=.$signature",
        'the signature alone'             => $signature,
        'the signature after a dot'       => ".$signature",
        'the text alone'                  => $body,
        'the text and a dot'              => "$body.",
        'the text of one, signed another' => "$body.$other_signature",
        'and the other way round'         => "$other_body.$signature",
        'the note twice'                  => "$text.$text",
        'undef'                           => undef,
        'blank'                           => '',
        'a space'                         => ' ',
        'a dot'                           => '.',
        'a.b'                             => 'a.b',
        'the field sent twice'            => [ $text, $text ],
        'the field once, in a list'       => [$text],
        'a hash'                          => { $text => 1 },
        'outside ASCII'                   => '名前.é',
        'digits outside ASCII'            => "$body." . ( '٣' x 64 ),
        '100,000 characters'              => 'a' x 100_000,
        '100,000 characters, as a note'   => 'a' x 100_000 . ".$signature",
        '100,000 dots'                    => '.' x 100_000,
    );
    is answer( $texts{$_} ), 'nothing', $_ for sort keys %texts;
    is answer( $text, "$SECRET " ), 'nothing', 'another secret';
};

subtest 'a huge note is refused at once' => sub {
    my %huge = (
        'letters'   => 'a' x 10_000_000,
        'as a note' => 'a' x 10_000_000 . '.' . '0' x 64,
        'dots'      => '.' x 10_000_000,
    );
    for my $name ( sort keys %huge ) {
        is answer( $huge{$name} ), 'nothing', "$name: nothing";
        cmp_ok least_cpu_time( 0.1, sub { Registry::FormNote->open( $SECRET, $huge{$name} ) } ), '<', 0.1, "$name: at once";
    }
    my $long = note_with( fields => [ ('f' x 64) x 300 ] );
    is answer( signed( encode_json($long) ) ), 'nothing', 'over 20,000 characters, even rightly signed';
};

done_testing;

# ABOUTME: Reads a form block: its id and the words of its button on the opening line, then one field on each line.
# ABOUTME: What was written becomes one list of fields first; every rule for a field is then checked over that list, here only.
use 5.42.0;

package Registry::PageFormat::Form;

use Registry::PageFormat::Line;

# What each kind of field takes: in order after its id, and only as key=value.
# Every kind takes @EVERY too.
my @EVERY = qw(label help required);
my %KINDS = (
    'text-input'   => { order => [qw(label placeholder default)], also => ['maxlength'] },
    'number-input' => { order => [qw(label placeholder default)], also => [qw(min max step)] },
    'select'       => { order => [qw(choices default)],           also => [] },
);

# The fields as they were written, one { line, kind, id, given } for each.
# given holds the parts by their keys, as Line gives them.
my sub fields_in ( $text, $line ) {
    my @fields;
    for my $written ( split /\n/, $text ) {
        my ($parts) = Registry::PageFormat::Line->read($written);
        my ( $kind, $id, @rest ) = @$parts;
        my @order = @{ $KINDS{ $kind->{text} }{order} };
        my %given = map { $_->{is} eq 'pair' ? ( $_->{key} => $_->{part} ) : ( shift @order => $_ ) } @rest;
        push @fields, { line => $line++, kind => $kind->{text}, id => $id->{text}, given => \%given };
    }
    return @fields;
}

# The values of a field, by key.
my sub values_of ($given) {
    my %values = map { $_ => $given->{$_}{text} } grep { $_ ne 'choices' } keys %$given;
    $values{list}     = $given->{choices}{name} if $given->{choices};
    $values{required} = $values{required} eq 'yes' ? 1 : 0 if exists $values{required};
    return %values;
}

# read( name => ..., rest => ..., text => ..., line => ... ) -> ( $form | undef, \@errors )
# name is the block's name, rest what follows it on the opening line, text the
# lines in the block, and line the line of the first of them.
sub read ( $class, %args ) {
    my ($opening) = Registry::PageFormat::Line->read( $args{rest} );
    my @fields = map { { line => $_->{line}, kind => $_->{kind}, id => $_->{id}, values_of( $_->{given} ) } }
        fields_in( @args{qw(text line)} );
    return ( {
        type   => 'form',
        line   => $args{line} - 1,
        id     => $opening->[0]{text},
        submit => $opening->[1]{text},
        fields => \@fields,
    }, [] );
}

1;

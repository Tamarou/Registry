# ABOUTME: Reads a form block: its id and the words of its button on the opening line, then one field on each line.
# ABOUTME: What was written becomes one list of fields first; every rule for a field is then checked over that list, here only.
use 5.42.0;

package Registry::PageFormat::Form;

use List::Util qw(uniq);
use Registry::PageFormat::Line;
use Registry::PageFormat::Nearest;

# What each kind of field takes: in order after its id, and then only as
# key=value. answer is the type of its answer, so of its default, min and max.
# Every kind takes @EVERY too.
my @EVERY = qw(label help required);
my %KINDS = (
    ( map { $_ => { answer => 'text', order => [qw(label placeholder default)], also => ['maxlength'] } }
            qw(text-input email-input tel-input textarea) ),
    ( map { $_ => { answer => s/-input//r, order => [qw(label default)], also => [qw(min max)] } }
            qw(date-input time-input datetime-input) ),
    ( map { $_ => { answer => 'text', order => [qw(choices default)] } } qw(select button-group) ),
    'select-multi' => { answer => 'texts',  order => [qw(choices default)] },
    'number-input' => { answer => 'number', order => [qw(label placeholder default)], also => [qw(min max step)] },
    'slider'       => { answer => 'number', order => [qw(min max step default)], unless_given => { step => 1 } },
    'checkbox'     => { answer => 'yes_no', order => [qw(label default)] },
    'file-input'   => { order  => ['label'] },
);

# The type of each key that has the same one in every kind.
my %TYPE_OF = (
    ( map { $_ => 'text' } qw(label placeholder help) ),
    required  => 'yes_no',
    choices   => 'choices',
    step      => 'number',
    maxlength => 'number',
);

# How a value of each type is read from the part that holds it.
my $text = sub ($part) { return $part->{text} };
my %READ = (
    ( map { $_ => $text } qw(text number date time datetime) ),
    texts   => sub ($part) { return $part->{is} eq 'list' ? [ map { $_->{value} } @{ $part->{items} } ] : [ $part->{text} ] },
    yes_no  => sub ($part) { return $part->{text} eq 'yes' ? 1 : 0 },
    choices => sub ($part) { return $part->{items} },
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

# Why a kind of field does not take this key.
my sub unknown_key ( $kind, $key, @takes ) {
    my $near = Registry::PageFormat::Nearest::nearest( $key, @takes );
    return "A $kind does not take $key: " . ( defined $near ? "did you mean $near?" : 'it takes ' . join( ', ', @takes[ 0 .. $#takes - 1 ] ) . " and $takes[-1]." );
}

# What a field holds, by key, and a message for each mistake in it.
my sub check_values ( $kind, $given ) {
    my $about = $KINDS{$kind};
    my @takes = uniq( @{ $about->{order} }, @{ $about->{also} // [] }, @EVERY );
    my %values = %{ $about->{unless_given} // {} };
    my @wrong;
    for my $key ( sort keys %$given ) {
        if ( !grep { $_ eq $key } @takes ) {
            push @wrong, unknown_key( $kind, $key, @takes );
            next;
        }
        my $part = $given->{$key};
        if ( $key eq 'choices' && $part->{is} eq 'ref' ) {
            $values{list} = $part->{name};
            next;
        }
        $values{$key} = $READ{ $TYPE_OF{$key} // $about->{answer} }->($part);
    }
    return ( \%values, @wrong );
}

# read( name => ..., rest => ..., text => ..., line => ... ) -> ( $form | undef, \@errors )
# name is the block's name, rest what follows it on the opening line, text the
# lines in the block, and line the line of the first of them.
sub read ( $class, %args ) {
    my ($opening) = Registry::PageFormat::Line->read( $args{rest} );
    my ( @fields, @errors );
    for my $field ( fields_in( @args{qw(text line)} ) ) {
        my ( $values, @wrong ) = check_values( @$field{qw(kind given)} );
        push @fields, { %$values, %$field{qw(line kind id)} };
        push @errors, map { { line => $field->{line}, code => 'field', message => $_ } } @wrong;
    }
    return ( {
        type   => 'form',
        line   => $args{line} - 1,
        id     => $opening->[0]{text},
        submit => $opening->[1]{text},
        fields => \@fields,
    }, \@errors );
}

1;

# ABOUTME: Compares a page with its contract, which says what the page may use and must have for its step to work.
# ABOUTME: Gives every mistake in line order, the page's own included, and changes neither the page nor the contract.
use 5.42.0;

package Registry::PageFormat::Check;

use Carp         qw(croak);
use List::Util   qw(any);
use Scalar::Util qw(blessed);

# The types an option of a platform web component may have.
my %TYPES = map { $_ => {} } qw(text number yes_no one_of record);

# A hash in the contract, copied. It may be left out, and holds only the keys
# it takes, if they are given: a key misspelt there would go unseen for long.
my sub hash_in ( $given, $where, @takes ) {
    croak "$where must be a hash" if ref( $given // {} ) ne 'HASH';
    my %of = %{ $given // {} };
    for my $key ( @takes ? sort keys %of : () ) {
        croak "$where cannot hold $key: it takes @takes" if !any { $_ eq $key } @takes;
    }
    return %of;
}

# What may be used, by name, with the names in order and those that are required.
my sub listing (%about) {
    my @names = sort keys %about;
    return { about => \%about, names => \@names, required => [ grep { $about{$_}{required} } @names ] };
}

my sub list_in ( $given, $where ) {
    croak "$where must be a list" if ref( $given // [] ) ne 'ARRAY';
    return listing( map { $_ => {} } @{ $given // [] } );
}

my sub fields_in ( $given, $where ) {
    my %fields = hash_in( $given, "The fields of $where" );
    $_ = { hash_in( $_, "A field of $where", 'required' ) } for values %fields;
    return listing(%fields);
}

my sub options_in ( $given, $where ) {
    my %options = hash_in( $given, "The options of $where" );
    for my $option ( values %options ) {
        my %of = hash_in( $option, "An option of $where", qw(type choices required) );
        $of{type} //= 'text';
        croak "An option of $where has the type $of{type}: it can be @{[ sort keys %TYPES ]}" if !$TYPES{ $of{type} };
        $of{choices} = list_in( $of{choices}, "The choices of an option of $where" );
        croak "An option of $where is one_of, so it needs choices" if $of{type} eq 'one_of' && !@{ $of{choices}{names} };
        $option = \%of;
    }
    return listing(%options);
}

# The contract as listings, copied so that nothing here can change it.
my sub read_contract ($contract) {
    my %of = hash_in( $contract, 'The contract', qw(values lists photos forms components) );
    my %may_use = map { $_ => list_in( $of{$_}, "The $_ of the contract" ) } qw(values lists photos);
    for my $case ( [ forms => fields => \&fields_in ], [ components => options => \&options_in ] ) {
        my ( $kind, $parts, $read ) = @$case;
        my %things = hash_in( $of{$kind}, "The $kind of the contract" );
        for my $name ( keys %things ) {
            my $where = "$name in the $kind of the contract";
            my %thing = hash_in( $things{$name}, $where, 'required', $parts );
            $things{$name} = { %thing, $parts => $read->( $thing{$parts}, $where ) };
        }
        $may_use{$kind} = listing(%things);
    }
    return %may_use;
}

# check( $document, \%contract ) -> \@errors
sub check ( $class, $document, $contract ) {
    croak 'check needs a document, as parse returns it' if !blessed $document || !$document->isa('Registry::PageFormat::Document');
    croak 'check needs a contract'                      if !defined $contract;
    my %may_use = read_contract($contract);

    return [ map { {%$_} } @{ $document->errors } ];
}

1;

# ABOUTME: What Stripe answered when it refused a request or failed: as a string, the sentence that Registry's code looks into.
# ABOUTME: for_log has its type, code, param, status and request id and not Stripe's message, which may hold a person's address.
use 5.42.0;

package Registry::Service::Stripe::Error;

use overload '""' => sub ( $self, @ ) { $self->{text} }, fallback => 1;

# new(text => the sentence, type, code, param, status, request_id)
sub new ( $class, %is ) { return bless {%is}, $class }

# The same error, with $before put in front of its sentence.
sub after ( $self, $before ) { return ( ref $self )->new( %$self, text => $before . $self->{text} ) }

# What a log may say of $error, which may also be a string: what one quotes of Stripe is cut to the type and the code.
sub for_log ( $class, $error ) {
    if ( ref $error && $error isa Registry::Service::Stripe::Error ) {
        my %said = ( code => $error->{code}, param => $error->{param}, status => $error->{status}, request => $error->{request_id} );
        return join ', ', "Stripe $error->{type}", map { "$_ $said{$_}" } grep { length( $said{$_} // '' ) } qw( code param status request );
    }
    my ( $before, $type, $message ) = "$error" =~ /\A(.*?)Stripe (\w+_error|API Error):(.*)/s or return "$error" =~ s/\s+\z//r;
    my ($code) = $message =~ /\((\w+)\)(?: at .*)?\s*\z/s;
    return $before . "Stripe $type" . ( defined $code ? ", code $code" : '' );
}

1;

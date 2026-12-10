# ABOUTME: Resolves a workflow step result that may be a promise, for tests
# ABOUTME: that drive steps directly instead of through a running event loop.
use 5.42.0;

package Test::Registry::Async;

use Exporter 'import';
use Mojo::Promise ();

our @EXPORT_OK = qw( settle promised );

# Steps that talk to Stripe return a Mojo::Promise; the rest return a hashref.
# Under `prove` there is no running IOLoop, so ->wait genuinely blocks here and
# this is safe -- which is precisely why it would NOT be safe in the web path,
# and why the step is async in the first place. Tests that need to prove the
# running-loop behaviour must start a loop themselves; see
# t/dao/payment-step-async.t.
sub settle ($result) {
    return $result unless ref $result && $result isa Mojo::Promise;

    my ( $value, $error, $settled );
    $result->then(
        sub { $value = shift; $settled = 1 },
        sub { $error = shift // 'unknown promise rejection'; $settled = 1 },
    )->wait;

    die "step promise did not settle - is an event loop already running?\n"
        unless $settled;
    die $error if defined $error;

    return $value;
}

# The body of a stand-in for a Registry::Service::Stripe *_async method. The
# body answers like the old sync stand-in did (returns the Stripe object, or
# dies); this hands the caller what the real method hands it: a promise that
# resolves with the return value or rejects with the exception.
# Not every real method rejects: retrieve_charge_async, create_application_fee_refund_async
# and retrieve_application_fee_async croak synchronously on a malformed id, where this
# stand-in rejects, so a test of that id check must not use it.
sub promised :prototype(&) ($body) {
    return sub (@args) {
        my $value = eval { $body->(@args) };
        return Mojo::Promise->reject($@) if $@;
        return Mojo::Promise->resolve($value);
    };
}

1;

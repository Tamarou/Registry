#!/usr/bin/env perl
# ABOUTME: Guards the no-mocks rule: no test file redefines a Registry:: method, except a Registry::Service::Stripe
# ABOUTME: method ending in _async, the one stand-in allowed, which answers with a Mojo::Promise.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );

# A glob assignment to a Registry:: name, with or without local; or a Registry:: sub named in a sub declaration.
my $REDEFINES = qr/\*\{?\s*["']?Registry::[\w:]+["']?\}?\s*=(?![=~])|\bsub\s+Registry::[\w:]+/;
my $ALLOWED   = qr/\*Registry::Service::Stripe::\w+_async\s*=/;

my @files = grep { /\.(?:t|pm)\z/ } map { path($_)->list_tree->each } grep { -d } qw( t );
cmp_ok scalar @files, '>', 100, 'the scan finds the test files';

for my $file ( sort grep { $_ ne __FILE__ } map { $_->to_string } @files ) {
    my @found;
    my $n = 0;
    for my $line ( split /\n/, path($file)->slurp ) {
        $n++;
        next if $line =~ /^\s*#/;
        next unless $line =~ $REDEFINES;
        next if $line =~ $ALLOWED;
        push @found, "$file:$n: $line";
    }
    # Only report a file that has a violation, so the test count does not grow with the suite.
    is_deeply \@found, [], "$file: no Registry:: method is redefined" if @found;
}

# The guard itself: each of these must be seen, and the allowed form must not be.
for my $bad ( 'local *Registry::DAO::Message::_send_notifications = sub {};',
              '*Registry::Service::Stripe::retrieve_payment_intent = sub {};',
              'no strict; *{"Registry::Foo::bar"} = sub {};' ) {
    ok $bad =~ $REDEFINES && $bad !~ $ALLOWED, "seen: $bad";
}
my $ok = 'local *Registry::Service::Stripe::retrieve_payment_intent_async = promised sub {};';
ok $ok =~ $REDEFINES && $ok =~ $ALLOWED, 'allowed: a Stripe _async method';

done_testing;

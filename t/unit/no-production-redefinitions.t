#!/usr/bin/env perl
# ABOUTME: Guards the no-mocks rule: no test redefines a Registry:: or Mojo::UserAgent:: method or defines a Mock* class,
# ABOUTME: except Registry::Service::Stripe::*_async stand-ins, plus an allowlist of leftovers that may only shrink.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );

# The one stand-in the rule allows: a Registry::Service::Stripe method ending in _async,
# which answers with a Mojo::Promise. Removed from the text before anything is judged,
# so it exempts only itself, never the rest of its line.
my $ALLOWED = qr/(?:local\s+)?\*\s*Registry::Service::Stripe::[a-z_]+_async\s*=/;

# A glob assigned to a name under a forbidden namespace, spelled out; whitespace may include newlines.
my $NS   = qr/(?:Registry|Mojo::UserAgent|Mock\w*)::[\w:]+/;
my @FORBIDDEN = (
    [ 'a glob assigned to a Registry::, Mojo::UserAgent:: or Mock*:: name' => qr/\*\s*\{?\s*["']?$NS["']?\s*\}?\s*=(?![=~])/ ],
    [ 'a sub declared under a Registry:: or Mojo::UserAgent:: name'        => qr/\bsub\s+(?:Registry|Mojo::UserAgent)::/ ],
    [ 'a glob whose name is not a literal (*{ ... } or *$name assigned)'   => qr/\*\s*\{(?:[^{}]|\{[^{}]*\})*\}\s*=(?![=~])|\*\s*\$\w+\s*=(?![=~])/ ],
    [ 'monkey_patch, install_sub or add_method on a Registry:: class'      => qr/\b(?:monkey_patch|install_sub|Sub::Install\w*|add_method)\b[^;]*\b(?:Registry|Mojo::UserAgent)::|\b(?:Registry|Mojo::UserAgent)::[\w:]+\s*->\s*meta\s*->\s*add_method/ ],
    [ 'around, before or after naming a Registry:: method'                 => qr/(?:^|[;{}])\s*(?:around|before|after)\s*\(?\s*["']?(?:Registry|Mojo::UserAgent)::/m ],
    [ 'a package declared under Registry:: in a test'                       => qr/^\s*package\s+Registry::/m ],
    [ 'a Mock*-named class or Test::Mock* helper'                          => qr/^\s*package\s+Mock\w+|\bTest::Mock\w+/m ],
);

# Leftovers that could not be removed, each with its reason. A file here may hold
# violations; it may never gain a kind of one it was not listed for, and a file with
# none left must be dropped from the list. Never add a file.
my %LEFTOVER = (
    't/dao/billing-meter-calls.t' =>
        'Mojo::UserAgent::start_p/get_p: the test pins the request Registry::Service::Stripe builds (headers, form, path); a Stripe *_async stand-in would replace the code under test',
    't/dao/payment-idempotency.t' =>
        'Mojo::UserAgent::start_p: pins the Idempotency-Key header, the form body and the decoded or croaked response, all built inside Service::Stripe; a Stripe *_async stand-in would skip them',
    't/stripe-live/helpers.t' =>
        'Mojo::UserAgent::start: a tripwire proving a live key sends no request at all; without it a failed guard would send a live-shaped key to the network',
    't/stripe-live/platform-account-header.t' =>
        'Mojo::UserAgent::start: the same live-key tripwire as helpers.t',
    't/controller/tenant-domains.t' =>
        'MockRenderService: a stand-in for the Render API, not Stripe; for perigrin to rule on',
    't/job/domain-verification.t' =>
        'MockRenderClient, MockMinion, MockApp: Render API and app stand-ins found when the guard widened; not examined or removed here; for perigrin to rule on',
    't/service/render-api.t' =>
        'MockUA, MockTx, MockResponse: Render API client tests over a fake UserAgent; found when the guard widened; not examined or removed here',
    't/controller/workflow-progress.t' =>
        'MockWorkflowController: found when the guard widened; not examined or removed here',
    't/controller/webhook-tenant-payment-finalization.t' =>
        'Test::MockObject log and app: found when the guard widened; not examined or removed here',
);

# What is left of a test's source to judge: no POD, no comment lines, no allowed stand-ins.
sub judged ($source) {
    $source =~ s/^=\w+.*?^=cut\b[^\n]*//gms;
    $source =~ s/^\s*#[^\n]*//gm;
    $source =~ s/$ALLOWED//g;
    return $source;
}

sub violations ($source) {
    my $text = judged($source);
    return map { $_->[0] } grep { $text =~ $_->[1] } @FORBIDDEN;
}

my @files = sort grep { /\.(?:t|pm)\z/ } map { $_->to_rel('.')->to_string } path('t')->list_tree->each;
cmp_ok scalar @files, '>', 100, 'the scan finds the test files';

my %found;
for my $file ( grep { $_ ne 't/unit/no-production-redefinitions.t' } @files ) {
    my @v = violations( path($file)->slurp );
    $found{$file} = \@v if @v;
}
for my $file ( sort keys %found ) {
    next if $LEFTOVER{$file};
    is_deeply $found{$file}, [], "$file: nothing redefines Registry:: or Mojo::UserAgent::, or defines a Mock class";
}
for my $file ( sort keys %LEFTOVER ) {
    ok $found{$file}, "$file: still listed for a reason (" . $LEFTOVER{$file} . ')'
        or diag 'it has no violation left: drop it from %LEFTOVER';
}

# The guard itself: every one of these must be seen, and the allowed stand-ins must not be.
my @seen = (
    'local *Registry::DAO::Message::_send_notifications = sub {};',
    '*Registry::Service::Stripe::retrieve_payment_intent = sub {};',
    'local *Registry::Service::Stripe::x_async = promised sub {}; local *Registry::DAO::Payment::refund = sub {};',
    'local *Mojo::UserAgent::start_p = sub {};',
    'no strict "refs"; *{"Registry::Foo::bar"} = sub {};',
    'no strict "refs"; *{ "Registry::Foo::bar" } = sub {};',
    'no strict "refs"; *{"${pkg}::bar"} = sub {};',
    'no strict "refs"; *{ $pkg . "::bar" } = sub {};',
    '*$glob = sub {};',
    "local *Registry::DAO::Message::send\n    = sub {};",
    "local *Registry::DAO::Message::send =\n    sub {};",
    'monkey_patch "Registry::DAO::Message", send => sub {};',
    'Sub::Install::install_sub({ code => sub {}, into => "Registry::DAO::Message", as => "send" });',
    'install_sub({ code => sub {}, into => "Registry::DAO::Message" });',
    "around 'Registry::DAO::Message::send' => sub {};",
    'before Registry::DAO::Message::send => sub {};',
    'after "Registry::DAO::Message::send" => sub {};',
    'Registry::DAO::Message->meta->add_method( send => sub {} );',
    'sub Registry::DAO::Message::send { 1 }',
    "package Registry::DAO::Message {\n}",
    "package MockRenderService;\n",
    'my $log = Test::MockObject->new;',
);
for my $bad (@seen) {
    ok scalar( violations($bad) ), "seen: " . ( $bad =~ s/\n/\\n/gr );
}
my @allowed = (
    'local *Registry::Service::Stripe::retrieve_payment_intent_async = promised sub {};',
    "local *Registry::Service::Stripe::cancel_payment_intent_async =\n    sub { Mojo::Promise->resolve(1) };",
    '*Registry::Service::Stripe::create_product_async = sub { };',
    '# local *Registry::DAO::Message::send = sub {};',
    'my $product = $a * Registry::PriceOps::RevenueShare::fraction( $x );',
    'is $x, Registry::DAO::Message->send( $db ), "a == compares";',
);
for my $ok (@allowed) {
    ok !violations($ok), "allowed: " . ( $ok =~ s/\n/\\n/gr );
}

done_testing;

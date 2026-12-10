#!/usr/bin/env perl
# ABOUTME: Guards the no-mocks rule: Registry's own code is never mocked; only third parties we cannot control (Stripe, Render
# ABOUTME: and their HTTP) may be faked, and the guard allows those by what they fake, not by file.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );

# perigrin's ruling, 2026-12-10: "Mocks are allowed for third parties we can't control." Stripe, the
# Render API and their HTTP may be faked; Registry's own code (controllers, the app, Minion, the logger,
# workflow objects, DAOs) never. Three kinds of stand-in are allowed, each by what it fakes, and each is
# removed from the text before anything is judged, so it exempts only itself:
#
# 1. A Registry::Service::Stripe method ending in _async (answers with a Mojo::Promise). Preferred for Stripe.
my $ALLOWED = qr/(?:local\s+)?\*\s*Registry::Service::Stripe::[a-z_]+_async\s*=/;

# 2. A stand-in for the Render API: a glob on Registry::Service::Render, or a class or glob whose
#    Mock* name says it is Render (MockRenderService, MockRenderClient).
my $RENDER = qr/(?:local\s+)?\*\s*\{?\s*["']?(?:Registry::Service::Render|Mock\w*Render\w*)::[\w:]+["']?\s*\}?\s*=(?![=~])
               |^\s*package\s+Mock\w*Render\w*/mx;

# 3. The HTTP boundary of the service layer: Mojo::UserAgent redefined, or MockUA/MockTx/MockResponse,
#    in a test of Registry::Service::Stripe or ::Render (it uses them, or lives in t/service or t/stripe-live).
#    It fakes Stripe's or Render's wire, and the code under test is the service that builds the request.
my $UA_STANDIN = qr/(?:local\s+)?\*\s*Mojo::UserAgent::\w+\s*=|^\s*package\s+Mock(?:UA|Tx|Response)\b/m;
sub tests_service_layer ( $text, $file ) {
    return $file =~ m{\At/(?:service|stripe-live)/}
        || $text =~ /\b(?:use|require|use_ok|require_ok)\b[^;\n]*Registry::Service::(?:Stripe|Render)\b|Registry::Service::(?:Stripe|Render)\s*->/;
}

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

# What is left of a test's source to judge: no POD, no comment lines, no allowed stand-ins.
sub judged ($source) {
    $source =~ s/^=\w+.*?^=cut\b[^\n]*//gms;
    $source =~ s/^\s*#[^\n]*//gm;
    $source =~ s/$ALLOWED//g;
    return $source;
}

sub violations ( $source, $file = '' ) {
    my $text = judged($source);
    $text =~ s/$RENDER//g;
    $text =~ s/$UA_STANDIN//g if tests_service_layer( $text, $file );
    return map { $_->[0] } grep { $text =~ $_->[1] } @FORBIDDEN;
}

my @files = sort grep { /\.(?:t|pm)\z/ } map { $_->to_rel('.')->to_string } path('t')->list_tree->each;
cmp_ok scalar @files, '>', 100, 'the scan finds the test files';

my %found;
for my $file ( grep { $_ ne 't/unit/no-production-redefinitions.t' } @files ) {
    my @v = violations( path($file)->slurp, $file );
    $found{$file} = \@v if @v;
}
for my $file ( sort keys %found ) {
    is_deeply $found{$file}, [], "$file: nothing mocks Registry's own code (only Stripe, Render and their HTTP may be faked)";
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
    "package MockMinion;\n sub add_task {}",
    "package MockApp;\n",
    "package MockWorkflowController {\n}",
    "package MockLog;\n",
    'local *Registry::Service::Renderer::verify = sub {};',
    'local *Mock::Minion::enqueue = sub {};',
    'my $log = Test::MockObject->new;',
);
for my $bad (@seen) {
    ok scalar( violations($bad) ), "seen: " . ( $bad =~ s/\n/\\n/gr );
}
# Mojo::UserAgent and MockUA fake the wire of Stripe or Render, so only a test of the service layer may.
my @seen_outside_service = (
    [ 'local *Mojo::UserAgent::start_p = sub {};',                                   't/controller/webhooks.t' ],
    [ "use Registry::Controller::Webhooks;\nlocal *Mojo::UserAgent::start = sub {};", 't/controller/webhooks.t' ],
    [ "package MockUA;\n",                                                           't/job/domain-verification.t' ],
    [ "# use Registry::Service::Stripe;\nlocal *Mojo::UserAgent::start = sub {};",    't/dao/commented-out.t' ],
);
for my $case (@seen_outside_service) {
    my ( $bad, $file ) = @$case;
    ok scalar( violations( $bad, $file ) ), "seen outside the service layer ($file): " . ( $bad =~ s/\n/\\n/gr );
}
my @allowed = (
    'local *Registry::Service::Stripe::retrieve_payment_intent_async = promised sub {};',
    "local *Registry::Service::Stripe::cancel_payment_intent_async =\n    sub { Mojo::Promise->resolve(1) };",
    '*Registry::Service::Stripe::create_product_async = sub { };',
    "package MockRenderService;\nsub verify_custom_domain {}",
    "local *MockRenderService::verify_custom_domain = sub {};",
    "no strict 'refs'; *{'MockRenderService::add_custom_domain'} = sub {};",
    "package MockRenderClient;\n",
    'local *Registry::Service::Render::verify_custom_domain = sub {};',
    '# local *Registry::DAO::Message::send = sub {};',
    'my $product = $a * Registry::PriceOps::RevenueShare::fraction( $x );',
    'is $x, Registry::DAO::Message->send( $db ), "a == compares";',
);
for my $ok (@allowed) {
    ok !violations($ok), "allowed: " . ( $ok =~ s/\n/\\n/gr );
}
my @allowed_in_service = (
    [ 'local *Mojo::UserAgent::start_p = sub {};',                                         't/service/render-api.t' ],
    [ 'local *Mojo::UserAgent::start = sub {};',                                           't/stripe-live/helpers.t' ],
    [ "use Registry::Service::Stripe;\nlocal *Mojo::UserAgent::get_p = sub {};",            't/dao/billing-meter-calls.t' ],
    [ "use_ok('Registry::Service::Render');\npackage MockUA;\npackage MockTx;\npackage MockResponse;", 't/other/render.t' ],
);
for my $case (@allowed_in_service) {
    my ( $ok, $file ) = @$case;
    ok !violations( $ok, $file ), "allowed in a service-layer test ($file): " . ( $ok =~ s/\n/\\n/gr );
}

done_testing;

#!/usr/bin/env perl
# ABOUTME: DEPLOYMENT.md must name the services, database and variables render.yaml declares.
# ABOUTME: render.yaml is authoritative; this stops the prose drifting from it again (01a20d27).

use 5.42.0;
use warnings;
use Test::More;
use YAML::XS qw( LoadFile );
use Path::Tiny qw( path );

my $render = LoadFile('render.yaml');
my $doc    = path('DEPLOYMENT.md')->slurp_utf8;

my %declared = map { $_->{key} => 1 }
    map { @{ $_->{envVars} // [] } } @{ $render->{envVarGroups} }, @{ $render->{services} };

# Services and database: every declared name appears in the doc.
for my $name ( ( map { $_->{name} } @{ $render->{services} }, @{ $render->{databases} } ) ) {
    like $doc, qr/`\Q$name\E`/, "DEPLOYMENT.md names `$name`";
}

# Every variable DEPLOYMENT.md lists as a bullet is one render.yaml declares
# (DB_URL and the rest arrive through its env var groups). Variables a deploy
# needs but render.yaml leaves out must be listed in %not_in_render, with why.
my %not_in_render = ();
my @listed = $doc =~ /^- `([A-Z][A-Z0-9_]+)`/mg;
ok scalar @listed, 'DEPLOYMENT.md lists variables';
for my $var (@listed) {
    ok $declared{$var} || $not_in_render{$var}, "`$var` is declared in render.yaml";
}

# Names render.yaml replaced or never had.
unlike $doc, qr/\b(?:REGISTRY_SECRET|STRIPE_PUBLIC_KEY)\b|registry-postgres/,
    'DEPLOYMENT.md has none of the stale names';

# The scheduler is deliberately not declared: the doc must not list it as a
# live service, and must say it is suspended.
ok !( grep { $_->{name} eq 'registry-scheduler' } @{ $render->{services} } ),
    'render.yaml declares no registry-scheduler';
like $doc, qr/registry-scheduler.{0,300}suspended/s, 'DEPLOYMENT.md says the scheduler is suspended';

# The bootstrap applies the admin email even when it warns about a different
# recorded Stripe account.
like $doc, qr/different Stripe account.{0,400}(?:admin|email).{0,200}(?:still|nonetheless|regardless)|(?:still|nonetheless|regardless).{0,300}different Stripe account/si,
    'DEPLOYMENT.md says the admin email is applied despite a differing Stripe account';

done_testing;

#!/usr/bin/env perl
# ABOUTME: Proves MCP is pinned at exactly 0.15 in cpanfile and cpanfile.snapshot.
# ABOUTME: Docker installs from cpanfile alone, so the pin must be exact there too.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File 'path';
use Mojolicious;

subtest 'MCP is pinned at 0.15 in the cpanfile and the snapshot' => sub {
    require MCP;
    is MCP->VERSION, '0.15';
    like path('cpanfile')->slurp, qr/^requires 'MCP', '== 0\.15';$/m;
    like path('cpanfile.snapshot')->slurp, qr/^  MCP-0\.15$/m;
};
subtest 'Mojolicious meets what MCP 0.15 requires' => sub {
    ok Mojolicious->VERSION >= 9.41;
};

done_testing;

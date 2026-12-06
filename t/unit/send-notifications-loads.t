#!/usr/bin/env perl
# ABOUTME: Guards that Registry::Job::SendNotifications compiles in a fresh process, with nothing else loaded first.
# ABOUTME: Other tests load JSON::PP and the DAO ahead of it, which hides an import the module itself forgot.
use 5.42.0;
use warnings;
use Test::More;

my $out = qx{$^X -Ilib -e 'require Registry::Job::SendNotifications; print "loaded\\n"' 2>&1};
is $out, "loaded\n", 'the module loads on its own' or diag $out;

done_testing;

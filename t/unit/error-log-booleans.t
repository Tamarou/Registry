#!/usr/bin/env perl
# ABOUTME: A core boolean in a logged error reaches the log line as JSON true, not "1".
# ABOUTME: Guards against JSON.pm's XS backend, which writes core booleans as numbers.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::JSON qw(decode_json);
use Registry::Utility::ErrorHandler;

my @warnings;
{
    local $SIG{__WARN__} = sub { push @warnings, @_ };
    Registry::Utility::ErrorHandler->new->log_error( { flag => ( 1 == 1 ), off => ( 1 == 0 ) }, {} );
}
is scalar @warnings, 1, 'one log line';
my ($json) = $warnings[0] =~ /^Registry Error: (\{.*\})/;
like $json, qr/"flag":true/,  'a core true is written as JSON true';
like $json, qr/"off":false/,  'a core false is written as JSON false';
ok decode_json($json)->{error}{flag}, 'and it reads back true';

done_testing;

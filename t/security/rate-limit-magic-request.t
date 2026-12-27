# ABOUTME: Tests that asking for a sign-in mail and typing its code use the tight auth rate limit (10/min).
# ABOUTME: Verifies that neither endpoint is left on the general 100/min limit, and that no sign-in path is exempt.

use 5.42.0;
use FindBin qw($Bin);
use lib "$Bin/../../lib", "$Bin/../lib", "lib", "t/lib";
use experimental qw(defer);
use Test::More import => [qw( done_testing is is_deeply subtest )];
defer { done_testing };

use Registry::Middleware::RateLimit;
use Test::Mojo;
use Test::Registry::DB;

my $tdb = Test::Registry::DB->new;
$ENV{DB_URL} = $tdb->uri;
delete $ENV{REGISTRY_RATE_LIMIT_DISABLED};

# /auth/magic/request issues a magic-link email and consumes a token-generation
# budget.  It must be limited at the AUTH_LIMIT (10/min), not the GENERAL_LIMIT
# (100/min), to prevent email bombing and account enumeration.

subtest '_limit_for_path returns AUTH_LIMIT for /auth/magic/request' => sub {
    my $rl = Registry::Middleware::RateLimit->new;

    my $limit = $rl->_limit_for_path('/auth/magic/request');
    is $limit, $Registry::Middleware::RateLimit::AUTH_LIMIT,
        '/auth/magic/request gets the AUTH_LIMIT (10), not the GENERAL_LIMIT (100)';
};

subtest 'typing a code is held to the sign-in limit' => sub {
    my $t   = Test::Mojo->new('Registry');
    my $max = $Registry::Middleware::RateLimit::AUTH_LIMIT;
    # Refused for its missing token, which is as good: it was let through to be judged.
    $t->post_ok( '/auth/magic/code' => form => { code => '123456' } )->status_is(403) for 1 .. $max;
    $t->post_ok( '/auth/magic/code' => form => { code => '123456' } )->status_is(429);
    $t->post_ok( '/auth/magic/%63ode' => form => { code => '123456' } )->status_is( 429, 'however it is spelt' );
};

subtest 'no sign-in path is exempt' => sub {
    is_deeply [ grep {m{\A/auth}} @Registry::Middleware::RateLimit::EXCLUDED_PREFIXES ], [], 'none under /auth';
};

subtest '_limit_for_path returns GENERAL_LIMIT for unrelated auth paths' => sub {
    my $rl = Registry::Middleware::RateLimit->new;

    # Other /auth/ paths that are not login, password, magic/request or passkey sign-in
    my $other_limit = $rl->_limit_for_path('/auth/register-passkey');
    is $other_limit, $Registry::Middleware::RateLimit::GENERAL_LIMIT,
        'non-auth-sensitive /auth/... paths still get GENERAL_LIMIT';
};

subtest '_limit_for_path still returns AUTH_LIMIT for existing auth patterns' => sub {
    my $rl = Registry::Middleware::RateLimit->new;

    is $rl->_limit_for_path('/login'),
        $Registry::Middleware::RateLimit::AUTH_LIMIT,
        '/login still gets AUTH_LIMIT after adding magic/request';

    is $rl->_limit_for_path('/auth/password'),
        $Registry::Middleware::RateLimit::AUTH_LIMIT,
        '/auth/password still gets AUTH_LIMIT after adding magic/request';
};

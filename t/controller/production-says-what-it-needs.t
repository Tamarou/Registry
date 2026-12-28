#!/usr/bin/env perl
# ABOUTME: In production the app states its effective configuration at boot, and names what is missing.
# ABOUTME: LOG_LEVEL was committed, never arrived, and nothing said so for hours -- #459.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use experimental 'signatures';
use Mojo::JSON qw(decode_json);
use Capture::Tiny qw(capture_stderr);
use Test::Registry::DB;
use Registry;

my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;

# The mail relay, which Email::Sender reads from these names itself.
my %RELAY = (
    EMAIL_SENDER_TRANSPORT               => 'SMTP',
    EMAIL_SENDER_TRANSPORT_HOST          => 'smtp.example.test',
    EMAIL_SENDER_TRANSPORT_SASL_USERNAME => 'relay-user-do-not-echo-me',
    EMAIL_SENDER_TRANSPORT_SASL_PASSWORD => 'relay-pass-do-not-echo-me',
);

# Boot an app and return the structured lines it wrote while starting up.
sub boot_lines ( %env ) {
    %env = ( SERVICE_TYPE => undef, %env );    # unset boots as the web service

    # Saved and restored by hand, not with `local`. `local $ENV{$_} = ... for ...`
    # is a statement-modifier loop, so each localisation unwinds at the end of
    # that statement and nothing persists into the call below -- which made the
    # first version of this file assert against the ambient environment instead
    # of the one it set up. The workstation exports a live STRIPE_SECRET_KEY, so
    # "absent" was not absent and the missing-configuration subtest passed for
    # the wrong reason.
    my %saved = map { $_ => $ENV{$_} } ( keys %env, 'MOJO_SECRET' );

    $ENV{MOJO_SECRET} = 'boot-config-test-secret';
    for my $key ( keys %env ) {
        if ( defined $env{$key} ) { $ENV{$key} = $env{$key} }
        else                      { delete $ENV{$key} }
    }

    my $buf = '';
    open my $fh, '>', \$buf or die "cannot open scalar handle: $!";

    # startup logs the configuration once to stderr before the handle can be
    # redirected; the call below logs it again into $buf, which is what is
    # checked. The startup copy is not dropped unseen: every line of it must be
    # a JSON log line, so an unexpected startup warning cannot vanish here.
    my $app;
    my $startup = capture_stderr { $app = Registry->new( mode => 'production' ) };
    my @odd = grep { /\S/ && !( eval { ref decode_json($_) eq 'HASH' } ) } split /\n/, $startup;
    is_deeply \@odd, [], 'startup wrote only JSON log lines to stderr' or diag join "\n", @odd;
    $app->log->handle($fh);
    $app->log->level('debug');
    $app->_log_effective_configuration;

    my $lines = [ grep { ref $_ eq 'HASH' }
                  map  { my $e = eval { decode_json($_) }; $e }
                  grep { /^\{/ } split /\n/, $buf ];

    for my $key ( keys %saved ) {
        if ( defined $saved{$key} ) { $ENV{$key} = $saved{$key} }
        else                        { delete $ENV{$key} }
    }

    return $lines;
}

subtest 'it states the configuration it is actually running with' => sub {
    my $lines = boot_lines(
        LOG_LEVEL             => 'debug',
        BASE_URL              => 'https://example.test',
        STRIPE_SECRET_KEY     => 'sk_test_boot',
        STRIPE_WEBHOOK_SECRET => 'whsec_boot',
        STRIPE_CONNECT_WEBHOOK_SECRET => 'whsec_connect_boot',
        %RELAY,
    );

    my ($config) = grep { ( $_->{message} // '' ) =~ /effective configuration/i } @$lines;
    ok $config, 'a boot line reports the effective configuration';

    like $config->{message}, qr/LOG_LEVEL=debug/,
        'naming the value actually in force, which is the whole point';
    like $config->{message}, qr{BASE_URL=https://example\.test}, 'and the base url';
};

subtest 'a secret is reported as present, never echoed' => sub {
    my $lines = boot_lines(
        LOG_LEVEL             => 'debug',
        BASE_URL              => 'https://example.test',
        STRIPE_SECRET_KEY     => 'sk_test_do_not_echo_me',
        STRIPE_WEBHOOK_SECRET => 'whsec_boot',
        STRIPE_CONNECT_WEBHOOK_SECRET => 'whsec_connect_boot',
        %RELAY,
    );

    my $all = join "\n", map { $_->{message} // '' } @$lines;

    unlike $all, qr/sk_test_do_not_echo_me/, 'the key itself is not in the log';
    like $all, qr/STRIPE_SECRET_KEY=set/, 'only that it is set';
    unlike $all, qr/relay-(?:user|pass)-do-not-echo-me/, 'nor are the mail credentials';
    like $all, qr/EMAIL_SENDER_TRANSPORT_HOST=smtp\.example\.test/, 'the mail host is named';
};

subtest 'what is missing is named, with what it costs' => sub {
    # The shape of #459: the variable is simply absent, the app boots fine, and
    # the behaviour it was for silently does not happen.
    my $lines = boot_lines(
        LOG_LEVEL             => undef,
        BASE_URL              => undef,
        STRIPE_SECRET_KEY     => undef,
        STRIPE_WEBHOOK_SECRET => undef,
        ( map { $_ => undef } keys %RELAY ),
    );

    my @errors = grep { ( $_->{level} // '' ) eq 'error' } @$lines;
    ok scalar @errors, 'absent configuration is an error, not a shrug';

    my $all = join "\n", map { $_->{message} // '' } @errors;

    # Each consequence is one I verified in the code rather than guessed.
    like $all, qr/STRIPE_SECRET_KEY.*priced payment is refused/is,
        'no Stripe key means every priced payment is refused';
    like $all, qr/STRIPE_WEBHOOK_SECRET.*(settle|webhook)/is,
        'no webhook secret means settlements never complete';
    like $all, qr/^\Q$_\E is not set in production:.*no email is delivered/m,
        "no $_ means no email is delivered" for sort keys %RELAY;
    unlike $all, qr/POSTMARK/, 'a relay we do not use is not asked for';
    like $all, qr/BASE_URL/, 'no base url is named too';
    like $all, qr/LOG_LEVEL/, 'and the one that started this';
};

subtest 'a fully configured production says nothing is missing' => sub {
    my $lines = boot_lines(
        LOG_LEVEL             => 'debug',
        BASE_URL              => 'https://example.test',
        STRIPE_SECRET_KEY     => 'sk_test_boot',
        STRIPE_WEBHOOK_SECRET => 'whsec_boot',
        STRIPE_CONNECT_WEBHOOK_SECRET => 'whsec_connect_boot',
        %RELAY,
    );

    my @errors = grep { ( $_->{level} // '' ) eq 'error' } @$lines;
    is scalar @errors, 0, 'nothing is reported absent when nothing is';
};

subtest 'production names the connect webhook secret' => sub {
    my $lines = boot_lines(
        LOG_LEVEL                     => 'debug',
        BASE_URL                      => 'https://example.test',
        STRIPE_SECRET_KEY             => 'sk_test_boot',
        STRIPE_WEBHOOK_SECRET         => 'whsec_boot',
        STRIPE_CONNECT_WEBHOOK_SECRET => undef,
        %RELAY,
    );

    my @errors = map { $_->{message} // '' } grep { ( $_->{level} // '' ) eq 'error' } @$lines;
    is scalar @errors, 1, 'one thing is missing';
    like $errors[0], qr/STRIPE_CONNECT_WEBHOOK_SECRET.*(settle|webhook)/is,
        'the connect secret, named with what it costs';
};

subtest 'production output never contains the connect secret value' => sub {
    my $lines = boot_lines(
        LOG_LEVEL                     => 'debug',
        BASE_URL                      => 'https://example.test',
        STRIPE_SECRET_KEY             => 'sk_test_boot',
        STRIPE_WEBHOOK_SECRET         => 'whsec_boot',
        STRIPE_CONNECT_WEBHOOK_SECRET => 'whsec_connect_do_not_echo_me',
        %RELAY,
    );

    my $all = join "\n", map { $_->{message} // '' } @$lines;
    unlike $all, qr/whsec_connect_do_not_echo_me/, 'the secret itself is not in the log';
    like $all, qr/STRIPE_CONNECT_WEBHOOK_SECRET=set/, 'only that it is set';
};

# The worker drains queued jobs: it answers no webhook and serves no request, so
# asking it for their settings was three false errors on every boot.
subtest 'the worker is asked only for what it uses' => sub {
    my %worker = (
        SERVICE_TYPE                  => 'worker',
        BASE_URL                      => 'https://example.test',
        STRIPE_SECRET_KEY             => 'sk_test_boot',
        STRIPE_WEBHOOK_SECRET         => undef,
        STRIPE_CONNECT_WEBHOOK_SECRET => undef,
        LOG_LEVEL                     => undef,
    );
    my $errors = sub ($lines) {
        [ map { $_->{message} // '' } grep { ( $_->{level} // '' ) eq 'error' } @$lines ];
    };

    my $lines = boot_lines( %worker, %RELAY );
    is_deeply $errors->($lines), [], 'configured as render.yaml has it, nothing is missing';
    my ($config) = grep { ( $_->{message} // '' ) =~ /effective configuration/ } @$lines;
    like $config->{message}, qr/STRIPE_SECRET_KEY=set/, 'it still states what it runs with';
    unlike $config->{message}, qr/WEBHOOK_SECRET|LOG_LEVEL/, 'and leaves out what it does not use';

    my $unmailed = $errors->( boot_lines( %worker, map { $_ => undef } keys %RELAY ) );
    is scalar @$unmailed, scalar keys %RELAY, 'the mail relay it sends through is still asked for';
};

subtest 'the web service is asked for all of it' => sub {
    my $all = join "\n", map { $_->{message} // '' }
        grep { ( $_->{level} // '' ) eq 'error' }
        @{ boot_lines(
            SERVICE_TYPE                  => 'web',
            STRIPE_WEBHOOK_SECRET         => undef,
            STRIPE_CONNECT_WEBHOOK_SECRET => undef,
            LOG_LEVEL                     => undef,
        ) };
    like $all, qr/^\Q$_\E is not set/m, "$_ is named"
        for qw( STRIPE_WEBHOOK_SECRET STRIPE_CONNECT_WEBHOOK_SECRET LOG_LEVEL );
};

done_testing;

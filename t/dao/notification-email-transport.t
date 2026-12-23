#!/usr/bin/env perl
# ABOUTME: Production's mail relay is configured by EMAIL_SENDER_TRANSPORT_* variables, which Email::Sender reads itself.
# ABOUTME: Pins the names render.yaml declares to the transport they build, and the modules SMTP auth loads late.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use YAML::XS qw(LoadFile);
use Email::Sender::Simple;

my %relay = (
    EMAIL_SENDER_TRANSPORT               => 'SMTP',
    EMAIL_SENDER_TRANSPORT_HOST          => 'smtp.example.test',
    EMAIL_SENDER_TRANSPORT_PORT          => '587',
    EMAIL_SENDER_TRANSPORT_SSL           => 'starttls',
    EMAIL_SENDER_TRANSPORT_SASL_USERNAME => 'relay-user',
    EMAIL_SENDER_TRANSPORT_SASL_PASSWORD => 'relay-pass',
);

subtest 'the variables build an authenticated SMTP transport' => sub {
    local %ENV = ( ( map { $_ => $ENV{$_} } grep { !/\AEMAIL_SENDER_TRANSPORT/ } keys %ENV ), %relay );
    my $transport = Email::Sender::Simple->transport_from_env;

    isa_ok $transport, 'Email::Sender::Transport::SMTP';
    is_deeply [ $transport->hosts ], ['smtp.example.test'], 'the relay host';
    is $transport->port,          587,          'the port';
    is $transport->ssl,           'starttls',   'the encryption';
    is $transport->sasl_username, 'relay-user', 'the username';
    is $transport->sasl_password, 'relay-pass', 'the password';
};

subtest 'render.yaml declares them on both services that send mail' => sub {
    my $render = LoadFile('render.yaml');
    for my $name (qw( registry-app registry-worker )) {
        my ($service) = grep { $_->{name} eq $name } $render->{services}->@*;
        my %declared = map { $_->{key} => $_ } grep { $_->{key} } $service->{envVars}->@*;
        for my $key ( sort keys %relay ) {
            ok $declared{$key}, "$name declares $key";
            ok exists $declared{$key}{sync} && !$declared{$key}{sync},
                "$name leaves the value of $key to the dashboard";
        }
    }
};

subtest 'SMTP auth can load its SASL modules' => sub {
    # Email::Sender::Transport::SMTP loads these only when it authenticates,
    # so a missing one surfaces as a failed send in production, not at startup.
    require_ok 'MIME::Base64';
    require_ok 'Authen::SASL';
};

done_testing();

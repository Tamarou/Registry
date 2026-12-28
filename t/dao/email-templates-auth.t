#!/usr/bin/env perl
# ABOUTME: Tests that auth-related email templates render correctly with
# ABOUTME: expected content for magic links, invitations, verification, and passkey notices.
use 5.42.0;
use warnings;
use utf8;

use Test::More;

use lib qw(lib t/lib);

use Registry::Email::Template;

my %test_vars = (
    tenant_name      => 'Dance Stars Academy',
    magic_link_url   => 'https://dance-stars.com/auth/magic/abc123',
    expires_in_hours => 24,
    inviter_name     => 'Jordan Smith',
    role             => 'staff',
    verification_url => 'https://dance-stars.com/auth/verify-email/xyz789',
    device_name      => 'MacBook Pro',
);

for my $template_name (qw(magic_link_login magic_link_invite email_verification passkey_registered passkey_removed)) {
    subtest "Template: $template_name" => sub {
        my $result = Registry::Email::Template->render($template_name, %test_vars);
        ok($result, "Rendered $template_name");
        ok($result->{html}, 'Has HTML output');
        ok($result->{text}, 'Has text output');
        like($result->{html}, qr/Dance Stars Academy/, 'HTML contains tenant name');
        like($result->{text}, qr/Dance Stars Academy/, 'Text contains tenant name');
    };
}

subtest 'magic_link_login contains sign-in link' => sub {
    my $result = Registry::Email::Template->render('magic_link_login', %test_vars);
    like($result->{html}, qr{auth/magic/abc123}, 'HTML contains magic link URL');
    like($result->{text}, qr{auth/magic/abc123}, 'Text contains magic link URL');
};

subtest 'magic_link_login has the code after the button, and what to do with it' => sub {
    my $mail = Registry::Email::Template->render('magic_link_login', %test_vars, sign_in_code => '012345');
    for my $part (qw( html text )) {
        like $mail->{$part}, qr/012345/, "$part: the code";
        like $mail->{$part}, qr/Never give this code to anyone\. We will never ask you for it by phone or message\./, "$part: keep it";
        my $read = $mail->{$part} =~ s{\A.*<body[^>]*>}{}sr =~ s/<[^>]+>//gr =~ s/\s+/ /gr;
        cmp_ok index( $read, '012345' ), '>', 150, "$part: below what a lock screen shows";
    }
    like $mail->{html}, qr{auth/magic/abc123".*Sign In</a>.*012345}s, 'below the button';
    like $mail->{html}, qr/font-size:32px[^>]*>012345</, 'and large';

    my $without = Registry::Email::Template->render('magic_link_login', %test_vars);
    unlike $without->{$_}, qr/\bcode\b/i, "$_: a mail with no code speaks of none" for qw( html text );
};

subtest 'a mail is no wider than a phone' => sub {
    like(Registry::Email::Template->render('magic_link_login', %test_vars)->{html}, qr/width="600"[^>]*width:100%;max-width:600px/, 'it shrinks to fit');
};

subtest 'magic_link_login counts its hours' => sub {
    for ( [ 1 => '1 hour' ], [ 2 => '2 hours' ], [ 24 => '24 hours' ] ) {
        my ( $hours, $says ) = @$_;
        my $mail = Registry::Email::Template->render('magic_link_login', %test_vars, expires_in_hours => $hours);
        like $mail->{$_}, qr/within $says\./, "$_: $says" for qw( html text );
    }
};

subtest 'magic_link_invite contains inviter and role' => sub {
    my $result = Registry::Email::Template->render('magic_link_invite', %test_vars);
    like($result->{html}, qr/Jordan Smith/, 'HTML contains inviter name');
    like($result->{html}, qr{as a <strong>staff</strong>}, 'HTML contains role');
};

done_testing();

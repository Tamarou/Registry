#!/usr/bin/env perl
# ABOUTME: Opening a sign-in link signs nobody in: the device that asked shows a code, and that code must be typed
# ABOUTME: where the link was opened. The page that asked says the same whether or not the address has an account.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Email::Sender::Simple;
use MIME::QuotedPrint qw(decode_qp);
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $tdb  = Test::Registry::DB->new;
my $dao  = $tdb->db;
my $db   = $dao->db;
my $user = Registry::DAO::User->create( $db, { username => 'code_user', name => 'Code User', email => 'code@example.test', user_type => 'parent' } );
Registry::DAO::Tenant->platform($db)->add_user( $db, $user, 0, 'parent' );

sub browser () {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub { $dao } );
    return $t;
}

# Asks for a link, as anyone may who knows the address. Gives the browser, the handle it polls with, and its code.
sub ask ( $email = $user->email ) {
    my $t = browser();
    $t->post_ok( '/auth/magic/request' => form => { email => $email } )->status_is(200);
    my $dom = $t->tx->res->dom;
    return ( $t, $dom->at('#poll-target')->attr('data-token-hash'), $dom->at('#sign-in-code') ? $dom->at('#sign-in-code')->text : undef );
}

# The path of the link in the last mail.
sub mailed_link () {
    my ($path) = decode_qp( ( Email::Sender::Simple->default_transport->deliveries )[-1]{email}->as_string ) =~ m{(/auth/magic/[A-Za-z0-9_-]+)};
    return $path;
}

sub wrong ($code) { sprintf '%04d', ( $code + 1 ) % 10_000 }
sub status_of ( $t, $hash ) { $t->get_ok("/auth/magic/poll/$hash")->status_is(200)->tx->res->json->{status} }
sub is_in ($t) { $t->get_ok('/auth/register-passkey')->tx->res->code == 200 }

subtest 'opening the link signs in nobody else' => sub {
    my ( $asker, $hash, $code ) = ask();
    like $code, qr/\A\d{4}\z/, 'the page that asked shows a code';
    my $link = mailed_link();
    browser()->$_($link)->status_is(200) for qw( get_ok head_ok get_ok );

    is status_of( $asker, $hash ), 'pending', 'an opened link is still pending';
    $asker->post_ok("/auth/magic/poll/$hash/complete")->status_is(200)->content_like(qr/not been approved/);
    ok !is_in($asker), 'and the browser that asked is not in';
    my ($row) = Registry::DAO::MagicLinkToken->find_by_hash( $db, $hash );
    is $row->verified_at, undef, 'opening wrote nothing';
};

subtest 'the code, typed where the link is, signs in the browser that asked' => sub {
    my ( $asker, $hash, $code ) = ask();
    my ( $link, $phone ) = ( mailed_link(), browser() );
    $phone->get_ok($link)->element_exists('input[name=code]')->content_unlike( qr/\b$code\b/, 'the link does not give the code away' );
    for my $typed ( wrong($code), '', 'abcd', "\x{ff11}\x{ff12}\x{ff13}\x{ff14}", "$code$code", substr( $code, 0, 3 ) ) {
        $phone->post_ok( "$link/approve" => form => { code => $typed } )->status_is(422)->content_like(qr/does not match/);
        is status_of( $asker, $hash ), 'pending', 'which approves nothing';
    }
    $phone->post_ok( "$link/approve" => form => { code => " $code " } )->status_is(200)->content_like(qr/other device/);
    ok !is_in($phone), 'the device with the mail is not signed in by it';
    is status_of( $asker, $hash ), 'verified', 'the browser that asked may go on';
    $asker->post_ok("/auth/magic/poll/$hash/complete")->status_is(302);
    ok is_in($asker), 'and is in';
    my $second = browser();
    $second->post_ok("/auth/magic/poll/$hash/complete");
    ok !is_in($second), 'once';
};

subtest 'signing in where the link was opened lets no other browser in' => sub {
    my ( $asker, $hash ) = ask();
    my ( $link, $owner ) = ( mailed_link(), browser() );
    $owner->get_ok($link)->status_is(200);
    $owner->post_ok("$link/complete")->status_is(302);
    ok is_in($owner), 'the owner is in';
    is status_of( $asker, $hash ), 'consumed', 'the asker learns that the link is spent';
    $asker->post_ok("/auth/magic/poll/$hash/complete");
    ok !is_in($asker), 'and is not in';
};

subtest 'a code is good for its own request only' => sub {
    my ( undef, undef, $first ) = ask();
    my $link = mailed_link();
    my ( undef, $hash, $second );
    # Two requests in ten thousand share a code.
    do { ( undef, $hash, $second ) = ask() } while $second eq $first;
    browser()->post_ok( "$link/approve" => form => { code => $second } )->status_is(422);
};

subtest 'an approval is refused once the link or the account is not good' => sub {
    my ( undef, undef, $code ) = ask();
    my $link = mailed_link();
    browser()->post_ok( '/auth/magic/no-such-token/approve' => form => { code => $code } )->content_like(qr/invalid/);
    $user->update( $db, { deactivated_at => \'now()' } );
    browser()->post_ok( "$link/approve" => form => { code => $code } )->content_like(qr/no longer active/);
    $user->update( $db, { deactivated_at => undef } );
    $db->query(q{UPDATE magic_link_tokens SET expires_at = now() - interval '1 minute' WHERE verified_at IS NULL});
    browser()->post_ok( "$link/approve" => form => { code => $code } )->content_like(qr/expired/);
};

subtest 'an address with no account is answered as any other' => sub {
    my sub shape ($t) { my $body = $t->tx->res->body; $body =~ s/\b[0-9a-f]{40,}\b/HEX/g; $body =~ s/\b\d{4}\b/CODE/g; $body =~ s/\w{8}-\w{4}-\w{4}-\w{4}-\w{12}/ID/g; return $body }
    my ( $real, $hash )             = ask();
    my $real_page                   = shape($real);
    my ( $none, $decoy, $code )     = ask('nobody@example.test');
    is shape($none), $real_page, 'the page is the same';
    like $code,  qr/\A\d{4}\z/, 'with a code';
    like $decoy, qr/\A[0-9a-f]{64}\z/, 'and something to poll with';
    is status_of( $none, $decoy ), status_of( $real, $hash ), 'which stays pending as the other does';

    my %said;
    for ( [ real => $real, $hash ], [ none => $none, $decoy ] ) {
        my ( $which, $t, $handle ) = @$_;
        $t->post_ok("/auth/magic/poll/$handle/complete");
        $said{$which} = join ' ', $t->tx->res->code, $t->tx->res->dom->at('main')->all_text;
    }
    is $said{none}, $said{real}, 'and so is the answer to a completion nobody approved';

    $user->update( $db, { deactivated_at => \'now()' } );
    my ($closed) = ask();
    is shape($closed), $real_page, 'a closed account looks the same';
    $real->post_ok("/auth/magic/poll/$hash/complete");
    is join( ' ', $real->tx->res->code, $real->tx->res->dom->at('main')->all_text ), $said{none}, 'also when it closes afterwards';
    $user->update( $db, { deactivated_at => undef } );
};

# A page is compiled the first time it is shown, with the values it was given then. So each of these is the first
# thing that its application shows: right after a restart, someone may have the page open already.
subtest 'the pages of a link work first thing after a restart' => sub {
    my ( undef, undef, $code ) = ask();
    my $link = mailed_link();
    browser()->post_ok( "$link/approve" => form => { code => $code } )->status_is(200)->content_like(qr/other device is signing in/);
    my $owner = browser();
    $owner->post_ok("$link/complete")->status_is(302);
    $owner->get_ok($link)->status_is(200)->content_like(qr/already signed in/);
};

subtest 'only a link that somebody asked for has a place for the code' => sub {
    for my $purpose (qw( login invite )) {
        my ( undef, $plaintext ) = Registry::DAO::MagicLinkToken->generate( $db, { user_id => $user->id, purpose => $purpose } );
        my $t = browser();
        $t->get_ok("/auth/magic/$plaintext")->status_is(200)->element_exists('form[action$="/complete"]');
        is $t->tx->res->dom->find('input[name=code]')->size, ( $purpose eq 'login' ? 1 : 0 ), $purpose;
        $t->content_unlike(qr/did not ask/) if $purpose eq 'invite';
    }
};

subtest 'the page that asked waits as long as the link lasts' => sub {
    for my $email ( $user->email, 'nobody@example.test' ) {
        my ($t) = ask($email);
        is $t->tx->res->dom->at('#poll-target')->attr('data-wait-minutes'), 60, $email;
    }
    $db->query(q{UPDATE registry.tenants SET magic_link_expiry_hours = NULL WHERE slug = 'registry'});
    my ($t) = ask();
    is $t->tx->res->dom->at('#poll-target')->attr('data-wait-minutes'), 60, 'the default hour, when the tenant has none';
};

done_testing;

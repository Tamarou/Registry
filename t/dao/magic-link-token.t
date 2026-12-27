#!/usr/bin/env perl
# ABOUTME: Unit tests for MagicLinkToken DAO — creation, hash verification,
# ABOUTME: consumption, expiry enforcement, and single-use semantics.
use 5.42.0;
use warnings;
use utf8;

use Test::More;
use Test::Exception;

use lib qw(lib t/lib);
use Test::Registry::DB;

use Registry::DAO::MagicLinkToken;
use Registry::DAO::User;

my $t  = Test::Registry::DB->new;
my $db = $t->db;

my $user = Registry::DAO::User->create($db, {
    username => 'magic_link_test_user',
    email    => 'magic@example.com',
    name     => 'Magic Link Tester',
});

subtest 'Generate a magic link token' => sub {
    my ($token_obj, $plaintext) = Registry::DAO::MagicLinkToken->generate($db, {
        user_id => $user->id,
        purpose => 'login',
    });

    ok($token_obj, 'Token object created');
    ok($plaintext, 'Plaintext token returned');
    ok(length($plaintext) > 20, 'Plaintext has sufficient length');
    is($token_obj->user_id, $user->id, 'Correct user_id');
    is($token_obj->purpose, 'login', 'Correct purpose');
    ok(!$token_obj->consumed_at, 'Not yet consumed');
    ok($token_obj->expires_at, 'Has expiry timestamp');

    # Plaintext should NOT be stored — only the hash
    isnt($token_obj->token_hash, $plaintext, 'Stored hash differs from plaintext');
};

subtest 'Find by plaintext token (hash lookup)' => sub {
    my ($token_obj, $plaintext) = Registry::DAO::MagicLinkToken->generate($db, {
        user_id => $user->id,
        purpose => 'invite',
    });

    my $found = Registry::DAO::MagicLinkToken->find_by_plaintext($db, $plaintext);
    ok($found, 'Found token by plaintext hash lookup');
    is($found->id, $token_obj->id, 'Correct token found');
    is($found->purpose, 'invite', 'Correct purpose');
};

subtest 'Consume a token (single-use)' => sub {
    my ($token_obj, $plaintext) = Registry::DAO::MagicLinkToken->generate($db, {
        user_id => $user->id,
        purpose => 'login',
    });

    my $consumed = $token_obj->consume($db);
    ok($consumed->consumed_at, 'consumed_at set after consumption');

    # Attempting to consume again should fail
    dies_ok { $consumed->consume($db) } 'Cannot consume token twice';
};

subtest 'Expired token rejected' => sub {
    my ($token_obj, $plaintext) = Registry::DAO::MagicLinkToken->generate($db, {
        user_id    => $user->id,
        purpose    => 'login',
        expires_in => -1,  # already expired (negative hours)
    });

    ok($token_obj->is_expired, 'Token reports as expired');
    dies_ok { $token_obj->consume($db) } 'Cannot consume expired token';
};

subtest 'Valid token not expired' => sub {
    my ($token_obj, $plaintext) = Registry::DAO::MagicLinkToken->generate($db, {
        user_id => $user->id,
        purpose => 'login',
    });

    ok(!$token_obj->is_expired, 'Fresh token is not expired');
};

subtest 'Purpose constraint enforced' => sub {
    dies_ok {
        Registry::DAO::MagicLinkToken->generate($db, {
            user_id => $user->id,
            purpose => 'invalid_purpose',
        });
    } 'Invalid purpose rejected by database constraint';
};

subtest 'try_code() counts a try before anything else' => sub {
    my ($token) = Registry::DAO::MagicLinkToken->generate($db, { user_id => $user->id, purpose => 'login' });
    my $tries = sub { $db->db->select('magic_link_tokens', 'code_tries', { id => $token->id })->hash->{code_tries} };
    is $tries->(), 0, 'none at first';
    for my $n (1 .. 5) {
        is(Registry::DAO::MagicLinkToken->try_code($db, $token->token_hash)->id, $token->id, "try $n is let through");
        is $tries->(), $n, 'and counted';
    }
    is(Registry::DAO::MagicLinkToken->try_code($db, $token->token_hash), undef, 'the sixth is not');
    is $tries->(), 5, 'nor counted';
    lives_ok { $token->consume($db) } 'the link still works';
};

subtest 'ten wrong codes a day for one account, over all its mails' => sub {
    my $guessed = Registry::DAO::User->create($db, { username => 'guessed_user', email => 'guessed@example.com', name => 'Guessed' });
    my $mail  = sub ($who = $guessed) { (Registry::DAO::MagicLinkToken->generate_for_mail($db, { user_id => $who->id, expires_in => 1 }))[0] };
    my $try   = sub ($token) { Registry::DAO::MagicLinkToken->try_code($db, $token->token_hash) };
    my $later = sub ($hours) { $db->db->query(q{UPDATE magic_link_tokens SET created_at = created_at - interval '1 hour' * $1, expires_at = expires_at - interval '1 hour' * $1 WHERE user_id = $2}, $hours, $guessed->id) };

    for (1 .. 12) {
        my $right = $try->($mail->()) or last;
        $right->consume($db, code_was_right => 1);
        $later->(2);
    }
    is $db->db->query('SELECT count(*) FROM magic_link_tokens WHERE user_id = ? AND consumed_at IS NOT NULL', $guessed->id)->array->[0], 12, 'a right code is not counted';

    my @mails = map { $mail->() } 1 .. 4;
    ok $try->($mails[0]), "wrong code $_ of the first mail" for 1 .. 4;
    ok $try->($mails[1]), "wrong code $_ of the second" for 1 .. 5;
    ok $try->($mails[2]), 'the tenth, of the third';
    is $try->($_), undef, 'no mail has a try left' for @mails;
    ok $try->($mail->(Registry::DAO::User->create($db, { username => 'other_user', email => 'other@example.com', name => 'Other' }))), 'another account does';
    lives_ok { $mails[3]->consume($db) } 'a link still works';
    is $try->($mails[2]), undef, 'and gives no tries back';

    # The first try can have been made as late as its mail was good, which is what the day is counted from.
    $later->(24);
    is $try->($mail->()), undef, 'a day after the mails were sent';
    $later->(1.1);
    ok $try->($mail->()), 'and a day after they ended';
};

subtest 'try_code() is for a login that can still be used' => sub {
    my $make = sub ($more) { (Registry::DAO::MagicLinkToken->generate($db, { user_id => $user->id, purpose => 'login', %$more }))[0] };
    my $used = $make->({});
    $used->consume($db);
    my %none = (used => $used, expired => $make->({ expires_in => -1 }), map { $_ => $make->({ purpose => $_ }) } qw( invite verify_email recovery ));
    is(Registry::DAO::MagicLinkToken->try_code($db, $none{$_}->token_hash), undef, $_) for sort keys %none;
    is(Registry::DAO::MagicLinkToken->try_code($db, $_), undef, 'a hash of no token') for '', 'f' x 64;
};

subtest 'generate_for_mail() makes five an hour' => sub {
    my $busy = Registry::DAO::User->create($db, { username => 'busy_user', email => 'busy@example.com', name => 'Busy' });
    my $ask  = sub { Registry::DAO::MagicLinkToken->generate_for_mail($db, { user_id => $busy->id, expires_in => 2 }) };
    # What is no sign-in mail does not count.
    Registry::DAO::MagicLinkToken->generate($db, { user_id => $busy->id, purpose => $_ }) for qw( invite verify_email recovery );
    for (1 .. 5) {
        my ($token, $plaintext) = $ask->();
        is $token->purpose, 'login', 'a login';
        is(Registry::DAO::MagicLinkToken->find_by_plaintext($db, $plaintext)->id, $token->id, 'with its link');
    }
    is_deeply [ $ask->() ], [], 'and no sixth';
};

subtest 'Cascade delete with user' => sub {
    my $temp_user = Registry::DAO::User->create($db, {
        username => 'temp_magic_user',
        email    => 'tempmagic@example.com',
        name     => 'Temp User',
    });

    my ($token_obj, $plaintext) = Registry::DAO::MagicLinkToken->generate($db, {
        user_id => $temp_user->id,
        purpose => 'login',
    });

    # Delete profile first (FK constraint), then the user (cascades to magic_link_tokens)
    $db->db->delete('user_profiles', { user_id => $temp_user->id });
    $db->db->delete('users', { id => $temp_user->id });

    my $orphan = Registry::DAO::MagicLinkToken->find_by_plaintext($db, $plaintext);
    ok(!$orphan, 'Token cascade-deleted with user');
};

done_testing();

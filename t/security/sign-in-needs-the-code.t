#!/usr/bin/env perl
# ABOUTME: The code in a sign-in mail signs in the browser that asked for the mail, and no other: once, within five tries,
# ABOUTME: counted in the database. Nothing that a browser is given says whether the address has an account.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }
use 5.42.0;
use warnings;
use utf8;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::DB;
use Test::Registry::Mojo;
use Digest::SHA qw(hmac_sha256);
use Email::Sender::Simple;
use MIME::Base64 qw(decode_base64);
use MIME::QuotedPrint qw(decode_qp);
use Mojo::JSON qw(decode_json encode_json);
use Registry::Controller::Auth;
use Registry::DAO;
use Registry::DAO::MagicLinkToken;
use Registry::DAO::Tenant;
use Registry::DAO::User;

my $tdb = Test::Registry::DB->new;
my $dao = $tdb->db;
my $db  = $dao->db;
$ENV{DB_URL} = $tdb->uri;

# An account of its own for each subtest: an account gets only so many mails an hour.
my $made = 0;
my sub account ( $role = 'parent' ) {
    my $name = 'code_user_' . ++$made;
    my $user = Registry::DAO::User->create( $db, { username => $name, name => 'Code User', email => "$name\@example.test", user_type => 'parent' } );
    Registry::DAO::Tenant->platform($db)->add_user( $db, $user, 0, $role ) if $role;
    return $user;
}

sub browser () {
    my $t = Test::Registry::Mojo->new('Registry');
    $t->app->helper( dao => sub ( $c, $schema = undef ) { $dao } );
    return $t;
}
my sub mails () { return Email::Sender::Simple->default_transport->deliveries }

# The mail sent last: its link's path, its code, and the whole of it.
my sub last_mail () {
    my $email  = ( mails() )[-1]{email};
    my $body   = decode_qp( $email->as_string );
    my ($link) = $body =~ m{(/auth/magic/[A-Za-z0-9_-]+)};
    my ($code) = $body =~ /^\s*(\d{6})\s*$/m;
    return { link => $link, code => $code, body => $body, email => $email };
}

# Asks for a mail, as anyone may who knows the address.
my sub ask ( $email, $t = browser() ) {
    $t->post_ok( '/auth/magic/request' => form => { email => $email } )->status_is(200);
    return $t;
}
my sub type_in ( $t, $code ) { return $t->post_ok( '/auth/magic/code' => form => { code => $code } ) }
my sub wrong ( $code, $by = 1 ) { return sprintf '%06d', ( $code + $by ) % 1_000_000 }
my sub is_in ($t) { return $t->get_ok('/auth/register-passkey')->tx->res->code == 200 }

# The hash of the token made last for an account.
my sub hash_for ($user) { return $db->query( 'SELECT token_hash FROM magic_link_tokens WHERE user_id = ? ORDER BY created_at DESC LIMIT 1', $user->id )->array->[0] }

# Clears the way for one more mail to an account, as an hour does.
my sub an_hour_later () { $db->query(q{UPDATE magic_link_tokens SET created_at = created_at - interval '61 minutes'}) }

my sub a_day_later () { $db->query(q{UPDATE magic_link_tokens SET created_at = created_at - interval '26 hours', expires_at = expires_at - interval '26 hours'}) }

# What a browser can read of its own session: the cookie is signed, not encrypted.
my sub session_of ($t) {
    my ($cookie) = grep { $_->name eq 'mojolicious' } $t->ua->cookie_jar->all->@*;
    my $value = $cookie->value =~ s/--[0-9a-f]+\z//r =~ y/-/=/r;
    return decode_json( decode_base64($value) );
}

subtest 'the code of the mail signs in the browser that asked' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $mail  = last_mail();
    like $mail->{code}, qr/\A\d{6}\z/, 'the mail has a code of six digits';
    $asker->element_exists( 'form[method=post][action="/auth/magic/code"] input#code[name=code][inputmode=numeric][autocomplete="one-time-code"][required]', 'the page has a box for it' )
      ->text_is( 'label[for=code]', 'Code from the mail' )
      ->text_like( 'form[action="/auth/magic/code"] button[type=submit]', qr/\ASign in\z/ )
      ->content_unlike( qr/$mail->{code}/, 'and does not hold it' );
    ok !is_in($asker), 'nobody is in yet';
    type_in( $asker, $mail->{code} )->status_is(302);
    ok is_in($asker), 'the browser that asked is in';
};

subtest 'spaces and dashes in the code are accepted' => sub {
    my $user = account();
    for my $between ( ' ', '-', " \x{2013} ", "\x{a0}" ) {
        my $asker = ask( $user->email );
        type_in( $asker, ' ' . last_mail()->{code} =~ s/\A(...)/$1$between/r . ' ' )->status_is(302);
        ok is_in($asker), 'in';
    }
};

subtest 'opening the link changes nothing' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $mail  = last_mail();
    my $row   = sub { $db->select( 'magic_link_tokens', '*', { user_id => $user->id } )->hash };
    my $before = $row->();
    my $other  = browser();
    $other->$_( $mail->{link} )->status_is(200) for qw( get_ok head_ok get_ok );
    is_deeply $row->(), $before, 'it wrote nothing';
    ok !is_in($_), 'and nobody is in' for $asker, $other;
    $other->get_ok( $mail->{link} )->content_unlike( qr/$mail->{code}/, 'its page does not give the code away' );
    is_deeply $other->tx->res->dom->find('main form')->map( attr => 'action' )->to_array, ["$mail->{link}/complete"], 'and has the one button';
    $other->element_exists_not('main input:not([type=hidden])');
    type_in( $asker, $mail->{code} )->status_is(302);
};

subtest 'the ways of the code on the page are gone' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $link  = last_mail()->{link};
    $asker->content_unlike( qr/\b[0-9a-f]{64}\b/, 'the page holds no handle' )->element_exists_not('main script');
    my $hash = hash_for($user);
    browser()->post_ok("$link/approve")->status_is(404);
    browser()->get_ok("/auth/magic/poll/$hash")->status_is(404);
    browser()->post_ok("/auth/magic/poll/$hash/complete")->status_is(404);
};

subtest 'the code works only in the browser that asked' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $code  = last_mail()->{code};
    my $never = browser();
    type_in( $never, $code )->status_is( 422, 'a browser that never asked' );
    ok !is_in($never), 'is not in';
    my $asked_for_another = ask( account()->email );
    type_in( $asked_for_another, $code )->status_is( 422, 'nor one that asked for another account' );
    ok !is_in($asked_for_another), 'is in';
    type_in( $asker, $code )->status_is( 302, 'the one that asked is' );
};

subtest 'five wrong codes end the code, and the link still works' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $mail  = last_mail();
    type_in( $asker, wrong( $mail->{code}, $_ ) )->status_is( 422, "wrong code $_" )->text_like( '#code-error', qr/did not work/ ) for 1 .. 5;
    type_in( $asker, $mail->{code} )->status_is( 422, 'the right one is refused after them' );
    ok !is_in($asker), 'and nobody is in';
    my $owner = browser();
    $owner->get_ok( $mail->{link} )->status_is(200);
    $owner->post_ok("$mail->{link}/complete")->status_is(302);
    ok is_in($owner), 'the link signs in';

    $asker = ask( $user->email );
    $mail  = last_mail();
    type_in( $asker, wrong( $mail->{code}, $_ ) ) for 1 .. 4;
    type_in( $asker, $mail->{code} )->status_is( 302, 'after four, the right one is taken, and a new request starts at none' );
};

subtest 'what cannot be a code is not counted' => sub {
    my $asker = ask( account()->email );
    my $code  = last_mail()->{code};
    for my $typed ( '', 'abcdef', substr( $code, 0, 5 ), "${code}0", $code =~ tr/0-9/\x{ff10}-\x{ff19}/r, "$code\0", '9' x 5000 ) {
        type_in( $asker, $typed )->status_is(422)->text_like( '#code-error', qr/6 digits/ );
    }
    type_in( $asker, $code )->status_is(302);
};

# The count that a browser holds could be put back with an old cookie, so none is kept there.
subtest 'an old cookie gives no tries back' => sub {
    my $asker = ask( account()->email );
    my $code  = last_mail()->{code};
    my ($old) = map { $_->name . '=' . $_->value } grep { $_->name eq 'mojolicious' } $asker->ua->cookie_jar->all->@*;
    my $token = $asker->tx->res->dom->at('form[action="/auth/magic/code"] input[name=csrf_token]')->attr('value');
    my sub replay ($typed) {
        # Its own application each time, as another process of the server is.
        my $t = Test::Mojo->new('Registry');
        $t->app->helper( dao => sub ( $c, $schema = undef ) { $dao } );
        return $t->post_ok( '/auth/magic/code' => { Cookie => $old } => form => { code => $typed, csrf_token => $token } );
    }
    replay( wrong( $code, $_ ) )->status_is(422) for 1 .. 5;
    replay($code)->status_is( 422, 'the right code after five wrong ones' );
};

# Runs $code in $n processes at the same time, each with a database handle of its own, and with what $each gives
# for it. Gives how many said yes.
my sub at_once ( $n, @subs ) {
    my ( $code, $each ) = reverse @subs;
    pipe my $gate, my $open or die $!;
    my @pids;
    for my $i ( 1 .. $n ) {
        my @given = $each ? $each->() : ();
        my $pid = fork // die "Cannot fork: $!";
        if ( !$pid ) {
            close $open;
            my $yes = eval {
                my $own = Registry::DAO->new( url => $tdb->uri )->db;
                $own->query('SELECT 1');
                sysread $gate, my $byte, 1;    # returns when the parent closes the gate
                $code->( $own, @given );
            };
            warn $@ if $@;
            require POSIX;
            POSIX::_exit( $yes ? 1 : 0 );
        }
        push @pids, $pid;
    }
    select undef, undef, undef, 1;
    close $gate;
    close $open;
    return scalar grep { waitpid $_, 0; $? >> 8 } @pids;
}

subtest 'tries at the same time cannot be more than five' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $code  = last_mail()->{code};
    my $hash  = hash_for($user);
    is at_once( 12, sub ($own) { Registry::DAO::MagicLinkToken->try_code( $own, $hash ) } ), 5, 'five of twelve are let through';
    type_in( $asker, $code )->status_is( 422, 'the code is spent by them' );

    my $busy  = account();
    my @mails = map { ( Registry::DAO::MagicLinkToken->generate_for_mail( $db, { user_id => $busy->id } ) )[0]->token_hash } 1 .. 4;
    my $next  = 0;
    is at_once( 16, sub { $mails[ $next++ % 4 ] }, sub ( $own, $mail ) { Registry::DAO::MagicLinkToken->try_code( $own, $mail ) } ), 10, 'and ten over all the mails of an account';
};

subtest 'after ten wrong codes in a day only the link signs in' => sub {
    my $user  = account();
    my $asker = browser();
    for ( 1 .. 2 ) {
        ask( $user->email, $asker );
        type_in( $asker, wrong( last_mail()->{code}, $_ ) )->status_is(422) for 1 .. 5;
    }
    my $eleventh = $asker->tx->res->dom->at('main')->all_text;
    ask( $user->email, $asker );
    my $mail = last_mail();
    type_in( $asker, $mail->{code} )->status_is( 422, 'the right code of a new mail is refused' );
    is $asker->tx->res->dom->at('main')->all_text, $eleventh, 'and the page does not say why';
    ok !is_in($asker), 'nobody is in';
    $asker->post_ok("$mail->{link}/complete")->status_is( 302, 'the link of the same mail works' );
    ok is_in($asker), 'and signs in';

    a_day_later();
    $asker = ask( $user->email );
    type_in( $asker, last_mail()->{code} )->status_is( 302, 'a day later the code works again' );
};

subtest 'whoever types the right code each time is never held up' => sub {
    my $user = account();
    for ( 1 .. 12 ) {
        my $asker = ask( $user->email );
        type_in( $asker, last_mail()->{code} )->status_is(302);
        an_hour_later();
    }
};

subtest 'every page with the box says that the link in the mail works too' => sub {
    my $asker = ask( account()->email );
    my sub says_so ($when) { like $asker->tx->res->dom->at('main')->all_text, qr/Sign In button in the mail.{1,40}works too/s, $when }
    says_so('after asking');
    type_in( $asker, 'x' );
    says_so('after what is no code');
    type_in( $asker, wrong( last_mail()->{code} ) );
    says_so('after a wrong code');
};

subtest 'a code is good once, and using either spends both' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $mail  = last_mail();
    type_in( $asker, $mail->{code} )->status_is(302);
    my $late = browser();
    $late->get_ok( $mail->{link} )->content_like( qr/already been used/, 'the code spends the link' );
    $late->post_ok("$mail->{link}/complete")->status_is(200);
    ok !is_in($late), 'which signs nobody in';

    $asker = ask( $user->email );
    $mail  = last_mail();
    my $owner = browser();
    $owner->get_ok( $mail->{link} );
    $owner->post_ok("$mail->{link}/complete")->status_is(302);
    type_in( $asker, $mail->{code} )->status_is( 422, 'the link spends the code' );
    ok !is_in($asker), 'which signs nobody in';

    my $old = ask( $user->email );
    $mail = last_mail();
    type_in( $old, $mail->{code} )->status_is(302);
    is session_of($old)->{sign_in_request}, undef, 'and the request leaves the session';
    is( Registry::DAO::MagicLinkToken->try_code( $db, hash_for($user) ), undef, 'nor can it be tried again' );
};

subtest 'a code is good for its own request only' => sub {
    my $user  = account();
    my $first = ask( $user->email );
    my $code  = last_mail()->{code};
    my $second = ask( $user->email );
    type_in( $second, $code )->status_is( 422, 'the code of an earlier mail, in the browser that asked again' );
    type_in( $first,  $code )->status_is( 302, 'which is good where it was asked for' );
};

subtest 'the code of the last mail sent here works, whatever was asked for since' => sub {
    my $user  = account();
    my $asker = browser();
    ask( $user->email, $asker ) for 1 .. 5;
    my $code = last_mail()->{code};
    my $sent = mails();
    ask( $user->email, $asker ) for 6 .. 7;
    is scalar( mails() ), $sent, 'the sixth and the seventh request send no mail';
    type_in( $asker, wrong($code) )->status_is(422);
    ask( $user->email, $asker );
    type_in( $asker, $code )->status_is( 302, 'the code of the fifth works' );
    ok is_in($asker), 'and signs in';

    my $asked = account();
    my $owner = ask( $asked->email );
    $code = last_mail()->{code};
    ask( $asked->email ) for 1 .. 5;    # each in a browser of its own, by a stranger
    isnt last_mail()->{code}, $code, 'mails that a stranger asked for came later';
    ask( $asked->email, $owner );
    type_in( $owner, $code )->status_is( 302, 'the one the owner asked for works on, also after asking in vain' );
};

subtest 'a mail that could not be sent does not end the code of the one before' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    my $code  = last_mail()->{code};
    my @warned;
    {
        no warnings qw( redefine once );
        local *Email::Sender::Transport::Test::delivery_failure = sub { Email::Sender::Failure->new('No route to the mail server') };
        local $SIG{__WARN__} = sub { push @warned, @_ };
        ask( $user->email, $asker );
    }
    like "@warned", qr/No route to the mail server/, 'the second mail did not go';
    type_in( $asker, $code )->status_is(302);
};

# Whoever has an account of their own could otherwise learn of any address whether it has one: by whether their own code
# still works after they asked for that address.
subtest 'the own code tells nothing about another address' => sub {
    my $own = account();
    for my $other ( account()->email, 'nobody@example.test' ) {
        my $t = ask( $own->email );
        my $code = last_mail()->{code};
        ask( $other, $t );
        type_in( $t, $code )->status_is( 422, "after asking for $other" );
    }
};

subtest 'the address in other capitals or with spaces is the same address' => sub {
    my $user = account();
    for my $typed ( uc $user->email, ' ' . $user->email . ' ' ) {
        my $sent  = mails();
        my $asker = ask($typed);
        is scalar( mails() ), $sent + 1, "a mail goes for '$typed'";
        is_deeply last_mail()->{email}->get_header('To') =~ /([^<>\s]+\@[^<>\s]+)/ ? $1 : undef, $user->email, 'to the address of the account';
        type_in( $asker, last_mail()->{code} )->status_is(302);
        ok is_in($asker), 'and its code signs in';
    }

    $user = account();
    my $asker = browser();
    ask( $user->email, $asker ) for 1 .. 5;
    my $code = last_mail()->{code};
    ask( ' ' . ucfirst $user->email, $asker );
    type_in( $asker, $code )->status_is( 302, 'asked for once more in other capitals, with no mail left, the last code works on' );
};

subtest 'two accounts that differ only in capitals are kept apart' => sub {
    my ( $one, $two ) = ( account(), account() );
    $db->update( 'user_profiles', { email => ucfirst $one->email }, { user_id => $two->id } );
    for my $case ( [ $one, $one->email ], [ $two, ucfirst $one->email ] ) {
        my ( $user, $typed ) = @$case;
        my $asker = ask($typed);
        type_in( $asker, last_mail()->{code} )->status_is(302);
        is session_of($asker)->{user_id}, $user->id, "$typed signs in its own";
    }
    my $sent = mails();
    my @warned;
    { local $SIG{__WARN__} = sub { push @warned, @_ }; ask( uc $one->email ) }
    is scalar( mails() ), $sent, 'a third way to write it sends nothing';
    like "@warned", qr/2 accounts/, 'and is logged';
};

subtest 'a code ends with its link' => sub {
    my $user  = account();
    my $asker = ask( $user->email );
    $db->query( q{UPDATE magic_link_tokens SET expires_at = now() - interval '1 second' WHERE user_id = ?}, $user->id );
    type_in( $asker, last_mail()->{code} )->status_is(422);
    ok !is_in($asker);
};

subtest 'a link that lasts longer than a session can be answered as long' => sub {
    $db->query(q{UPDATE registry.tenants SET magic_link_expiry_hours = 5 WHERE slug = 'registry'});
    for my $email ( account()->email, 'nobody@example.test' ) {
        my $asker = ask($email);
        cmp_ok session_of($asker)->{expires} - time, '>', 4.9 * 3600, 'the session waits for the code';
        type_in( $asker, '000000' );
        cmp_ok session_of($asker)->{expires} - time, '>', 4.9 * 3600, 'also after a wrong one';
    }
    my $asker = ask( account()->email );
    type_in( $asker, last_mail()->{code} )->status_is(302);
    cmp_ok session_of($asker)->{expires} - time, '<=', 3600, 'and once signed in, no longer than any';
    $db->query(q{UPDATE registry.tenants SET magic_link_expiry_hours = 1 WHERE slug = 'registry'});
};

subtest 'a code is refused for an account that may not sign in here' => sub {
    my $closed = account();
    my $asker  = ask( $closed->email );
    my $code   = last_mail()->{code};
    $closed->update( $db, { deactivated_at => \'now()' } );
    type_in( $asker, $code )->status_is(200)->content_like( qr/no longer active/, 'who has the code is told, as with the link' );
    ok !is_in($asker);

    my $mails = mails();
    ask( $closed->email );
    is scalar( mails() ), $mails, 'a closed account gets no mail';

    my $stranger = account(undef);
    $asker = ask( $stranger->email );
    type_in( $asker, last_mail()->{code} )->status_is(200)->content_like(qr/does not have access here/);
    ok !is_in($asker);
};

subtest 'a request belongs to its tenant' => sub {
    my $host = { Host => 'codehouse.localhost' };
    Registry::DAO::Tenant->provision( $db, { name => 'Code House', slug => 'codehouse', users => [] } );
    my $asker = Test::Registry::Mojo->new('Registry');
    my $user  = account();
    $asker->get_ok('/auth/login');
    $asker->post_ok( '/auth/magic/request' => form => { email => $user->email } )->status_is(200);
    my $code = last_mail()->{code};
    # The same cookie, taken to another tenant's address.
    $asker->post_ok( '/auth/magic/code' => $host => form => { code => $code } )->status_is(422);
    is $db->query( 'SELECT code_tries FROM registry.magic_link_tokens WHERE user_id = ?', $user->id )->array->[0], 0, 'which does not reach the request';
    $asker->post_ok( '/auth/magic/code' => form => { code => $code } )->status_is( 302, 'and is good where it was asked for' );
};

subtest 'the code is written nowhere but in the mail' => sub {
    my $user  = account();
    my $asker = browser();
    my $log   = $asker->app->log->capture('trace');
    ask( $user->email, $asker );
    my $mail = last_mail();
    my $slip = wrong( $mail->{code} );
    type_in( $asker, $slip )->status_is(422);
    type_in( $asker, $mail->{code} )->status_is(302);
    my @kept = map { $_->{row} } $db->query( q{SELECT to_jsonb(n)::text AS row FROM notifications n WHERE n.user_id = $1
        UNION ALL SELECT to_jsonb(t)::text FROM magic_link_tokens t WHERE t.user_id = $1}, $user->id )->hashes->@*;
    is scalar @kept, 2, 'there is a row of the mail and one of its link';
    like "$log", qr/Magic link email sent/, 'and a log, at its finest level';
    for my $code ( $mail->{code}, $slip ) {
        unlike $_, qr/(?<![0-9])$code(?![0-9])/, 'no row holds it' for @kept;
        unlike "$log", qr/(?<![0-9])$code(?![0-9])/, 'nor does the log';
        unlike $mail->{email}->get_header('Subject'), qr/$code/, 'nor the subject';
    }
};

# What stands between a stranger who knows the hash of a request and its code is the app's secret alone.
subtest 'a code cannot be made without the secret of the app' => sub {
    my ( @hashes, @codes, $app );
    for ( 1 .. 3 ) {
        my $user = account();
        $app = ask( $user->email )->app;
        push @codes,  last_mail()->{code};
        push @hashes, $db->select( 'magic_link_tokens', 'token_hash', { user_id => $user->id } )->hash->{token_hash};
    }
    my sub made_with ($secret) { return [ map { sprintf '%06d', unpack( 'N', hmac_sha256( "code-in-sign-in-mail:$_", $secret ) ) % 1_000_000 } @hashes ] }
    is_deeply made_with( $app->secrets->[0] ), \@codes, 'this is how the codes are made';
    isnt "@{ made_with($_) }", "@codes", 'and not so with ' . ( $_ || 'an empty secret' ) for '', 'another secret';
};

subtest 'the codes are any number of six digits' => sub {
    my $app = browser()->app;
    $app->secrets( ['the same for every run of this test'] );
    my $auth  = Registry::Controller::Auth->new( app => $app );
    my @codes = map { $auth->_sign_in_code($_) } 1 .. 5000;
    is scalar( grep { !/\A[0-9]{6}\z/ } @codes ), 0, 'six digits each, also those that begin with 0';
    my ( %seen, @begins );
    $seen{$_}++, $begins[ substr $_, 0, 2 ]++ for @codes;
    cmp_ok scalar( keys %seen ), '>', 4950, 'hardly one comes twice';
    is scalar( grep { ( $begins[$_] // 0 ) < 20 } 0 .. 99 ), 0, 'and no part of the numbers is left out';
};

subtest 'five mails an hour for one account' => sub {
    my $user   = account();
    my $before = mails();
    my @pages;
    for my $n ( 1 .. 6 ) {
        my $t = ask( $user->email );
        push @pages, $t->tx->res->dom->at('main')->all_text;
        is scalar( mails() ) - $before, ( $n < 5 ? $n : 5 ), "after $n";
    }
    is $pages[5], $pages[0], 'the page says the same';
    ask( account()->email );
    is scalar( mails() ) - $before, 6, 'another account still gets its own';
    an_hour_later();
    ask( $user->email );
    is scalar( mails() ) - $before, 7, 'and so does this one, an hour later';

    my $busy = account();
    is at_once( 9, sub ($own) { Registry::DAO::MagicLinkToken->generate_for_mail( $own, { user_id => $busy->id } ) } ), 5, 'also when they are asked for at the same time';
};

# All that a browser is given, with what is random in every answer taken out.
my sub answer_of ($t) {
    my $res     = $t->tx->res;
    my $body    = $res->body =~ s/\b[0-9a-f]{40,}(?:-[0-9a-f]+)?\b/HEX/gr;
    my %headers = $res->headers->to_hash->%*;
    delete $headers{Date};
    $headers{'Set-Cookie'} &&= $headers{'Set-Cookie'} =~ s/=[^;]+/=.../r =~ s/expires=[^;]+/expires=.../r;
    my $session = session_of($t);
    return { code => $res->code, body => $body, headers => \%headers, session => { map { $_ => length $session->{$_} } keys %$session } };
}

# What anybody may do who knows an address, and all that they are given on the way: the answers, and in which of them the
# request in the session is another one than before, or one that was there already.
my sub all_said_to ( $address, $has_mail ) {
    my $t = browser();
    my ( @said, %request_at );
    my sub note_answer {
        my $request = session_of($t)->{sign_in_request} // 'none';
        push @said, { answer_of($t)->%*, request_from => $request_at{$request} //= scalar @said };
    }
    # Seven requests are two more than there are mails, and three wrong codes to each more than all that are taken in a day.
    for my $n ( 1 .. 7 ) {
        ask( $address, $t );
        note_answer();
        my $code = $has_mail ? last_mail()->{code} : '123456';
        type_in( $t, $_ ), note_answer() for wrong( $code, 1 ), wrong( $code, 2 ), wrong( $code, 3 ), 'x';
    }
    ask( $_, $t ), note_answer() for 'someone.else@example.test', $address, $address;
    return \@said;
}

subtest 'an address that cannot sign in here is answered as any other' => sub {
    my @alike = ( account(), account() );
    $db->update( 'user_profiles', { email => ucfirst $alike[0]->email }, { user_id => $alike[1]->id } );
    my %address = ( real => account()->email, capitals => uc( account()->email ), no_capitals => 'NOBODY.HERE@example.test', alike => uc( $alike[0]->email ), none => 'nobody@example.test', closed => account()->email, roleless => account(undef)->email, empty => '' );
    Registry::DAO::User->find( $db, { email => $address{closed} } )->update( $db, { deactivated_at => \'now()' } );
    my $before = mails();
    # Two accounts that only capitals keep apart are logged, and nobody but the log is told.
    local $SIG{__WARN__} = sub { warn @_ unless $_[0] =~ /2 accounts/ };
    my %said   = map { $_ => all_said_to( $address{$_}, !!m/real|roleless|\Acapitals/ ) } sort keys %address;
    is mails() - $before, 15, 'three of them had their five mails';
    is_deeply $said{$_}, $said{real}, $_ for grep { $_ ne 'real' } sort keys %said;
    cmp_ok $said{real}[0]{session}{sign_in_request}, '>', 64, 'the session holds a request';
    my @from = map { $_->{request_from} } $said{real}->@*;
    is_deeply [ @from[ map { $_ * 5 } 0 .. 6 ], @from[ 35 .. 37 ] ], [ map( { $_ * 5 } 0 .. 6 ), 35 .. 37 ], 'another one after each asking, also when no mail goes';
};

subtest 'the session gives the hash of the request to nobody' => sub {
    my $user = account();
    my $t    = ask( $user->email );
    unlike encode_json( session_of($t) ), qr/@{[ hash_for($user) ]}/;
};

subtest 'the page of an account just made has no box' => sub {
    my $t = browser();
    $t->get_ok('/auth/magic-link-sent')->status_is(200)->element_exists_not('main input');
    unlike $t->tx->res->dom->at('main')->all_text, qr/\bcode\b/i, 'and speaks of none';
    ask( account()->email, $t );
    $t->get_ok('/auth/magic-link-sent')->element_exists_not( 'main input', 'nor after another mail was asked for' );
};

# A page is compiled the first time it is shown, with the values it was given then. So each of these is the first
# thing that its application shows: right after a restart, someone may have the page open already.
subtest 'the pages work first thing after a restart' => sub {
    my $user = account();
    ask( $user->email );
    my $link  = last_mail()->{link};
    my $owner = browser();
    $owner->post_ok("$link/complete")->status_is(302);
    $owner->get_ok($link)->status_is(200)->content_like(qr/already signed in/);
    my $t = browser();
    type_in( $t, '123456' )->status_is(422)->element_exists('#code[aria-invalid=true][aria-describedby=code-error]');
};

done_testing;

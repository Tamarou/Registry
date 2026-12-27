# ABOUTME: DAO for magic link tokens used in passwordless login, invitations,
# ABOUTME: and email verification. Tokens are single-use with expiry enforcement; the tries of a sign-in mail's code are counted here.
use 5.42.0;
use Object::Pad;

class Registry::DAO::MagicLinkToken :isa(Registry::DAO::Object) {
    use Carp qw(croak);
    use Scalar::Util qw(blessed);
    use Crypt::URandom qw(urandom);
    use MIME::Base64 qw(encode_base64url);
    use Digest::SHA qw(sha256_hex);
    use DateTime;
    use DateTime::Format::Pg;

    field $id :param :reader;
    field $user_id :param :reader;
    field $token_hash :param :reader;
    field $purpose :param :reader;
    field $expires_at :param :reader;
    field $consumed_at :param :reader = undef;
    field $created_at :param :reader = undef;

    use constant { CODE_TRIES => 5, WRONG_CODES_A_DAY => 10, MAILS_AN_HOUR => 5 };

    sub table { 'magic_link_tokens' }

    # Generate a new token, returning ($token_object, $plaintext_token).
    # The plaintext is shown to the user exactly once (in the email link).
    sub generate ($class, $db, $args) {
        $db = $db->db if $db isa Registry::DAO;

        my $raw_bytes  = urandom(32);
        my $plaintext  = encode_base64url($raw_bytes);
        my $hash       = sha256_hex($plaintext);
        # Hours. One, not twenty-four (#450): a magic link is a live credential
        # and the place it sits for as long as it is valid is a mailbox. The same
        # default lives on tenants.magic_link_expiry_hours (which
        # Controller::Auth passes in, per tenant) and on Tenant's field;
        # t/dao/magic-link-expiry-default.t asserts the three agree.
        my $expires_in = $args->{expires_in} // 1;

        my $token = $class->create($db, {
            user_id    => $args->{user_id},
            token_hash => $hash,
            purpose    => $args->{purpose},
            expires_at => \["now() + interval '1 hour' * ?", $expires_in],
        });

        return ($token, $plaintext);
    }

    # A login token for a sign-in mail that somebody asked for, as generate gives
    # one, or nothing when the account has had its mails for this hour: anyone who
    # knows an address may ask, and each mail is five more tries at a code. The
    # account's row is held meanwhile, so requests that come together are counted
    # one after the other.
    sub generate_for_mail ($class, $db, $args) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->begin;
        $db->query( 'SELECT 1 FROM users WHERE id = ? FOR NO KEY UPDATE', $args->{user_id} );
        return if $db->query( <<~'SQL', $args->{user_id} )->array->[0] >= MAILS_AN_HOUR;
            SELECT count(*) FROM magic_link_tokens
             WHERE user_id = ? AND purpose = 'login' AND created_at > now() - interval '1 hour'
            SQL
        my @made = $class->generate( $db, { %$args, purpose => 'login' } );
        $tx->commit;
        return @made;
    }

    # Counts one try of the code that belongs to the token with this hash, and gives
    # the token, or nothing when its code cannot be used any more, or its account has
    # had its wrong codes for the day. Counted before anybody looks whether the code
    # is right, and with the account's row held as in generate_for_mail, so that tries
    # that come together, or to several processes, are never more than either number.
    #
    # Every try counts as wrong until consume is told that it was right. When a try
    # was made is not kept, only that it was made before its token ended, so the day
    # is counted from there: a little longer than one, never shorter.
    sub try_code ($class, $db, $hash) {
        $db = $db->db if $db isa Registry::DAO;
        my $tx = $db->begin;
        $db->query( 'SELECT 1 FROM users WHERE id = (SELECT user_id FROM magic_link_tokens WHERE token_hash = ?) FOR NO KEY UPDATE', $hash );
        my $row = $db->query( <<~'SQL', $hash, CODE_TRIES, WRONG_CODES_A_DAY )->hash;
            UPDATE magic_link_tokens t SET code_tries = code_tries + 1
             WHERE token_hash = ? AND code_tries < ? AND purpose = 'login'
               AND consumed_at IS NULL AND expires_at > now()
               AND (SELECT sum(code_tries) FROM magic_link_tokens
                     WHERE user_id = t.user_id AND expires_at > now() - interval '24 hours') < ?
            RETURNING *
            SQL
        $tx->commit;
        return $row ? $class->new(%$row) : undef;
    }

    # Look up a token by its plaintext value (hashes it first).
    sub find_by_plaintext ($class, $db, $plaintext) {
        my $hash = sha256_hex($plaintext);
        return $class->find($db, { token_hash => $hash });
    }

    method is_expired () {
        return 1 unless $expires_at;
        my $exp = DateTime::Format::Pg->parse_timestamptz($expires_at);
        return $exp < DateTime->now(time_zone => 'UTC');
    }

    # code_was_right: it is spent by its code, whose try (try_code) was not a wrong one.
    method consume ($db, %how) {
        croak "Token already consumed" if $consumed_at;
        croak "Token has expired"      if $self->is_expired;

        $db = $db->db if $db isa Registry::DAO;

        # Atomic conditional UPDATE prevents double-consumption under concurrency
        my $result = $db->update(
            $self->table,
            { consumed_at => \'now()', $how{code_was_right} ? ( code_tries => \'code_tries - 1' ) : () },
            { id => $id, consumed_at => undef },
            { returning => '*' }
        )->expand->hash;

        croak "Token already consumed" unless $result;

        return blessed($self)->new($result->%*);
    }
}

1;

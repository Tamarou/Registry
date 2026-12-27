# ABOUTME: DAO for magic link tokens used in passwordless login, invitations,
# ABOUTME: and email verification. Tokens are single-use with expiry enforcement.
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
    field $verified_at :param :reader = undef;
    field $created_at :param :reader = undef;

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

    # Look up a token by its plaintext value (hashes it first).
    sub find_by_plaintext ($class, $db, $plaintext) {
        my $hash = sha256_hex($plaintext);
        return $class->find($db, { token_hash => $hash });
    }

    # Look up a token directly by its stored hash (used by poll endpoints).
    sub find_by_hash ($class, $db, $hash) {
        $db = $db->db if $db isa Registry::DAO;
        return $class->find($db, { token_hash => $hash });
    }

    method is_expired () {
        return 1 unless $expires_at;
        my $exp = DateTime::Format::Pg->parse_timestamptz($expires_at);
        return $exp < DateTime->now(time_zone => 'UTC');
    }

    # Approves the sign-in for the browser that asked for the link. Only the code
    # which that browser shows, typed where the link was opened, may lead here:
    # opening the link proves nothing about who asked for it.
    method verify ($db) {
        # Fast-path checks (not authoritative -- the atomic UPDATE is the real guard)
        croak "Token already verified" if $verified_at;
        croak "Token has expired"      if $self->is_expired;

        $db = $db->db if $db isa Registry::DAO;

        my $result = $db->update(
            $self->table,
            { verified_at => \'now()' },
            { id => $id, verified_at => undef },
            { returning => '*' }
        )->expand->hash;

        croak "Token already verified" unless $result;

        return blessed($self)->new($result->%*);
    }

    # `opened` says that who spends the token holds the link itself, which is the
    # proof. Without it a login needs the approval of verify().
    method consume ($db, %how) {
        croak "Token already consumed" if $consumed_at;
        croak "Token has expired"      if $self->is_expired;

        # invite and verify_email tokens bypass this check.
        if ( !$how{opened} && ( $purpose eq 'login' || $purpose eq 'recovery' ) ) {
            croak "Token not yet verified" unless $verified_at;
        }

        $db = $db->db if $db isa Registry::DAO;

        # Atomic conditional UPDATE prevents double-consumption under concurrency
        my $result = $db->update(
            $self->table,
            { consumed_at => \'now()' },
            { id => $id, consumed_at => undef },
            { returning => '*' }
        )->expand->hash;

        croak "Token already consumed" unless $result;

        return blessed($self)->new($result->%*);
    }
}

1;

# ABOUTME: Auth controller handling magic link login, email verification,
# ABOUTME: WebAuthn passkey flows, API key management, and logout for passwordless authentication.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Controller::Auth :isa(Registry::Controller) {
    use Registry::DAO::User;
    use Registry::DAO::MagicLinkToken;
    use Registry::DAO::ApiKey;
    use Registry::DAO::Tenant;
    use Registry::DAO::Notification;
    use Registry::DAO::Passkey;
    use Registry::Auth::WebAuthn;
    use Registry::Auth::WebAuthn::Challenge;
    use Registry::Utility::ReturnTo;
    use MIME::Base64 qw(decode_base64url);
    use Crypt::URandom qw(urandom);
    use Digest::SHA qw(hmac_sha256);
    use Mojo::Util qw(secure_compare trim);

    method login {
        # Where to come back to after signing in: a same-host path or nothing, held
        # in this browser's session and tied to this tenant, so a link opened on
        # another studio's host never lands here. A later visit replaces it.
        my $return_to = Registry::Utility::ReturnTo::safe( $self->param('return_to') );
        if ( defined $return_to ) {
            $self->session( return_to => $return_to, return_to_tenant => $self->tenant );
        }
        else {
            delete $self->session->@{qw(return_to return_to_tenant)};
        }
        $self->render(template => 'auth/login');
    }

    # GET /auth/magic-link-sent — confirmation page shown after account creation
    # sends a magic login link. Accessible without authentication.
    method magic_link_sent {
        $self->render(template => 'auth/magic-link-sent');
    }

    # Where a completed sign-in lands: the stored return_to once, checked again
    # because the session cookie is data the browser holds, else the home for
    # the person's role in this tenant.
    method _landing () {
        my ( $path, $tenant ) = delete $self->session->@{qw(return_to return_to_tenant)};
        my $returned = defined $tenant && $tenant eq $self->tenant ? Registry::Utility::ReturnTo::safe($path) : undef;
        return $returned // $self->_home;
    }

    # The URL of the session's person's home in this tenant (home_url), or / with
    # none. Asked for them explicitly: at sign-in nobody is stashed yet, and the
    # stash would make this an anonymous requester's question. The role is the
    # membership's, not the global user_type (ADR 005, ruling 4), so the
    # platform's own operators land as any tenant's would.
    method _home () {
        my $user_id = $self->session('user_id') // return '/';
        my $role = Registry::DAO::Tenant->role_in( $self->dao('registry')->db, $self->tenant, $user_id ) // return '/';
        return $self->home_url( { user => { id => $user_id }, role => $role, tenant => $self->tenant } );
    }

    # A link opened after it was used. Only a browser that holds a session is
    # told it is signed in; any other is told the link is spent, not that it
    # is in.
    method _used_link () {
        if ( $self->session('user_id') ) {
            $self->stash( already_signed_in => 1, home => $self->_home );
            return $self->render( template => 'auth/magic-link-confirm' );
        }
        $self->stash( error => 'This link has already been used. Request a new one to sign in.' );
        return $self->render( template => 'auth/magic-link-error' );
    }

    # Is this account still allowed to sign in?
    #
    # Every login path calls this before establishing a session. There are three
    # of them -- a magic link by plaintext, the same by hash, and a passkey -- and
    # a guard on fewer than all three is not a guard. The passkey path is the easy
    # one to miss: it is a complete authentication mechanism that never touches a
    # magic link.
    #
    # Not a substitute for the check in the before_dispatch hook, which covers
    # cookies and API keys already issued. This one exists so a deactivated person
    # is TOLD, rather than appearing to sign in and then finding every page
    # anonymous.
    #
    # Returns why the account may not sign in here, or nothing when it may. An
    # account with no role in this tenant has nowhere to land and nothing it may
    # see, so it is refused as a deactivated one is.
    method _login_refusal ($db, $user_id) {
        my $user = Registry::DAO::User->find( $db, { id => $user_id } );
        return 'This account is no longer active. Please contact your administrator.'
            unless $user && $user->is_active;
        return 'This account does not have access here. Please contact your administrator.'
            unless defined Registry::DAO::Tenant->role_in( $self->dao('registry')->db, $self->tenant, $user_id );
        return;
    }

    # The four digits that the browser which asked for a link shows, and that must
    # be typed where the link is opened. Made from what that browser polls with, so
    # nothing is stored, and with the app's secret, so the link does not give it
    # away. The fixed word keeps this apart from what else the secret signs.
    method _sign_in_code ($hash) {
        return sprintf '%04d', unpack( 'N', hmac_sha256( "sign-in-code:$hash", $self->app->secrets->[0] ) ) % 10_000;
    }

    method request_magic_link {
        my $email = $self->param('email') // '';

        # The same page whether or not the address has an account, with a code and
        # something to poll with: a page without them would say it has none. This
        # one belongs to no link, so it stays pending for ever.
        my $hash = unpack 'H*', urandom(32);

        # Per tenant, falling back to the same hour the column and
        # MagicLinkToken default to (#450). The page waits as long as this.
        my $tenant = Registry::DAO::Tenant->find( $self->dao->db, { slug => $self->tenant } );
        my $expiry = ( $tenant && $tenant->magic_link_expiry_hours ) // 1;
        if ($email) {
            try {
                my $dao  = $self->dao;
                my $db   = $dao->db;
                my $user = Registry::DAO::User->find($db, { email => $email });

                # A deactivated account gets no link. Silently, and the same
                # confirmation page renders either way -- saying "that account is
                # closed" here would tell an unauthenticated caller which addresses
                # exist, which is the enumeration this method already avoids.
                undef $user if $user && !$user->is_active;

                if ($user) {
                    my ($token, $plaintext) =
                        Registry::DAO::MagicLinkToken->generate($db, {
                            user_id    => $user->id,
                            purpose    => 'login',
                            expires_in => $expiry,
                        });

                    # Build the full magic link URL from the current request base
                    my $base_url = $self->req->url->base->to_string;
                    $base_url =~ s{/$}{};
                    my $magic_link_url = "$base_url/auth/magic/$plaintext";

                    # Determine tenant name for the email subject and greeting
                    my $tenant_name = $tenant ? $tenant->name : 'Registry';

                    my $notification = Registry::DAO::Notification->create($db, {
                        user_id  => $user->id,
                        type     => 'magic_link_login',
                        channel  => 'email',
                        subject  => "Sign in to $tenant_name",
                        message  => "Magic link login for $email",
                        metadata => {
                            tenant_name      => $tenant_name,
                            magic_link_url   => $magic_link_url,
                            expires_in_hours => $expiry,
                        },
                    });
                    $notification->send($db);
                    $self->app->log->info("Magic link email sent to $email");
                    $hash = $token->token_hash;
                }
            }
            catch ($e) {
                $self->app->log->warn("Error during magic link request: $e");
            }
        }

        $self->stash( token_hash => $hash, code => $self->_sign_in_code($hash), wait_minutes => $expiry * 60 );
        $self->render(template => 'auth/magic-link-sent');
    }

    # The token of the link in the address, when it can still sign its person in.
    # Otherwise nothing, and the page that says why has been rendered.
    method _usable_token ($db) {
        my $token = Registry::DAO::MagicLinkToken->find_by_plaintext( $db, $self->param('token') // '' );
        if ( $token && $token->consumed_at ) {
            $self->_used_link;
            return;
        }

        # Told plainly, unlike the request step: whoever holds the link has proved
        # that they control the address, so there is nothing left to give away. A
        # link already in an inbox stops working the moment its account does.
        my $error = !$token            ? 'This link is invalid.'
                  : $token->is_expired ? 'This link has expired. Please request a new one.'
                  :                      $self->_login_refusal( $db, $token->user_id );
        return $token unless $error;

        $self->stash( error => $error );
        $self->render( template => 'auth/magic-link-error' );
        return;
    }

    # GET /auth/magic/:token -- the link in the mail. It changes nothing: mail
    # scanners open links, and so do people who did not ask for one. The page has
    # two forms, one to sign in here and one for the code of another device.
    method verify_magic_link {
        my $token = $self->_usable_token( $self->dao->db ) // return;
        $self->_ask_to_confirm($token);
    }

    # Only a login was asked for on some device, which shows the code. An invite
    # or a verification comes from us.
    method _ask_to_confirm ( $token, %more ) {
        $self->render(
            template   => 'auth/magic-link-confirm',
            plaintext  => $self->param('token'),
            takes_code => $token->purpose eq 'login',
            %more,
        );
    }

    # POST /auth/magic/:token/approve -- lets the browser that asked for the link
    # go on, by the code it shows. Tries are not counted: whoever gets here holds
    # the link, and could sign in with it.
    method approve_magic_link {
        my $db    = $self->dao->db;
        my $token = $self->_usable_token($db) // return;

        unless ( secure_compare( trim( $self->param('code') // '' ), $self->_sign_in_code( $token->token_hash ) ) ) {
            return $self->_ask_to_confirm( $token,
                code_error => 'That code does not match. Check the other device, and type the 4 digits it shows.',
                status     => 422,
            );
        }

        try {
            $token->verify($db) unless $token->verified_at;
        }
        catch ($e) {
            # Pressed twice: the first press approved it.
            die $e unless $e =~ /already verified/;
        }
        $self->render( template => 'auth/magic-link-confirm', approved => 1 );
    }

    # Signs this browser in as the token's person and sends them on.
    method _sign_in_with ($token) {
        $self->session(
            user_id          => $token->user_id,
            tenant_schema    => $self->tenant,
            authenticated_at => time(),
        );

        if ( $token->purpose eq 'invite' ) {
            $self->_landing;    # an invite lands on registration; the unused return_to goes too
            return $self->redirect_to('/auth/register-passkey');
        }
        return $self->redirect_to( $self->_landing );
    }

    # POST /auth/magic/:token/complete -- signs in the browser that opened the link.
    method complete_magic_link {
        my $db    = $self->dao->db;
        my $token = $self->_usable_token($db) // return;

        try {
            $token->consume( $db, opened => 1 );
        }
        catch ($e) {
            return $self->_used_link if $e =~ /already consumed/i;
            $self->app->log->warn("Error completing magic link: $e");
            $self->stash(error => 'This link is invalid or has expired.');
            return $self->render(template => 'auth/magic-link-error');
        }
        return $self->_sign_in_with($token);
    }

    # What the page that asked for a link polls. Something that belongs to no link
    # is pending, as a link that nobody approved is: any other answer would say
    # that the address has no account.
    method magic_link_status {
        my $token = Registry::DAO::MagicLinkToken->find_by_hash( $self->dao->db, $self->param('token_hash') // '' );
        my $status = !$token || $token->is_expired ? 'pending'
                   : $token->consumed_at           ? 'consumed'
                   : $token->verified_at           ? 'verified'
                   :                                 'pending';

        $self->render(json => { status => $status });
    }

    # POST /auth/magic/poll/:token_hash/complete -- signs in the browser that asked
    # for the link, once its code was typed where the link was opened.
    method magic_link_complete_by_hash {
        my $db    = $self->dao->db;
        my $token = Registry::DAO::MagicLinkToken->find_by_hash( $db, $self->param('token_hash') // '' );

        # One answer for all of these, and before anything is said of the account:
        # who asks here has proved nothing yet.
        unless ( $token && $token->verified_at && !$token->is_expired ) {
            $self->stash( error => 'This sign-in has not been approved, or it took too long. Please request a new link.' );
            return $self->render( template => 'auth/magic-link-error' );
        }

        if ( my $refused = $self->_login_refusal( $db, $token->user_id ) ) {
            $self->stash( error => $refused );
            return $self->render( template => 'auth/magic-link-error' );
        }

        try {
            $token->consume($db);
        }
        catch ($e) {
            return $self->_used_link if $e =~ /already consumed/i;
            $self->app->log->warn("Error completing magic link by hash: $e");
            $self->stash(error => 'This link is invalid or has expired.');
            return $self->render(template => 'auth/magic-link-error');
        }
        return $self->_sign_in_with($token);
    }

    method verify_email {
        my $plaintext = $self->param('token') // '';
        my $dao       = $self->dao;
        my $db        = $dao->db;

        my $token = Registry::DAO::MagicLinkToken->find_by_plaintext($db, $plaintext);

        unless ($token && $token->purpose eq 'verify_email') {
            $self->stash(verified => 0, error => 'This verification link is invalid.');
            return $self->render(template => 'auth/verify-email');
        }

        if ($token->consumed_at || $token->is_expired) {
            $self->stash(verified => 0, error => 'This verification link has expired or was already used.');
            return $self->render(template => 'auth/verify-email');
        }

        try {
            $token->consume($db);

            # Mark the user's email as verified
            my $user = Registry::DAO::User->find($db, { id => $token->user_id });
            $user->update($db, { email_verified_at => \'now()' }) if $user;

            $self->stash(verified => 1);
            $self->render(template => 'auth/verify-email');
        }
        catch ($e) {
            $self->app->log->warn("Error verifying email: $e");
            $self->stash(verified => 0, error => 'Verification failed. Please try again.');
            $self->render(template => 'auth/verify-email');
        }
    }

    method logout {
        $self->session(expires => 1);
        $self->redirect_to('/');
    }

    # Build a WebAuthn instance using the current request context to derive
    # the relying-party ID, name, and expected origin. Accepts an optional
    # $db handle to avoid creating a second connection in the calling method.
    my $build_webauthn = method ($existing_db = undef) {
        my $db     = $existing_db // $self->dao->db;
        my $tenant = Registry::DAO::Tenant->find($db, { slug => $self->tenant });

        my $rp_id   = ($tenant && $tenant->canonical_domain)
                      ? $tenant->canonical_domain
                      : $self->req->url->to_abs->host;
        my $rp_name = ($tenant && $tenant->name) ? $tenant->name : 'Registry';
        # A browser offers passkeys only over https, or on localhost, so that is
        # the scheme its origin carries -- whatever a TLS-terminating proxy in
        # front of us (Render's) made the request look like.
        my $scheme  = $rp_id =~ /(?:\A|\.)localhost\z|\A127\.0\.0\.1\z/
                    ? ( $self->req->url->to_abs->scheme // 'http' )
                    : 'https';
        # A browser's origin carries a non-default port, so one served on
        # :3001 is not the same origin as the bare host, and never carries a
        # default one, even when a proxy forwards Host with :80 or :443.
        my $abs     = $self->req->url->to_abs;
        my $port    = $abs->port;
        my $origin  = ($tenant && $tenant->canonical_domain) ? "$scheme://$rp_id"
                    : defined $port && $port != ($scheme eq 'https' ? 443 : 80) ? "$scheme://" . $abs->host . ":$port"
                    :                                                            "$scheme://" . $abs->host;

        return Registry::Auth::WebAuthn->new(
            rp_id   => $rp_id,
            rp_name => $rp_name,
            origin  => $origin,
        );
    };

    # GET /auth/register-passkey -- the landing page an invite magic link
    # sends the invitee to once its token has established their session.
    # Requires that session: the page is where a new team member sets up a
    # passkey, not a public sign-up form.
    method register_passkey {
        return unless $self->require_auth;

        $self->render(template => 'auth/register-passkey');
    }

    # Begin WebAuthn passkey registration for the authenticated user.
    # Generates registration options and stores the challenge in the session.
    method webauthn_register_begin {
        return unless $self->require_auth;

        my $user = $self->stash('current_user');
        my $dao  = $self->dao;
        my $db   = $dao->db;
        my $wa   = $self->$build_webauthn($db);

        # The passkeys they have are not excluded: a device that holds one of the
        # older kind, which cannot sign in without an email, must be able to make
        # a new one. One of the newer kind is replaced on the device.
        my $options = $wa->generate_registration_options(
            $user->{id},
            $user->{username},
            $user->{name},
        );

        Registry::Auth::WebAuthn::Challenge->store($self, $options->{challenge});

        $self->render(json => $options);
    }

    # Complete WebAuthn passkey registration for the authenticated user.
    # Verifies the attestation response and stores the new passkey in the DB.
    method webauthn_register_complete {
        return unless $self->require_auth;

        my $user = $self->stash('current_user');
        my $body = $self->req->json;

        unless ($body && $body->{response}) {
            return $self->render(
                json   => { error => 'Missing attestation response' },
                status => 400,
            );
        }

        my $expected_challenge = Registry::Auth::WebAuthn::Challenge->retrieve($self);
        unless ($expected_challenge) {
            return $self->render(
                json   => { error => 'No pending registration challenge' },
                status => 400,
            );
        }

        my $dao = $self->dao;
        my $db  = $dao->db;

        my $result;
        try {
            $result = $self->$build_webauthn($db)->verify_registration_response(
                $expected_challenge,
                $body->{response}{clientDataJSON},
                $body->{response}{attestationObject},
            );
        }
        catch ($e) {
            $self->app->log->warn("WebAuthn registration verification failed: $e");
            return $self->render(
                json   => { error => 'Registration verification failed' },
                status => 400,
            );
        }

        my $passkey = Registry::DAO::Passkey->create($db, {
            user_id       => $user->{id},
            credential_id => $result->{credential_id},
            public_key    => $result->{public_key},
            sign_count    => $result->{sign_count} // 0,
        });

        $self->render(json => {
            id         => $passkey->id,
            created_at => $passkey->created_at,
        });
    }

    # Begin WebAuthn authentication ceremony (no auth required -- this IS login).
    # Nobody says who they are first: the browser offers the passkeys it holds for
    # this site, and the one that answers names its person. So this says nothing
    # about any account either.
    method webauthn_auth_begin {
        my $options = $self->$build_webauthn->generate_authentication_options;
        Registry::Auth::WebAuthn::Challenge->store($self, $options->{challenge});
        $self->render(json => $options);
    }

    # Complete WebAuthn authentication ceremony (no auth required -- this IS login).
    # Verifies the assertion, updates the sign count, and establishes the session.
    method webauthn_auth_complete {
        my $body = $self->req->json;

        unless ($body && $body->{response}) {
            return $self->render(
                json   => { error => 'Missing assertion response' },
                status => 400,
            );
        }

        my $expected_challenge = Registry::Auth::WebAuthn::Challenge->retrieve($self);
        unless ($expected_challenge) {
            return $self->render(
                json   => { error => 'No pending authentication challenge' },
                status => 400,
            );
        }

        my $dao = $self->dao;
        my $db  = $dao->db;

        # Look up the passkey by credential ID (raw bytes from base64url)
        my $cred_id_bytes = decode_base64url($body->{id} // '');
        my ($passkey) = Registry::DAO::Passkey->find($db, { credential_id => $cred_id_bytes });

        unless ($passkey) {
            return $self->render(
                json   => { error => 'Passkey not found' },
                status => 400,
            );
        }

        my $result;
        try {
            $result = $self->$build_webauthn($db)->verify_authentication_response(
                $expected_challenge,
                $body->{response}{clientDataJSON},
                decode_base64url($body->{response}{authenticatorData} // ''),
                decode_base64url($body->{response}{signature} // ''),
                $passkey->public_key,
                $passkey->sign_count,
            );
        }
        catch ($e) {
            $self->app->log->warn("WebAuthn authentication verification failed: $e");
            return $self->render(
                json   => { error => 'Authentication verification failed' },
                status => 400,
            );
        }

        $passkey->update_sign_count($db, $result->{sign_count});

        # A registered passkey outlives the account it belongs to, so a departed
        # staff member would otherwise sign in with a device they still hold. This
        # path never touches a magic link, which is what makes it the easy one to
        # forget.
        if ( my $refused = $self->_login_refusal( $db, $passkey->user_id ) ) {
            return $self->render(
                json   => { error => $refused },
                status => 403,
            );
        }

        # Establish the session -- this is the login
        $self->session(
            user_id          => $passkey->user_id,
            tenant_schema    => $self->tenant,
            authenticated_at => time(),
        );

        $self->render( json => { ok => 1, redirect_to => $self->_landing } );
    }

    method create_api_key () {
        return unless $self->require_auth;

        my $user_id = $self->stash('current_user')->{id};
        my $dao     = $self->dao;
        my $db      = $dao->db;

        my $name = $self->param('name') // 'Unnamed Key';

        my $scopes_raw = $self->param('scopes') // 0;
        $scopes_raw = 0 unless $scopes_raw =~ /\A\d+\z/;

        my ($key_obj, $plaintext) = Registry::DAO::ApiKey->generate($db, {
            user_id => $user_id,
            name    => $name,
            scopes  => int($scopes_raw),
        });

        $self->render(json => {
            id         => $key_obj->id,
            key        => $plaintext,
            key_prefix => $key_obj->key_prefix,
            name       => $key_obj->name,
            created_at => $key_obj->created_at,
        });
    }

    method list_api_keys () {
        return unless $self->require_auth;

        my $user_id = $self->stash('current_user')->{id};
        my $dao     = $self->dao;
        my $db      = $dao->db;

        my @keys = map {
            {
                id         => $_->id,
                key_prefix => $_->key_prefix,
                name       => $_->name,
                scopes     => $_->scopes,
                last_used  => $_->last_used_at,
                created_at => $_->created_at,
            }
        } Registry::DAO::ApiKey->find($db, { user_id => $user_id });

        $self->render(json => \@keys);
    }
}

1;

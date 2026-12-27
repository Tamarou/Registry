// ABOUTME: Passkey sign-in on the login page and passkey registration for someone signed in.
// ABOUTME: Each is set up only where its button is, and talks to /auth/webauthn/.
(function () {
    'use strict';

    // The server speaks base64url; the browser's credential API speaks bytes.
    function b64urlToBuf(s) {
        var b = atob(s.replace(/-/g, '+').replace(/_/g, '/') + '==='.slice((s.length + 3) % 4));
        return Uint8Array.from(b, function (c) { return c.charCodeAt(0); }).buffer;
    }
    function bufToB64url(buf) {
        var s = String.fromCharCode.apply(null, new Uint8Array(buf));
        return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
    }
    async function postJson(url, body) {
        var res = await fetch(url, {
            method: 'POST', credentials: 'same-origin',
            headers: { 'Content-Type': 'application/json', 'Accept': 'application/json' },
            body: JSON.stringify(body || {})
        });
        var json = await res.json().catch(function () { return {}; });
        if (!res.ok) throw Object.assign(new Error(json.error), { status: res.status });
        return json;
    }

    // What to tell the person. Never the browser's own words, which speak of user agents and
    // platforms. Of the server's, only a 403's: why this account may not sign in.
    function sentenceFor(error, notUsed, failed) {
        if (error.name === 'NotAllowedError') return notUsed;
        if (error.status === 401) return 'Your sign-in has ended. Sign in again, then add a passkey.';
        if (error.status === 403 && error.message) return error.message;
        if (error.status === 429) return 'That was too many tries. Wait a minute, then try again.';
        return failed;
    }

    function setUpSignIn(loginBtn) {
        if (!window.PublicKeyCredential) return;
        document.getElementById('passkey-section').style.display = 'block';

        var msgEl = document.getElementById('passkey-login-message');
        loginBtn.addEventListener('click', async function () {
            msgEl.textContent = '';
            try {
                var options = await postJson('/auth/webauthn/auth/begin');
                options.challenge = b64urlToBuf(options.challenge);
                var cred = await navigator.credentials.get({ publicKey: options });
                var response = {
                    clientDataJSON: bufToB64url(cred.response.clientDataJSON),
                    authenticatorData: bufToB64url(cred.response.authenticatorData),
                    signature: bufToB64url(cred.response.signature)
                };
                if (cred.response.userHandle) response.userHandle = bufToB64url(cred.response.userHandle);
                var done = await postJson('/auth/webauthn/auth/complete', {
                    id: cred.id, rawId: bufToB64url(cred.rawId), type: cred.type, response: response
                });
                window.location.assign(done.redirect_to || '/');
            } catch (e) {
                msgEl.textContent = sentenceFor(e,
                    'No passkey was used. If this device has none for this site, sign in by email, then add one.',
                    'Signing in with a passkey did not work. Try again, or sign in by email.');
            }
        });
    }

    function setUpRegistration(registerBtn) {
        var msgEl = document.getElementById('passkey-message');
        // During a deploy the page can still be the one of the release before: its message is hidden, and it has no way on.
        var statusEl = document.getElementById('passkey-status');
        if (statusEl) statusEl.style.display = 'block';
        var goOnEl = document.getElementById('passkey-go-on');
        if (!window.PublicKeyCredential) {
            registerBtn.disabled = true;
            msgEl.textContent = 'This browser does not support passkeys.';
        }
        registerBtn.addEventListener('click', async function () {
            msgEl.textContent = '';
            try {
                var options = await postJson('/auth/webauthn/register/begin');
                options.challenge = b64urlToBuf(options.challenge);
                // The user id is sent as text, not base64url.
                options.user.id = new TextEncoder().encode(options.user.id);
                var cred = await navigator.credentials.create({ publicKey: options });
                await postJson('/auth/webauthn/register/complete', {
                    id: cred.id, rawId: bufToB64url(cred.rawId), type: cred.type,
                    response: {
                        clientDataJSON: bufToB64url(cred.response.clientDataJSON),
                        attestationObject: bufToB64url(cred.response.attestationObject)
                    }
                });
                msgEl.textContent = 'Passkey added. You can now sign in with it on this device.';
                if (goOnEl) goOnEl.hidden = false;
                // Back to the page that offered this must not offer it again (passkey-offer.js).
                try { sessionStorage.setItem('can-use-face-id', '0'); } catch (closed) { /* nothing is remembered */ }
            } catch (e) {
                msgEl.textContent = sentenceFor(e,
                    'No passkey was added. Try again when you are ready.',
                    'The passkey was not added, because something went wrong. Try again later.');
            }
        });
    }

    var loginBtn = document.getElementById('passkey-login-btn');
    if (loginBtn) setUpSignIn(loginBtn);
    var registerBtn = document.getElementById('register-passkey-btn');
    if (registerBtn) setUpRegistration(registerBtn);
})();

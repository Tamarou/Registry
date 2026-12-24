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
        if (!res.ok) throw new Error(json.error || 'The server refused the request.');
        return json;
    }

    function setUpSignIn(loginBtn) {
        if (!window.PublicKeyCredential) return;
        document.getElementById('passkey-section').style.display = 'block';

        var msgEl = document.getElementById('passkey-login-message');
        loginBtn.addEventListener('click', async function () {
            var email = document.getElementById('email').value.trim();
            if (!email) {
                msgEl.textContent = 'Enter your email address first.';
                return;
            }
            msgEl.textContent = '';
            try {
                var options = await postJson('/auth/webauthn/auth/begin', { email: email });
                options.challenge = b64urlToBuf(options.challenge);
                (options.allowCredentials || []).forEach(function (c) { c.id = b64urlToBuf(c.id); });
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
                msgEl.textContent = 'Could not sign in with a passkey: ' + e.message;
            }
        });
    }

    function setUpRegistration(registerBtn) {
        var statusEl = document.getElementById('passkey-status');
        var msgEl = document.getElementById('passkey-message');
        if (!window.PublicKeyCredential) {
            registerBtn.disabled = true;
            statusEl.style.display = 'block';
            msgEl.textContent = 'This browser does not support passkeys.';
        }
        registerBtn.addEventListener('click', async function () {
            statusEl.style.display = 'block';
            try {
                var options = await postJson('/auth/webauthn/register/begin');
                options.challenge = b64urlToBuf(options.challenge);
                // The user id is sent as text, not base64url.
                options.user.id = new TextEncoder().encode(options.user.id);
                (options.excludeCredentials || []).forEach(function (c) { c.id = b64urlToBuf(c.id); });
                var cred = await navigator.credentials.create({ publicKey: options });
                await postJson('/auth/webauthn/register/complete', {
                    id: cred.id, rawId: bufToB64url(cred.rawId), type: cred.type,
                    response: {
                        clientDataJSON: bufToB64url(cred.response.clientDataJSON),
                        attestationObject: bufToB64url(cred.response.attestationObject)
                    }
                });
                msgEl.textContent = 'Passkey registered.';
            } catch (e) {
                msgEl.textContent = 'Could not register a passkey: ' + e.message;
            }
        });
    }

    var loginBtn = document.getElementById('passkey-login-btn');
    if (loginBtn) setUpSignIn(loginBtn);
    var registerBtn = document.getElementById('register-passkey-btn');
    if (registerBtn) setUpRegistration(registerBtn);
})();

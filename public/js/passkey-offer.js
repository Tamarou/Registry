// ABOUTME: Shows the shell's offer to set up Face ID or a fingerprint, where the device can do it and nobody said "Not now" here.
// ABOUTME: The pages of a sign-in by email load it too: they ask the device beforehand, so the offer is there before the page is painted.
(function () {
    'use strict';

    var ANSWER = 'can-use-face-id';         // of this tab: '1' or '0'
    var NOT_BEFORE = 'no-passkey-offer-until'; // of this browser: a time, and nothing about the person
    var YEAR = 365 * 24 * 60 * 60 * 1000;

    // A browser can close its storage to a page. Then nothing is remembered.
    function read(store, key) {
        try { return window[store].getItem(key); } catch (e) { return null; }
    }
    function keep(store, key, value) {
        try { window[store].setItem(key, value); } catch (e) { /* closed */ }
    }

    function askDevice(then) {
        var credential = window.PublicKeyCredential;
        var asked = credential && credential.isUserVerifyingPlatformAuthenticatorAvailable
            ? credential.isUserVerifyingPlatformAuthenticatorAvailable()
            : Promise.resolve(false);
        asked.catch(function () { return false; }).then(function (can) {
            keep('sessionStorage', ANSWER, can ? '1' : '0');
            then(can);
        });
    }

    var offer = document.getElementById('passkey-offer');
    if (!offer) {
        askDevice(function () {});
        return;
    }
    if (Number(read('localStorage', NOT_BEFORE)) > Date.now()) return;

    function show(can) { offer.hidden = !can; }
    var known = read('sessionStorage', ANSWER);
    if (known === null) askDevice(show);
    else show(known === '1');

    offer.querySelector('button').addEventListener('click', function () {
        keep('localStorage', NOT_BEFORE, Date.now() + YEAR);
        offer.hidden = true;
        // The focus was on a button that is gone: the page is what comes next.
        var main = document.getElementById('main') || document.querySelector('main');
        if (!main) return;
        main.tabIndex = -1;
        main.focus({ preventScroll: true });
    });
})();

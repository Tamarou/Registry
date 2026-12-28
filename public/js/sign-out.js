// ABOUTME: A page that the browser kept whole comes back as it was, also after its person signed out: Back would show it to anybody.
// ABOUTME: Sign out notes the time for every page of this address, and a kept page that is older than that asks the server again.
(function () {
    'use strict';

    var KEY = 'signed-out-at';
    var loadedAt = Date.now();

    var form = document.getElementById('sign-out');
    if (!form) return;

    // Storage can be closed to a page; then only the pages in the browser's cache are dropped (Clear-Site-Data).
    form.addEventListener('submit', function () {
        try { localStorage.setItem(KEY, Date.now()); } catch (e) { /* closed */ }
    });

    window.addEventListener('pageshow', function (event) {
        if (!event.persisted) return;
        var signedOutAt = 0;
        try { signedOutAt = Number(localStorage.getItem(KEY)); } catch (e) { /* closed */ }
        if (signedOutAt < loadedAt) return;
        document.documentElement.hidden = true;
        window.location.reload();
    });
})();

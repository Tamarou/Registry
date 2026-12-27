// ABOUTME: Waits on the page shown after asking for a magic link until its code is typed where the link was opened.
// ABOUTME: Then posts once to /auth/magic/poll/<hash>/complete, which signs this browser in.
(function () {
    'use strict';

    var target = document.getElementById('poll-target');
    var hash = target ? target.dataset.tokenHash : '';
    if (!hash) return;

    var POLL_INTERVAL_MS  = 2000;
    var MAX_POLL_MS       = Number(target.dataset.waitMinutes) * 60 * 1000; // as long as the link lasts
    var startedAt         = Date.now();
    var intervalId        = null;

    function csrfToken() {
        var input = document.querySelector('#poll-form input[name="csrf_token"]');
        return input ? input.value : '';
    }

    function stopPolling() {
        if (intervalId !== null) {
            clearInterval(intervalId);
            intervalId = null;
        }
    }

    function poll() {
        if (Date.now() - startedAt > MAX_POLL_MS) {
            stopPolling();
            return;
        }

        fetch('/auth/magic/poll/' + hash, { credentials: 'same-origin' })
            .then(function (res) { return res.json(); })
            .then(function (data) {
                // Polls can overlap: once one answer has stopped the polling, later ones do nothing.
                if (intervalId === null) return;
                var status = data.status;
                if (status === 'verified') {
                    stopPolling();
                    complete();
                } else if (status === 'consumed') {
                    stopPolling();
                }
                // 'pending' -- keep polling
            })
            .catch(function (err) {
                console.error('Magic link poll error:', err);
                // Continue polling on transient network errors
            });
    }

    function complete() {
        var form = document.createElement('form');
        form.method = 'POST';
        form.action = '/auth/magic/poll/' + hash + '/complete';

        var csrf = document.createElement('input');
        csrf.type  = 'hidden';
        csrf.name  = 'csrf_token';
        csrf.value = csrfToken();
        form.appendChild(csrf);

        document.body.appendChild(form);
        form.submit();
    }

    intervalId = setInterval(poll, POLL_INTERVAL_MS);
})();

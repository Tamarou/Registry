// ABOUTME: Sends a form with data-send-once="words" once: a second press while the first is on its way would drop the first's answer, and with it a sign-in.
// ABOUTME: Its button says the words meanwhile, and works again when the page comes back with Back, or when no answer came for half a minute.
(function () {
    'use strict';

    var LONGEST_WAIT = 30 * 1000;
    var sent = new Map(); // form => what makes its button work again

    function hold(form, button) {
        var words = button.textContent;
        // Not disabled, which would take the focus away.
        button.setAttribute('aria-disabled', 'true');
        button.textContent = form.getAttribute('data-send-once');
        var timer = setTimeout(release, LONGEST_WAIT);
        function release() {
            clearTimeout(timer);
            button.removeAttribute('aria-disabled');
            button.textContent = words;
            sent.delete(form);
        }
        sent.set(form, release);
    }

    // On the document, after the form's own listeners: one of them may have held the form back.
    document.addEventListener('submit', function (event) {
        var form = event.target;
        if (event.defaultPrevented || !form.hasAttribute('data-send-once')) return;
        if (sent.has(form)) event.preventDefault();
        else hold(form, form.querySelector('button[type="submit"]'));
    });

    // A page that the browser kept whole comes back as it was left.
    window.addEventListener('pageshow', function (event) {
        if (event.persisted) sent.forEach(function (release) { release(); });
    });
})();

// ABOUTME: Asks before a risky action: a form with data-confirm="question" is sent only after a yes.
// ABOUTME: Its button is disabled in the page and enabled here, so without this script nothing is sent unasked.
(function () {
    'use strict';

    // On the document and before the form's own listeners, so it covers forms added later and those HTMX sends.
    document.addEventListener('submit', function (event) {
        var question = event.target.getAttribute('data-confirm');
        if (!question || window.confirm(question)) return;
        event.preventDefault();
        event.stopImmediatePropagation();
    }, true);

    function enable() {
        document.querySelectorAll('form[data-confirm] button[type="submit"]').forEach(function (button) {
            button.disabled = false;
        });
    }

    enable();
    // Fired for everything HTMX puts in the page.
    document.addEventListener('htmx:load', enable);
})();

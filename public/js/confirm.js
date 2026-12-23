// ABOUTME: Asks before a risky action: a form with data-confirm="question" is sent only after a yes.
// ABOUTME: It listens on the document before the form's own listeners, so it covers forms added later and those HTMX sends.
(function () {
    'use strict';

    document.addEventListener('submit', function (event) {
        var question = event.target.getAttribute('data-confirm');
        if (!question || window.confirm(question)) return;
        event.preventDefault();
        event.stopImmediatePropagation();
    }, true);
})();

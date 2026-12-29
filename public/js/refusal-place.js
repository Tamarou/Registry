// ABOUTME: Puts a refusal (403) that htmx was to swap into a row of a table or an item of a list before the whole table or list.
// ABOUTME: The row stays as it is: a refused request changed nothing. A second refusal takes the place of the first.
(function () {
    'use strict';

    document.addEventListener('htmx:beforeSwap', function (event) {
        const target = event.detail.target;
        if (event.detail.xhr.status !== 403 || !target.matches('tr, td, th, thead, tbody, tfoot, li, dt, dd')) return;
        const whole = target.closest('table, ul, ol, dl');
        const before = whole.previousElementSibling;
        if (before && before.matches('[data-refusal]')) before.remove();
        event.detail.target = whole;
        event.detail.swapOverride = 'beforebegin';
    });
})();

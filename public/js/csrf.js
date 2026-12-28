// ABOUTME: Puts the page's CSRF token, from its csrf-token meta, in every form and every HTMX request.
// ABOUTME: The shell loads it on every page; on a page without the meta it does nothing.
(function () {
    'use strict';

    // Inject the CSRF token into every form, including those HTMX swaps in later.
    function injectCsrfTokens() {
        var token = document.querySelector('meta[name="csrf-token"]');
        if (!token) return;
        var tokenValue = token.getAttribute('content');
        document.querySelectorAll('form').forEach(function (form) {
            if (!form.querySelector('input[name="csrf_token"]')) {
                var input = document.createElement('input');
                input.type = 'hidden';
                input.name = 'csrf_token';
                input.value = tokenValue;
                form.appendChild(input);
            }
        });
    }
    document.addEventListener('DOMContentLoaded', injectCsrfTokens);
    document.addEventListener('htmx:afterSwap', injectCsrfTokens);

    // Every HTMX request carries the token in the header the CSRF hook reads.
    document.addEventListener('htmx:configRequest', function (event) {
        var token = document.querySelector('meta[name="csrf-token"]');
        if (token) {
            event.detail.headers['X-CSRF-Token'] = token.getAttribute('content');
        }
    });
})();

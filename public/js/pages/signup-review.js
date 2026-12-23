// ABOUTME: Keeps signup's Create My Tenant button disabled until the terms are accepted.
// ABOUTME: When signup is unavailable the page has neither, and it does nothing.
(function () {
    'use strict';

    const terms = document.getElementById('terms-accepted');
    const create = document.getElementById('create-tenant');
    if (!terms || !create) return;

    function update() {
        create.disabled = !terms.checked;
    }

    terms.addEventListener('change', update);
    update();

    create.addEventListener('click', function (event) {
        if (terms.checked) return;
        event.preventDefault();
        alert('Please accept the Terms of Service and Privacy Policy to continue.');
    });
})();

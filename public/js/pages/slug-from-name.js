// ABOUTME: Keeps #slug in step with what is typed in #name: lowercase letters, digits and hyphens.
// ABOUTME: A slug the page came with, or one the person has typed, is left as it is.
(function () {
    'use strict';

    const name = document.getElementById('name');
    const slug = document.getElementById('slug');
    if (!name || !slug) return;

    // What this script last put in #slug. Anything else there is not its own: a browser going Back
    // restores what the person typed, after this has run and with no event.
    let filled = '';

    name.addEventListener('input', function () {
        if (slug.value && slug.value !== filled) return;
        filled = slug.value = name.value
            .toLowerCase()
            .replace(/[^a-z0-9]+/g, '-')
            .replace(/^-|-$/g, '');
    });
})();

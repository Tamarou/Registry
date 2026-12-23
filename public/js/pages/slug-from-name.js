// ABOUTME: Fills an empty #slug from what is typed in #name: lowercase letters, digits and hyphens.
// ABOUTME: A slug that already holds something is left as it is.
(function () {
    'use strict';

    const name = document.getElementById('name');
    const slug = document.getElementById('slug');
    if (!name || !slug) return;

    name.addEventListener('input', function () {
        if (slug.value) return;
        slug.value = name.value
            .toLowerCase()
            .replace(/[^a-z0-9]+/g, '-')
            .replace(/^-|-$/g, '');
    });
})();

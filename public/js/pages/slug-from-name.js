// ABOUTME: Keeps #slug in step with what is typed in #name: lowercase letters, digits and hyphens.
// ABOUTME: A slug the page came with, or one the person has typed, is left as it is.
(function () {
    'use strict';

    const name = document.getElementById('name');
    const slug = document.getElementById('slug');
    if (!name || !slug) return;

    let follows = !slug.value;
    slug.addEventListener('input', function () {
        follows = !slug.value;
    });

    name.addEventListener('input', function () {
        if (!follows) return;
        slug.value = name.value
            .toLowerCase()
            .replace(/[^a-z0-9]+/g, '-')
            .replace(/^-|-$/g, '');
    });
})();

// ABOUTME: Keeps the configure-location form's Generate Events button disabled until every capacity is above zero.
// ABOUTME: With no locations to configure it does nothing: the server renders the button disabled.
(function () {
    'use strict';

    const capacities = Array.from(document.querySelectorAll('input[type="number"][name*="[capacity]"]'));
    if (!capacities.length) return;
    const submit = capacities[0].form.querySelector('button[type="submit"]');

    function update() {
        submit.disabled = !capacities.every(function (capacity) { return parseInt(capacity.value, 10) > 0; });
    }

    capacities.forEach(function (capacity) { capacity.addEventListener('input', update); });
    update();
})();

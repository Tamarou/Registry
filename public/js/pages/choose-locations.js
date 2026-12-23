// ABOUTME: Keeps the choose-locations form's Continue button disabled until a location is chosen.
// ABOUTME: With no locations to choose from it does nothing: the server renders the button disabled.
(function () {
    'use strict';

    const choices = Array.from(document.querySelectorAll('input[name="location_ids"]'));
    if (!choices.length) return;
    const submit = choices[0].form.querySelector('button[type="submit"]');

    function update() {
        submit.disabled = !choices.some(function (choice) { return choice.checked; });
    }

    choices.forEach(function (choice) { choice.addEventListener('change', update); });
    update();
})();

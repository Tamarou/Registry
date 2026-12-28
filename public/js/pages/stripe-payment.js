// ABOUTME: Puts Stripe's card fields in form#payment-form and confirms the payment when it is submitted.
// ABOUTME: The form's data-* attributes hold the payment's values; its button stays disabled until the fields are mounted.
(function () {
    'use strict';

    var form = document.getElementById('payment-form');
    if (!form || form.hasAttribute('data-ready')) return;
    var fields = form.querySelector('#payment-element');
    var button = form.querySelector('button[type="submit"]');
    if (!fields || !button) return;

    if (!window.Stripe) {
        var message = document.createElement('div');
        message.className = 'alert alert-error';
        message.setAttribute('role', 'alert');
        message.textContent = 'The payment form could not load. Reload the page to try again.';
        fields.replaceChildren(message);
        return;
    }

    // A direct charge's intent confirms only on the seller's account it was created on.
    var stripe = window.Stripe(form.dataset.publishableKey, { stripeAccount: form.dataset.stripeAccount });
    var elements = stripe.elements({ clientSecret: form.dataset.clientSecret });
    elements.create('payment').mount(fields);

    // A second press confirms the same payment again, which Stripe lets succeed only once.
    form.addEventListener('submit', async function (event) {
        event.preventDefault();
        var result = await stripe.confirmPayment({
            elements: elements,
            confirmParams: { return_url: form.dataset.returnUrl },
        });
        if (result.error) window.alert(result.error.message);
    });

    form.setAttribute('data-ready', '');
    button.disabled = false;
})();

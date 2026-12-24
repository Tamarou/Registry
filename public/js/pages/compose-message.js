// ABOUTME: The compose message form: the field for the chosen scope, the recipients preview and
// ABOUTME: scheduling, and a question before a message with no target or no send time goes.
(function () {
    'use strict';

    if (!document.getElementById('compose-form')) return;

    // Each scope has its own field; the one for the chosen scope is the id that is sent.
    const SCOPE_FIELD = { program: 'program_id', session: 'session_id', location: 'location_id', 'child-specific': 'child_id' };
    const scopeFields = () => Object.values(SCOPE_FIELD).map(n => document.querySelector(`[name="${n}"]`));
    function chosenScopeId(scope) {
        const field = SCOPE_FIELD[scope] && document.querySelector(`[name="${SCOPE_FIELD[scope]}"]`);
        return field ? field.value : '';
    }

    // Scope selector logic
    document.getElementById('scope').addEventListener('change', function() {
        const scope = this.value;

        // Hide all selectors
        document.querySelectorAll('[id$="-selector"]').forEach(el => el.classList.add('hidden'));

        // Show relevant selector
        if (scope === 'program') {
            document.getElementById('program-selector').classList.remove('hidden');
        } else if (scope === 'session') {
            document.getElementById('session-selector').classList.remove('hidden');
        } else if (scope === 'location') {
            document.getElementById('location-selector').classList.remove('hidden');
        } else if (scope === 'child-specific') {
            document.getElementById('child-selector').classList.remove('hidden');
        }

        // Clear scope_id when scope changes
        scopeFields().forEach(el => el.value = '');

        // Update recipients preview
        updateRecipientsPreview();
    });

    // Update recipients preview when scope_id or the reach changes
    [...scopeFields(), document.getElementById('reach')].forEach(element => {
        element.addEventListener('change', updateRecipientsPreview);
    });

    // Schedule toggle
    document.getElementById('schedule_later').addEventListener('change', function() {
        const scheduleOptions = document.getElementById('schedule-options');
        const sendButton = document.getElementById('send-now');

        if (this.checked) {
            scheduleOptions.classList.remove('hidden');
            sendButton.textContent = 'Schedule Message';
        } else {
            scheduleOptions.classList.add('hidden');
            sendButton.textContent = 'Send Now';
            document.getElementById('scheduled_for').value = '';
        }
    });

    // Names and emails are text, never markup.
    const line = (text) => {
        const div = document.createElement('div');
        div.className = 'item-meta';
        div.textContent = text;
        return div;
    };

    // Recipients preview
    async function updateRecipientsPreview() {
        const scope = document.getElementById('scope').value;
        const scopeId = chosenScopeId(scope);

        if (!scope) {
            document.getElementById('recipients-preview').classList.add('hidden');
            return;
        }

        try {
            const url = new URL('/messages/preview_recipients', window.location.origin);
            url.searchParams.set('scope', scope);
            url.searchParams.set('reach', document.getElementById('reach').value);
            if (scopeId) {
                url.searchParams.set('scope_id', scopeId);
            }

            const response = await fetch(url);
            const data = await response.json();

            const preview = document.getElementById('recipients-preview');
            const count = document.getElementById('recipients-count');
            const list = document.getElementById('recipients-list');

            count.textContent = `${data.count} recipients will receive this message`;

            list.replaceChildren();
            if (data.recipients.length > 0) {
                data.recipients.slice(0, 10).forEach(r =>
                    list.append(line(`${r.name} (${r.email})`)));
                if (data.recipients.length > 10) {
                    list.append(line(`... and ${data.recipients.length - 10} more`));
                }
            } else {
                list.append(line('No recipients found'));
            }

            preview.classList.remove('hidden');
        } catch (error) {
            console.error('Failed to preview recipients:', error);
        }
    }

    // Form validation
    document.getElementById('compose-form').addEventListener('submit', function(e) {
        const scope = document.getElementById('scope').value;
        const scopeId = chosenScopeId(scope);

        // Check if scope_id is required and provided
        if (['program', 'session', 'location', 'child-specific'].includes(scope)) {
            if (!scopeId) {
                e.preventDefault();
                alert('Please select a specific target for your message scope.');
                return;
            }
        }

        // Check scheduling
        const scheduleCheckbox = document.getElementById('schedule_later');
        const scheduledFor = document.getElementById('scheduled_for');

        if (scheduleCheckbox.checked && !scheduledFor.value) {
            e.preventDefault();
            alert('Please select a date and time for scheduling.');
            return;
        }
    });

    // Child search functionality (placeholder - would need backend endpoint)
    document.getElementById('child_search').addEventListener('input', function() {
        // This would typically make an AJAX call to search for children
        // For now, just a placeholder
        const results = document.getElementById('child_results');
        if (this.value.length > 2) {
            results.replaceChildren(line('Child search functionality would go here'));
            results.classList.remove('hidden');
        } else {
            results.classList.add('hidden');
        }
    });
})();

// ABOUTME: The admin dashboard's behaviour: the enrollment chart, the bulk message form, the export menu,
// ABOUTME: the five-minute refresh and the feedback on the publish controls.
(function () {
    // Shared by every load of this file on the page.
    const page = window.adminDashboard || (window.adminDashboard = { listening: false, chartRequests: 0 });

    // Each load of this file finds a new canvas: on a full page, or in a dashboard HTMX swapped in.
    function initializeChart() {
        const canvas = document.getElementById('enrollment-chart');
        // The chart library may not have loaded; the rest of the page works without it.
        if (!canvas || !window.Chart) { return; }

        new Chart(canvas.getContext('2d'), {
            type: 'line',
            data: {
                labels: [],
                datasets: [{
                    label: 'Enrollments',
                    data: [],
                    borderColor: 'rgb(59, 130, 246)',
                    backgroundColor: 'rgba(59, 130, 246, 0.1)',
                    tension: 0.1
                }]
            },
            options: {
                responsive: true,
                maintainAspectRatio: false,
                scales: {
                    y: {
                        beginAtZero: true
                    }
                }
            }
        });

        // Load initial data
        updateChart('month');
    }

    function updateChart(period) {
        if (!window.Chart) { return; }
        // Answers can arrive out of order: only the one to the latest request is drawn.
        const request = ++page.chartRequests;
        fetch(`/admin/dashboard/enrollment_trends?period=${period}`)
            .then(response => response.json())
            .then(data => {
                const canvas = document.getElementById('enrollment-chart');
                const chart = canvas && Chart.getChart(canvas);
                if (!chart || request !== page.chartRequests) { return; }
                chart.data.labels = data.labels;
                chart.data.datasets[0].data = data.data;
                chart.update();
            })
            .catch(console.error);
    }

    initializeChart();

    // HTMX can load this file again on the same page. Everything below is set up once, on the
    // document, and looks its elements up when it runs, since a swap replaces them.
    if (page.listening) { return; }
    page.listening = true;

    // Also runs after a send is answered, by when the dashboard may have been swapped out.
    function closeBulkMessageModal() {
        const modal = document.getElementById('bulk-message-modal');
        if (!modal) { return; }
        modal.classList.add('hidden');
        document.getElementById('bulk-message-form').reset();
    }

    document.addEventListener('click', function (e) {
        const period = e.target.closest('[data-chart-period]');
        if (period) { updateChart(period.dataset.chartPeriod); }

        if (e.target.closest('[data-open-bulk-message]')) {
            document.getElementById('bulk-message-modal').classList.remove('hidden');
        }
        if (e.target.closest('[data-close-bulk-message]')) { closeBulkMessageModal(); }

        // The export button toggles its menu; a click anywhere else closes it.
        const dropdown = document.getElementById('export-dropdown');
        if (!dropdown) { return; }
        if (e.target.closest('[data-toggle-export]')) {
            dropdown.classList.toggle('hidden');
        } else {
            dropdown.classList.add('hidden');
        }
    });

    // Bulk message form submission
    document.addEventListener('submit', async function (e) {
        if (e.target.id !== 'bulk-message-form') { return; }
        e.preventDefault();

        const formData = new FormData(e.target);

        try {
            const response = await fetch('/admin/dashboard/send_bulk_message', {
                method: 'POST',
                body: formData
            });

            const result = await response.json();

            if (result.success) {
                alert(`Message sent successfully to ${result.recipients_count} recipients.`);
                closeBulkMessageModal();
            } else {
                alert(`Error: ${result.error}`);
            }
        } catch (error) {
            alert(`Error sending message: ${error.message}`);
        }
    });

    // Auto-refresh dashboard data every 5 minutes
    setInterval(function () {
        // Refresh key sections, those the page has
        ['program-overview-content', 'todays-events-content', 'waitlist-content'].forEach(function (id) {
            const section = document.getElementById(id);
            if (section) { htmx.trigger(section, 'refresh'); }
        });
    }, 300000); // 5 minutes

    // Every publish control, one behaviour. The forms POST with hx-swap="none"
    // and the endpoint answers JSON, so without this the page never moves: a 409
    // explaining exactly what to do is discarded (#409), and a success leaves the
    // badge and the button label describing the state the row was in before the
    // click (#181).
    //
    // Bound to document rather than to the forms: the partial holding them is
    // replaced whenever the section reloads, and a handler bound to the old
    // markup would go with it.
    // Put a row in the state the server just reported: the badge it shows and the
    // action its button now offers. This is the whole of #181 -- the forms are
    // hx-swap="none", so without it a successful publish leaves the badge reading
    // Draft and the button still offering Publish.
    function reflectStatus(form, status) {
        var row = form && form.closest('li[data-session-id], [data-program-id]');
        if (!row) { return; }

        var badge = row.querySelector('.badge');
        if (badge) {
            badge.textContent = status.charAt(0).toUpperCase() + status.slice(1);
            var tone = status === 'published' ? 'badge-green'
                     : status === 'closed'    ? 'badge-gray'
                                              : 'badge-yellow';
            badge.className = 'badge ' + tone;
        }

        var input  = form.querySelector('input[name="status"]');
        var button = form.querySelector('button[type="submit"]');
        if (input && button) {
            var published = status === 'published';
            // The hidden value is what the NEXT press will ask for, so it is the
            // opposite of where the row now stands.
            input.value = published ? 'draft' : 'published';
            button.textContent = published ? 'Unpublish' : 'Publish';
            button.className = 'btn btn-sm ' + (published ? 'btn-outline' : 'btn-primary');
        }
    }

    document.addEventListener('htmx:afterRequest', function (evt) {
        var el = evt.detail && evt.detail.elt;
        if (!el || !el.closest) return;
        if (!el.closest('form.publish-toggle, form.publish-toggle-session')) return;

        var box = document.getElementById('publish-feedback');
        var xhr = evt.detail.xhr;

        if (evt.detail.successful) {
            if (box) { box.hidden = true; box.textContent = ''; }
            // Update THIS row from what the server said, rather than reloading the
            // whole section. Reloading replaced the list under the operator's
            // cursor: publish a programme, and the next thing you click is inside
            // markup that has just been swapped out. It also threw away scroll
            // position and whichever slice was being viewed.
            var form = el.closest('form.publish-toggle, form.publish-toggle-session');
            try {
                var body = JSON.parse(xhr.responseText);
                if (body && body.status) { reflectStatus(form, body.status); }
            } catch (e) {
                // No usable body: leave the row alone rather than guess at it.
            }
            return;
        }

        var message = 'That could not be changed. Please try again.';
        var action = null;
        try {
            var body = JSON.parse(xhr.responseText);
            if (body.error) { message = body.error; }
            if (body.unpublished_programs) {
                message += ' Still in draft: ' + body.unpublished_programs + '.';
            }
            // A refusal the operator can act on says where to go. Rendered as a
            // link rather than appended to the text, because a URL the operator
            // has to retype is barely better than no URL.
            if (body.action_url) {
                action = { url: body.action_url, label: body.action_label || 'Fix this' };
            }
        } catch (e) {
            // A non-JSON body (a proxy error page, say) leaves the generic message
            // rather than showing the operator raw HTML.
        }
        if (box) {
            box.textContent = message;
            if (action) {
                box.appendChild(document.createTextNode(' '));
                var link = document.createElement('a');
                link.href = action.url;
                link.textContent = action.label;
                box.appendChild(link);
            }
            box.hidden = false;
        }
    });
})();

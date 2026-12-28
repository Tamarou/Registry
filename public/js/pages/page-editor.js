// ABOUTME: The page editor's text box: asks before words that are not saved are left, and opens the help beside it on a wide screen.
// ABOUTME: Nothing depends on it. The form is a plain one, and the help opens without a script.
(function () {
    const box = document.getElementById('source');
    if (!box) { return; }

    // The form that is sent leaves the page once. A link that is followed while it is on its way still asks.
    // Preview sends it into the frame, which leaves nothing and saves nothing: that is only brought into view.
    let isSent = false;
    document.addEventListener('submit', function (event) {
        if (event.target !== box.form || event.defaultPrevented) { return; }
        if (event.submitter && event.submitter.formTarget === 'preview') {
            const preview = document.querySelector('.page-preview').closest('section');

            // The frame is shown from now on. The stylesheet does it alone where the browser marks the field.
            preview.querySelector('.preview-was-asked')?.remove();

            // Below the bar, whose height depends on the menu: what was chosen and pressed is at the top, and the frame under it.
            preview.style.scrollMarginTop = `calc(${document.querySelector('.shell-bar').offsetHeight}px + var(--space-3))`;
            preview.scrollIntoView();
            return;
        }
        isSent = true;
    });
    window.addEventListener('pageshow', function () { isSent = false; });

    // Unsaved is what was typed since the page came, and also a text that came back refused.
    window.addEventListener('beforeunload', function (event) {
        const wasSent = isSent;
        isSent = false;
        if (wasSent || !('unsaved' in box.dataset || box.value !== box.defaultValue)) { return; }
        event.preventDefault();
        event.returnValue = true;
    });

    const help = document.querySelector('.page-help');
    if (help && window.matchMedia('(min-width: 1024px)').matches) { help.open = true; }
})();

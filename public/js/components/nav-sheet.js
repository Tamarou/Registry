// ABOUTME: The shell's menu sheet: the Menu button opens the <dialog> with showModal(), and Close, Escape, a backdrop click or an entry closes it.
// ABOUTME: Without this script the server-rendered sheet stays open, the menu inline; with it, focus returns to the button on close.
(function () {
    'use strict';

    function init() {
        var button = document.querySelector('.shell-menu-button[aria-controls]');
        if (!button) return;
        var sheet = document.getElementById(button.getAttribute('aria-controls'));
        // A browser without <dialog> keeps the inline menu the page was rendered with.
        if (!sheet || typeof sheet.showModal !== 'function') return;

        // The page arrives with the sheet open for browsers without script. Dropping the
        // attribute (not close()) closes it without a close event, so focus stays put.
        sheet.removeAttribute('open');
        button.hidden = false;

        // The modal sheet fills the screen, leaving no backdrop to tap: Close is the way out.
        var close = sheet.querySelector('.shell-sheet-close');
        if (close) {
            close.hidden = false;
            close.addEventListener('click', function () { sheet.close(); });
        }

        button.addEventListener('click', function () {
            if (sheet.open) return;
            sheet.showModal();
            button.setAttribute('aria-expanded', 'true');
        });

        // Escape fires the dialog's own cancel, which closes it; every way out ends here.
        sheet.addEventListener('close', function () {
            button.setAttribute('aria-expanded', 'false');
            button.focus();
        });

        sheet.addEventListener('click', function (event) {
            if (!sheet.matches(':modal')) return;
            // The sheet fills the screen: a click on the dialog itself, not its menu, is the backdrop.
            if (event.target === sheet || event.target.closest('a')) sheet.close();
        });

        // From 768px the groups are dropdowns in the bar: one open at a time, closed by
        // Escape or a click elsewhere. In the modal sheet they are an accordion, left alone.
        var groups = Array.prototype.slice.call(sheet.querySelectorAll('details.shell-group'));
        function closeGroups(except) {
            groups.forEach(function (group) {
                if (group !== except) group.open = false;
            });
        }
        groups.forEach(function (group) {
            group.addEventListener('toggle', function () {
                if (group.open && !sheet.matches(':modal')) closeGroups(group);
            });
        });
        document.addEventListener('click', function (event) {
            if (sheet.matches(':modal')) return;
            if (!event.target.closest || !event.target.closest('details.shell-group')) closeGroups(null);
        });
        document.addEventListener('keydown', function (event) {
            if (event.key !== 'Escape' || sheet.matches(':modal')) return;
            var open = groups.filter(function (group) { return group.open; })[0];
            if (!open) return;
            open.open = false;
            open.querySelector('summary').focus();
        });
    }

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', init);
    } else {
        init();
    }
})();

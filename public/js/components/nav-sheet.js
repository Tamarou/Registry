// ABOUTME: The shell's menu sheet on a phone: Menu moves the bar's menu into the <dialog> and opens it with showModal(); Close,
// ABOUTME: Escape, a backdrop click, an entry or widening to 768px closes it and puts the menu back. From 768px the groups are dropdowns.
(function () {
    'use strict';

    function init() {
        var button = document.querySelector('.shell-menu-button[aria-controls]');
        var holder = document.querySelector('.shell-nav');
        if (!button || !holder) return;
        var sheet = document.getElementById(button.getAttribute('aria-controls'));
        var nav = holder.querySelector('nav');
        if (!sheet || !nav || typeof sheet.showModal !== 'function') return;

        // The menu is plain navigation in the bar; only while the sheet is open is it in the
        // dialog, so from 768px, and without script, nothing announces it as one.
        button.hidden = false;

        button.addEventListener('click', function () {
            if (sheet.open) return;
            sheet.appendChild(nav);
            sheet.showModal();
            button.setAttribute('aria-expanded', 'true');
        });

        // The modal sheet fills the screen, leaving no backdrop to tap: Close is the way out.
        var close = sheet.querySelector('.shell-sheet-close');
        if (close) close.addEventListener('click', function () { sheet.close(); });

        // Escape fires the dialog's own cancel, which closes it; every way out ends here. Focus
        // goes back to Menu, or, once the bar has widened and Menu is gone, to the menu itself.
        sheet.addEventListener('close', function () {
            holder.appendChild(nav);
            button.setAttribute('aria-expanded', 'false');
            if (button.getClientRects().length) {
                button.focus();
            } else {
                var first = nav.querySelector('summary, a');
                if (first) first.focus();
            }
        });

        sheet.addEventListener('click', function (event) {
            // The sheet fills the screen: a click on the dialog itself, not its menu, is the backdrop.
            if (event.target === sheet || event.target.closest('a')) sheet.close();
        });

        // A phone turned or a window widened past 768px has the menu in the bar: the full-screen
        // sheet would otherwise stay modal over an inert page, with no Menu to come back to.
        var wide = window.matchMedia('(min-width: 768px)');
        wide.addEventListener('change', function () {
            if (wide.matches && sheet.open) sheet.close();
        });

        // From 768px the groups are dropdowns in the bar: one open at a time, closed by
        // Escape or a click elsewhere. In the modal sheet they are an accordion, left alone.
        var groups = Array.prototype.slice.call(nav.querySelectorAll('details.shell-group'));
        function closeGroups(except) {
            groups.forEach(function (group) {
                if (group !== except) group.open = false;
            });
        }
        groups.forEach(function (group) {
            group.addEventListener('toggle', function () {
                if (group.open && !sheet.open) closeGroups(group);
            });
        });
        document.addEventListener('click', function (event) {
            if (sheet.open) return;
            if (!event.target.closest || !event.target.closest('details.shell-group')) closeGroups(null);
        });
        document.addEventListener('keydown', function (event) {
            if (event.key !== 'Escape' || sheet.open) return;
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

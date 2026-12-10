// ABOUTME: Theme bootstrap shared by every layout: loaded blocking in <head> so the theme is on <html> before first paint.
// ABOUTME: Follows prefers-color-scheme until the visitor picks one with the toggle; the pick is kept in localStorage.
(function () {
    var root = document.documentElement;

    function saved() {
        try { return localStorage.getItem('theme'); } catch (e) { return null; }
    }
    function system() {
        return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
    }
    function icons(theme) {
        document.querySelectorAll('#theme-icon, #landing-theme-icon').forEach(function (icon) {
            icon.textContent = theme === 'light' ? '\u{1F319}' : '☀️';
        });
    }
    function apply(theme) {
        root.setAttribute('data-theme', theme);
        icons(theme);
    }

    apply(saved() || system());

    window.toggleTheme = function () {
        var next = root.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
        apply(next);
        try { localStorage.setItem('theme', next); } catch (e) { /* private window: the toggle still works for this page */ }
    };

    document.addEventListener('DOMContentLoaded', function () { icons(root.getAttribute('data-theme')); });

    window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', function () {
        if (!saved()) apply(system());
    });
})();

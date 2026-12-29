// ABOUTME: Adds and removes the rows of a form: a press on [data-add-row] in a [data-repeat] clones its <template data-row>
// ABOUTME: to the end of its [data-rows], numbered from data-next-index, and [data-remove-row] removes its [data-row-item].
// ABOUTME: Back from the page of a refused form (refused.js) brings the rows back, which the browser does not.
(function () {
    'use strict';

    // It listens on the document, which covers rows and forms added later, so once is enough.
    if (window.repeatRowsLoaded) return;
    window.repeatRowsLoaded = true;

    function numbered(row, index) {
        function fill(node) {
            node.nodeValue = node.nodeValue.replaceAll('__INDEX__', index).replaceAll('__NUMBER__', index + 1);
        }
        const nodes = document.createTreeWalker(row, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
        while (nodes.nextNode()) {
            const node = nodes.currentNode;
            if (node.nodeType === Node.TEXT_NODE) fill(node);
            else Array.from(node.attributes).forEach(fill);
        }
        return row;
    }

    function addRow(repeat, index = Number(repeat.dataset.nextIndex)) {
        const row = document.importNode(repeat.querySelector('template[data-row]').content, true);
        repeat.querySelector('[data-rows]').append(numbered(row, index));
        // Only ever up, so a removed row's index is not given to another.
        repeat.dataset.nextIndex = index + 1;
    }

    document.addEventListener('click', function (event) {
        const button = event.target.closest('[data-add-row], [data-remove-row]');
        const repeat = button && button.closest('[data-repeat]');
        if (!repeat) return;
        if (button.hasAttribute('data-add-row')) addRow(repeat);
        else button.closest('[data-row-item]').remove();
    });

    const repeats = () => Array.from(document.querySelectorAll('[data-repeat]'));
    const rowsOf = (repeat) => Array.from(repeat.querySelectorAll('[data-row-item]'));
    const fieldsOf = (row) => Array.from(row.querySelectorAll('input, select, textarea'));

    // Kept with this one page of the tab's history, so no other run or person's page has them.
    document.addEventListener('submit', function () {
        sessionStorage.removeItem('refused');
        const rows = repeats().map((repeat) => ({
            next: repeat.dataset.nextIndex,
            rows: rowsOf(repeat).map((row) => fieldsOf(row).map((field) => [field.name, field.value])),
        }));
        history.replaceState({ ...history.state, rows }, '');
    });

    // A page that the browser kept whole has its rows, and needs none brought back.
    window.addEventListener('pageshow', function (event) {
        if (event.persisted && sessionStorage.getItem('refused') === location.href) sessionStorage.removeItem('refused');
    });

    if (!history.state?.rows || sessionStorage.getItem('refused') !== location.href) return;
    // Once: a row that is removed after this stays away when the page is loaded again.
    sessionStorage.removeItem('refused');
    repeats().forEach(function (repeat, i) {
        const kept = history.state.rows[i];
        rowsOf(repeat).forEach((row) => row.remove());
        kept.rows.forEach(function (fields) {
            addRow(repeat, Number(fields[0][0].match(/\d+/)[0]));
            fieldsOf(rowsOf(repeat).at(-1)).forEach((field, n) => { field.value = fields[n][1]; });
        });
        repeat.dataset.nextIndex = kept.next;
    });
})();

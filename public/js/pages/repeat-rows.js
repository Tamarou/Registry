// ABOUTME: Adds and removes the rows of a form: a press on [data-add-row] in a [data-repeat] clones its <template data-row>
// ABOUTME: to the end of its [data-rows], numbered from data-next-index, and [data-remove-row] removes its [data-row-item].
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

    function addRow(repeat) {
        const index = Number(repeat.dataset.nextIndex);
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
})();

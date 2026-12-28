// ABOUTME: The page editor's text box: asks before words that are not saved are left, goes to the line of a mistake,
// ABOUTME: and opens the help beside the box on a wide screen. Nothing depends on it: the form is a plain one.
(function () {
    const box = document.getElementById('source');
    if (!box) { return; }
    const barHeight = () => document.querySelector('.shell-bar').offsetHeight;

    // How high these words are in the box: a plain block of the same width and letters holds them. Firefox gives a copy of
    // the box the height of a part of its text.
    const heightOf = (words) => {
        const style = getComputedStyle(box);
        const block = document.createElement('div');
        block.textContent = words;
        for (const name of ['font-family', 'font-size', 'font-weight', 'letter-spacing', 'line-height', 'tab-size', 'padding-left', 'padding-right']) {
            block.style.setProperty(name, style.getPropertyValue(name));
        }
        const itself = { 'box-sizing': 'border-box', width: `${box.clientWidth}px`, 'white-space': 'pre-wrap', 'overflow-wrap': 'break-word' };
        for (const [name, value] of Object.entries(itself)) { block.style.setProperty(name, value); }
        document.body.append(block);
        const { height } = block.getBoundingClientRect();
        block.remove();
        return height;
    };

    // Selects these lines of the box, and brings the first of them into sight.
    const goTo = (from, to) => {
        const lines = box.value.split('\n');
        const above = lines.slice(0, from).map((line) => `${line}\n`).join('');
        const height = parseFloat(getComputedStyle(box).paddingTop) + heightOf(above);

        box.focus({ preventScroll: true });
        box.setSelectionRange(above.length, above.length + lines.slice(from, to + 1).join('\n').length);
        const show = () => {
            box.scrollTop = height - box.clientHeight / 3;
            const top = box.getBoundingClientRect().top + height - box.scrollTop;
            if (top < barHeight() || top > window.innerHeight - 100) { window.scrollBy(0, top - window.innerHeight / 3); }
        };
        show();

        // Firefox brings a new selection into sight by itself a moment later, to the edge of the window or below the bar.
        requestAnimationFrame(() => requestAnimationFrame(show));
    };

    // Makes a button of the line of each mistake. The text that came with the page is the one that was read. When lines were
    // added or taken out since, the line with the same words that is nearest is meant.
    const read = box.defaultValue.split('\n');
    for (const line of document.querySelectorAll('.page-errors [data-line]')) {
        const [from, to] = [line.dataset.line - 1, line.dataset.to - 1];
        const button = document.createElement('button');
        button.type = 'button';
        button.className = 'btn-link';
        button.textContent = line.textContent;
        button.addEventListener('click', function () {
            const now = box.value.split('\n');
            let at = Math.min(from, now.length - 1);
            now.forEach((words, i) => {
                if (words === read[from] && (now[at] !== read[from] || Math.abs(i - from) < Math.abs(at - from))) { at = i; }
            });
            goTo(at, at + to - from);
        });
        line.replaceWith(button);
    }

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
            preview.style.scrollMarginTop = `calc(${barHeight()}px + var(--space-3))`;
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

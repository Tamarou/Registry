// ABOUTME: The page editor's text box: asks before words that are not saved are left, tells a preview's mistakes above the box, goes to
// ABOUTME: the line of a mistake, and opens the help beside the box on a wide screen. Nothing depends on it: the form is a plain one.
(function () {
    const box = document.getElementById('source');
    if (!box) { return; }
    const barHeight = () => document.querySelector('.shell-bar').offsetHeight;

    // Below the bar, whose height depends on the menu.
    const showBelowBar = (node) => {
        node.style.scrollMarginTop = `calc(${barHeight()}px + var(--space-3))`;
        node.scrollIntoView();
    };

    // Selects these lines of the box, and brings the first of them into sight. A copy of the box with the lines above says
    // how high they are, because a long line takes more than one row.
    const goTo = (from, to) => {
        const lines = box.value.split('\n');
        const above = lines.slice(0, from).map((line) => `${line}\n`).join('');
        const copy = box.cloneNode();
        copy.removeAttribute('id');
        copy.removeAttribute('name');
        copy.rows = 1;
        copy.value = above;
        box.after(copy);
        const { lineHeight, paddingBottom } = getComputedStyle(box);
        const height = copy.scrollHeight - parseFloat(lineHeight) - parseFloat(paddingBottom);
        copy.remove();

        box.focus({ preventScroll: true });
        box.setSelectionRange(above.length, above.length + lines.slice(from, to + 1).join('\n').length);
        box.scrollTop = height - box.clientHeight / 3;
        const top = box.getBoundingClientRect().top + height - box.scrollTop;
        if (top < barHeight() || top > window.innerHeight - 100) { window.scrollBy(0, top - window.innerHeight / 3); }
    };

    // Makes a button of the line of each mistake in here. The text of now is the one that was read. When lines were added or
    // taken out since, the line with the same words that is nearest is meant.
    const addButtons = (root) => {
        const read = box.value.split('\n');
        for (const line of root.querySelectorAll('.page-errors [data-line]')) {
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
    };
    addButtons(document);

    // Preview is asked for here, because nobody can look into its frame. The mistakes stand above the box, as after Save, and
    // anything else goes into the frame. Without an answer the browser sends the form itself.
    let frame = document.querySelector('.page-preview');
    let asking;
    const preview = async (button) => {
        asking?.abort();
        const mine = asking = new AbortController();
        let answer;
        try {
            const response = await fetch(button.formAction, { method: 'POST', body: new URLSearchParams(new FormData(box.form)), signal: mine.signal });
            answer = await response.text();
        } catch {
            if (mine.signal.aborted) { return; }
            isPlain = true;
            box.form.requestSubmit(button);
            return;
        }
        if (mine.signal.aborted) { return; }

        for (const list of document.querySelectorAll('[data-page-editor] .alert:has(> .page-errors)')) { list.remove(); }
        const mistakes = new DOMParser().parseFromString(answer, 'text/html').querySelector('[data-mistakes]');
        frame.hidden = Boolean(mistakes);
        if (mistakes) {
            mistakes.tabIndex = -1;
            document.querySelector('.page-editing').before(mistakes);
            addButtons(mistakes);
            showBelowBar(mistakes);
            mistakes.focus({ preventScroll: true });
            return;
        }

        // A new frame each time, or Back would go through all previews before it leaves this page.
        const next = frame.cloneNode();
        next.srcdoc = answer;
        frame.replaceWith(next);
        frame = next;
        showFrame();
    };

    // The frame is shown from now on. The stylesheet does it alone where the browser marks the field.
    // What was chosen and pressed is at the top, and the frame under it.
    const showFrame = () => {
        document.querySelector('.preview-was-asked')?.remove();
        showBelowBar(frame.closest('section'));
    };

    // The form that is sent leaves the page once. A link that is followed while it is on its way still asks.
    // Preview leaves nothing and saves nothing.
    let isSent = false;
    let isPlain = false;
    document.addEventListener('submit', function (event) {
        if (event.target !== box.form || event.defaultPrevented) { return; }
        if (event.submitter && event.submitter.formTarget === 'preview') {
            if (isPlain) {
                isPlain = false;
                frame.hidden = false;
                frame.removeAttribute('srcdoc');
                showFrame();
                return;
            }
            event.preventDefault();
            preview(event.submitter);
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

// ABOUTME: Workflow Progress Web Component for Registry workflow breadcrumb navigation.
// ABOUTME: Supports backward navigation, accessibility, and HTMX integration.

// Guard the entire block to prevent "already declared" errors on repeated script loads.
if (!customElements.get('workflow-progress')) {

class WorkflowProgress extends HTMLElement {
    constructor() {
        super();
        this.attachShadow({ mode: 'open' });
    }

    connectedCallback() {
        this.render();
        this.setupEventListeners();
    }

    static get observedAttributes() {
        return ['data-current-step', 'data-total-steps', 'data-step-names', 'data-step-urls', 'data-completed-steps'];
    }

    attributeChangedCallback() {
        if (this.shadowRoot) {
            this.render();
        }
    }

    get currentStep() {
        return parseInt(this.getAttribute('data-current-step') || '1');
    }

    get totalSteps() {
        return parseInt(this.getAttribute('data-total-steps') || '1');
    }

    get stepNames() {
        const names = this.getAttribute('data-step-names');
        return names ? names.split(',').map(name => name.trim()) : [];
    }

    get stepUrls() {
        const urls = this.getAttribute('data-step-urls');
        return urls ? urls.split(',').map(url => url.trim()) : [];
    }

    get completedSteps() {
        const completed = this.getAttribute('data-completed-steps');
        return completed ? completed.split(',').map(step => parseInt(step.trim())) : [];
    }

    render() {
        const style = document.createElement('style');
        style.textContent = `
                :host {
                    display: block;
                    margin: 1rem 0;
                    font-family: inherit;
                }

                .progress-container {
                    display: flex;
                    flex-wrap: wrap;
                    align-items: center;
                    gap: 0.75rem;
                    padding: 1.5rem;
                    background: var(--card-bg, rgba(255, 255, 255, 0.85));
                    color: var(--text-primary, #2a1b3d);
                    backdrop-filter: blur(10px);
                    border-radius: 1rem;
                    border: 2px solid var(--glow-color, rgba(255, 0, 255, 0.3));
                    box-shadow: 0 5px 15px rgba(0, 0, 0, 0.1);
                }

                .step {
                    display: flex;
                    align-items: center;
                    gap: 0.5rem;
                    flex-shrink: 0;
                    box-sizing: border-box;
                    max-width: 100%;
                    padding: 0.75rem 1rem;
                    border-radius: 50px;
                    transition: all 0.3s ease;
                    text-decoration: none;
                    color: inherit;
                    min-height: 2.5rem;
                    font-weight: 600;
                }

                .step:focus-visible {
                    outline: 2px solid var(--color-link, #8c2771);
                    outline-offset: 2px;
                }

                .step.completed {
                    background: var(--color-secondary, #2abfbf);
                    color: #1f0d35;
                    cursor: pointer;
                    box-shadow: 0 3px 10px rgba(42, 191, 191, 0.3);
                }

                .step.completed:hover {
                    transform: translateY(-2px);
                    box-shadow: 0 5px 15px rgba(42, 191, 191, 0.5);
                }

                .step.current {
                    background: var(--gradient-fill, linear-gradient(135deg, #4c3fb8 0%, #a3189a 50%, #0a6f7c 100%));
                    color: white;
                    font-weight: 700;
                    box-shadow: 0 5px 15px rgba(157, 78, 221, 0.4);
                    animation: pulse-glow 2s ease-in-out infinite;
                }

                @keyframes pulse-glow {
                    0%, 100% {
                        box-shadow: 0 5px 15px rgba(157, 78, 221, 0.4);
                    }
                    50% {
                        box-shadow: 0 5px 20px rgba(157, 78, 221, 0.6);
                    }
                }

                .step.upcoming {
                    background: rgba(157, 78, 221, 0.1);
                    color: var(--text-secondary, #44306e);
                    cursor: not-allowed;
                    opacity: 0.8;
                }

                .step-number {
                    display: flex;
                    align-items: center;
                    justify-content: center;
                    flex-shrink: 0;
                    width: 1.75rem;
                    height: 1.75rem;
                    border-radius: 50%;
                    background: rgba(255, 255, 255, 0.25);
                    font-size: 0.875rem;
                    font-weight: 700;
                }

                .step.completed .step-number {
                    background: rgba(255, 255, 255, 0.3);
                }

                .step.current .step-number {
                    background: rgba(255, 255, 255, 0.3);
                }

                .step.upcoming .step-number {
                    background: rgba(157, 78, 221, 0.15);
                }

                .step-name {
                    font-size: 0.875rem;
                    letter-spacing: 0.5px;
                }

                .separator {
                    width: 1.5rem;
                    height: 3px;
                    background: linear-gradient(90deg, rgba(157, 78, 221, 0.3) 0%, rgba(0, 255, 255, 0.3) 100%);
                    flex-shrink: 0;
                    border-radius: 2px;
                }

                .sr-only {
                    position: absolute;
                    width: 1px;
                    height: 1px;
                    padding: 0;
                    margin: -1px;
                    overflow: hidden;
                    clip: rect(0, 0, 0, 0);
                    white-space: nowrap;
                    border: 0;
                }

                @media (max-width: 640px) {
                    .progress-container {
                        padding: 1rem;
                        gap: 0.5rem;
                    }

                    .step {
                        padding: 0.5rem 0.75rem;
                    }

                    .step-name {
                        display: none;
                    }

                    .separator {
                        width: 0.75rem;
                    }
                }

                @media (max-width: 480px) {
                    .step-number {
                        width: 1.5rem;
                        height: 1.5rem;
                        font-size: 0.75rem;
                    }
                }
        `;

        const nav = document.createElement('nav');
        nav.className = 'progress-container';
        nav.setAttribute('role', 'navigation');
        nav.setAttribute('aria-label', 'Workflow progress');

        for (let i = 1; i <= this.totalSteps; i++) {
            nav.append(this.buildStep(i));

            // Add separator except after last step
            if (i < this.totalSteps) {
                const separator = document.createElement('div');
                separator.className = 'separator';
                separator.setAttribute('aria-hidden', 'true');
                nav.append(separator);
            }
        }

        this.shadowRoot.replaceChildren(style, nav);
    }

    // Step names and addresses are typed by a tenant's admin, so they go in as text and attribute
    // values, never as HTML.
    buildStep(i) {
        const stepName = this.stepNames[i - 1] || `Step ${i}`;
        const stepUrl = this.stepUrls[i - 1] || '';
        const isCompleted = this.completedSteps.includes(i) || i < this.currentStep;
        const isLink = isCompleted && this.isOnThisSite(stepUrl);

        let state = 'upcoming';
        let ariaLabel = `Upcoming step: ${stepName}`;
        if (isCompleted) {
            state = 'completed';
            ariaLabel = `Go to completed ${stepName}`;
        } else if (i === this.currentStep) {
            state = 'current';
            ariaLabel = `Current step: ${stepName}`;
        }

        const step = document.createElement(isLink ? 'a' : 'div');
        step.className = `step ${state}`;
        if (isLink) step.setAttribute('href', stepUrl);
        step.setAttribute('tabindex', isCompleted ? '0' : '-1');
        step.setAttribute('role', isLink ? 'link' : 'text');
        step.setAttribute('aria-label', ariaLabel);
        step.setAttribute('data-step', i);

        const number = document.createElement('span');
        number.className = 'step-number';
        number.setAttribute('aria-hidden', 'true');
        number.textContent = i;

        const name = document.createElement('span');
        name.className = 'step-name';
        name.textContent = stepName;

        const label = document.createElement('span');
        label.className = 'sr-only';
        label.textContent = ariaLabel;

        step.append(number, name, label);
        return step;
    }

    // Whether a step address is on this site. An empty or unreadable address is not, and neither
    // is a javascript: one, whose origin is never this page's.
    isOnThisSite(stepUrl) {
        if (!stepUrl) return false;
        try {
            return new URL(stepUrl, location.href).origin === location.origin;
        } catch {
            return false;
        }
    }

    setupEventListeners() {
        // Handle keyboard navigation
        this.shadowRoot.addEventListener('keydown', (e) => {
            if (e.key === 'Enter' || e.key === ' ') {
                const target = e.target;
                if (target.classList.contains('completed') && target.href) {
                    e.preventDefault();
                    window.location.href = target.href;
                }
            }
        });

        // Handle click events for better HTMX integration
        this.shadowRoot.addEventListener('click', (e) => {
            const target = e.target.closest('.step');
            if (target && target.classList.contains('completed') && target.href) {
                e.preventDefault();
                
                // Dispatch custom event for analytics/tracking
                this.dispatchEvent(new CustomEvent('workflow-navigation', {
                    detail: {
                        fromStep: this.currentStep,
                        toStep: parseInt(target.dataset.step),
                        stepName: target.querySelector('.step-name').textContent
                    },
                    bubbles: true
                }));

                window.location.href = target.href;
            }
        });
    }

    // Public API methods
    updateProgress(currentStep, completedSteps = []) {
        this.setAttribute('data-current-step', currentStep.toString());
        this.setAttribute('data-completed-steps', completedSteps.join(','));
    }

    setStepUrls(urls) {
        this.setAttribute('data-step-urls', urls.join(','));
    }

    setStepNames(names) {
        this.setAttribute('data-step-names', names.join(','));
    }
}

// Register the custom element (outer guard ensures we only reach here once)
customElements.define('workflow-progress', WorkflowProgress);

// Export for potential module usage
if (typeof module !== 'undefined' && module.exports) {
    module.exports = WorkflowProgress;
}

} // end: if (!customElements.get('workflow-progress'))
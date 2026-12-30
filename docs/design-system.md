# Registry Design System Specification

## 1. Color Palette

### CSS Custom Properties

```css
:root {
    /* Light Theme Colors */
    --bg-primary: #f0e6ff;        /* Primary background - Light purple */
    --bg-secondary: #fff5f5;      /* Secondary background - Light pink */
    --text-primary: #2a1b3d;      /* Primary text - Dark purple */
    --text-secondary: #44306e;    /* Secondary text - Medium purple */
    --accent-pink: #ff00ff;       /* Accent - Magenta */
    --accent-cyan: #00ffff;       /* Accent - Cyan */
    --accent-purple: #9d4edd;     /* Accent - Purple */
    --accent-blue: #7209b7;       /* Accent - Deep purple */

    /* Gradients */
    --gradient-1: linear-gradient(135deg, #667eea 0%, #ff00ff 50%, #00ffff 100%);
    --gradient-2: linear-gradient(45deg, #f093fb 0%, #f5576c 100%);

    /* Glassmorphism & Effects */
    --card-bg: rgba(255, 255, 255, 0.85);
    --glow-color: rgba(255, 0, 255, 0.3);
    --grid-color: rgba(157, 78, 221, 0.1);
}

[data-theme="dark"] {
    /* Dark Theme Colors */
    --bg-primary: #0a0014;        /* Primary background - Deep purple-black */
    --bg-secondary: #1a0829;      /* Secondary background - Purple-black */
    --text-primary: #ffffff;      /* Primary text - White */
    --text-secondary: #e0b3ff;    /* Secondary text - Light purple */
    --accent-pink: #ff00ff;       /* Accent - Magenta (unchanged) */
    --accent-cyan: #00ffff;       /* Accent - Cyan (unchanged) */
    --accent-purple: #c77dff;     /* Accent - Light purple */
    --accent-blue: #9d4edd;       /* Accent - Medium purple */

    /* Gradients (same for both themes) */
    --gradient-1: linear-gradient(135deg, #667eea 0%, #ff00ff 50%, #00ffff 100%);
    --gradient-2: linear-gradient(45deg, #f093fb 0%, #f5576c 100%);

    /* Glassmorphism & Effects */
    --card-bg: rgba(26, 8, 41, 0.85);
    --glow-color: rgba(255, 0, 255, 0.5);
    --grid-color: rgba(157, 78, 221, 0.2);
}
```

## 2. Typography System

### Font Families
```css
/* Primary Font Stack */
font-family: 'Segoe UI', system-ui, -apple-system, sans-serif;

/* Monospace Font (for branding/technical elements) */
font-family: 'Courier New', monospace;
```

### Font Sizes (Responsive)
```css
/* Hero Title */
font-size: clamp(2.5rem, 8vw, 5rem);

/* Section Titles */
font-size: 3rem;  /* Desktop */
font-size: 2rem;  /* Mobile (@media max-width: 768px) */

/* Subsection Titles */
font-size: 2.5rem;

/* Hero Subtitle */
font-size: 1.5rem;  /* Desktop */
font-size: 1.2rem;  /* Mobile */

/* Logo */
font-size: 1.8rem;

/* Feature Titles */
font-size: 1.5rem;

/* Button Text */
font-size: 1.2rem;  /* Large CTA */
font-size: 1rem;    /* Standard buttons */

/* Body Text */
font-size: 1rem;
line-height: 1.6;
```

### Text Styles
```css
/* Logo Style */
.logo-text {
    font-weight: bold;
    letter-spacing: 3px;
    text-transform: uppercase;
}

/* CTA Button Text */
.button-text-primary {
    font-weight: bold;
    text-transform: uppercase;
    letter-spacing: 2px;
}

/* Standard Button Text */
.button-text-secondary {
    font-weight: bold;
}
```

## 3. Component Patterns

### 3.1 Buttons

#### Primary CTA Button
```css
.cta-button {
    background: var(--gradient-1);
    color: white;
    border: none;
    padding: 1.2rem 3rem;
    font-size: 1.2rem;
    border-radius: 50px;
    cursor: pointer;
    font-weight: bold;
    text-transform: uppercase;
    letter-spacing: 2px;
    transition: all 0.3s ease;
    box-shadow: 0 10px 30px rgba(255, 0, 255, 0.3);
}

.cta-button:hover {
    transform: translateY(-3px);
    box-shadow: 0 15px 40px rgba(255, 0, 255, 0.5);
}
```

#### Secondary Submit Button
```css
.submit-button {
    background: var(--gradient-2);
    color: white;
    border: none;
    padding: 1rem 2rem;
    border-radius: 50px;
    font-size: 1rem;
    font-weight: bold;
    cursor: pointer;
    transition: all 0.3s ease;
}

.submit-button:hover {
    transform: scale(1.05);
    box-shadow: 0 10px 30px rgba(245, 87, 108, 0.5);
}
```

#### Icon Button (Theme Toggle)
```css
.icon-button {
    background: transparent;
    border: 2px solid var(--accent-purple);
    color: var(--accent-purple);
    padding: 0.5rem;
    border-radius: 50%;
    cursor: pointer;
    font-size: 1.2rem;
    transition: all 0.3s ease;
}

.icon-button:hover {
    background: var(--accent-purple);
    color: white;
    box-shadow: 0 0 20px var(--accent-purple);
}
```

### 3.2 Cards

#### Feature Card
```css
.feature-card {
    background: var(--card-bg);
    padding: 2rem;
    border-radius: 20px;
    border: 2px solid var(--glow-color);
    backdrop-filter: blur(10px);
    transition: all 0.3s ease;
}

.feature-card:hover {
    transform: translateY(-10px);
    box-shadow: 0 20px 40px var(--glow-color);
    border-color: var(--accent-cyan);
}
```

### 3.3 Forms

#### Input Field
```css
.form-input {
    padding: 1rem 1.5rem;
    border: 2px solid var(--accent-purple);
    background: var(--card-bg);
    color: var(--text-primary);
    border-radius: 50px;
    font-size: 1rem;
    transition: all 0.3s ease;
}

.form-input:focus {
    outline: none;
    border-color: var(--accent-cyan);
    box-shadow: 0 0 20px var(--accent-cyan);
}
```

### 3.4 Navigation

#### Fixed Navigation Bar
```css
.navbar {
    position: fixed;
    top: 0;
    width: 100%;
    padding: 1.5rem 2rem;
    background: var(--card-bg);
    backdrop-filter: blur(10px);
    z-index: 100;
    display: flex;
    justify-content: space-between;
    align-items: center;
    border-bottom: 2px solid var(--glow-color);
}
```

### 3.5 Text Effects

#### Gradient Text
```css
.gradient-text {
    background: var(--gradient-1);
    -webkit-background-clip: text;
    background-clip: text;
    -webkit-text-fill-color: transparent;
}

.gradient-text-alt {
    background: var(--gradient-2);
    -webkit-background-clip: text;
    background-clip: text;
    -webkit-text-fill-color: transparent;
}
```

### 3.6 Preview Frame

`page-preview` is the page editor's frame. It is as wide as its column and `80vh` high.
Its background is always `--color-white`, also in dark mode, because no script runs in
the frame and the page in it stays in light colours.

The frame is not shown before **Preview** was pressed. The hidden checkbox before it, of the
same form, tells the stylesheet: it is `:user-valid` once the form was sent, so no script is
needed.

```html
<input type="checkbox" class="preview-was-asked" form="page-form" hidden>
<iframe name="preview" title="Preview" sandbox="" class="page-preview"></iframe>
```

## 4. Layout System

### 4.1 Spacing Scale
```css
/* Padding/Margin Scale */
--space-xs: 0.5rem;
--space-sm: 1rem;
--space-md: 1.5rem;
--space-lg: 2rem;
--space-xl: 3rem;
--space-2xl: 4rem;
```

### 4.2 Container Widths
```css
.container {
    max-width: 1200px;
    margin: 0 auto;
    padding: 0 2rem;
}

.container-narrow {
    max-width: 600px;
}

.container-form {
    max-width: 500px;
}
```

### 4.3 Grid System
```css
.grid {
    display: grid;
    grid-template-columns: repeat(auto-fit, minmax(300px, 1fr));
    gap: 2rem;
}
```

### 4.4 Responsive Breakpoints

CSS is written base-first: the base rules are the phone, and `min-width`
layers add to them. There are two layers, and no `max-width` queries in new
CSS:

```css
/* Base: phones, under 768px. No query. */
.shell-bar { block-size: var(--shell-bar-height); }

/* Tablet and up */
@media (min-width: 768px) { /* the menu moves into the bar */ }

/* Desktop */
@media (min-width: 1280px) { /* more room, wider gutters */ }
```

The older sections of `app.css` still carry `max-width` queries (768px and
640px); they are retired with the layouts that use them. `t/css/shell.t`
holds the page shell (section 18) to these two layers, plus one query that
is not a width: `@media (scripting: none)`, which lays the phone's menu out
inline when there is no script to open the sheet. Because it is CSS, a phone
with script never shows the inline menu for a frame before the script runs.

### 4.5 Page Shell

Every page renders in one shell (`app.css` section 18, "PAGE SHELL"),
whoever is viewing: the tenant's people, its staff and the platform operator.

#### Anatomy

```html
<div class="shell">
  <a class="shell-skip" href="#main">Skip to content</a>
  <header class="shell-bar">
    <a class="shell-brand" href="<viewer's home>" data-brand>
      <img class="brand-logo" ... alt=""> <span class="brand-name">Display name</span>
    </a>
    <button type="button" class="shell-menu-button" aria-expanded="false" aria-controls="shell-sheet" hidden>Menu</button>
    <div class="shell-nav" id="shell-nav">
      <nav aria-label="Main">
        <details class="shell-group">
          <summary>Group label</summary>
          <ul>
            <li><a class="shell-link" href="/<slug>" aria-current="page">Entry</a></li>
          </ul>
        </details>
        <details class="shell-group">  <!-- the shell's own, last, for everyone signed in -->
          <summary>Account</summary>
          <ul>
            <li><a class="shell-link" href="/auth/register-passkey">Add a passkey</a></li>
            <li><button form="sign-out" class="shell-link">Sign out</button></li>
          </ul>
        </details>
      </nav>
    </div>
    <dialog class="shell-sheet" id="shell-sheet" aria-label="Menu">
      <button type="button" class="shell-sheet-close">Close</button>
    </dialog>
  </header>
  <main class="shell-main" id="main">...</main>
  <footer class="shell-footer">Powered by Registry</footer>
</div>
```

| Class | Role |
|-------|------|
| `.shell` | The page: a column at least the viewport's height |
| `.shell-bar` | Sticky top bar; at most 56px (`--shell-bar-height`) under 768px |
| `.shell-skip` | "Skip to content", the first stop for a keyboard: hidden until it has focus, it targets `#main` (the shell's main, or the workflow layout's) |
| `.shell-brand` | Logo and display name, linking to the viewer's home (`/` signed out); a long name is cut with an ellipsis. The logo's `alt` is empty, since the name follows it as text |
| `.shell-menu-button` | Opens the sheet; hidden from 768px, and without script |
| `.shell-nav` | The menu, plain navigation in the bar: inline from 768px; on a phone without script (`@media (scripting: none)`), on its own line in the bar, which grows to hold it and scrolls away with the page. On a phone with script it is hidden until Menu moves it into the sheet |
| `.shell-sheet` | A `<dialog>` that holds the menu only while it is open: `showModal()` fills the screen with it, and closing it (Close, Escape, an entry, or widening past 768px) puts the menu back in `.shell-nav`, so the inline menu is never announced as a dialog |
| `.shell-sheet-close` | Close, at the top of the modal sheet: the full-screen sheet has no backdrop to tap |
| `.shell-group` | A `<details>` per menu group, gathering every entry of that group where its name first appears: an accordion in the sheet, a dropdown from 768px |
| `.shell-link` | One menu entry, a link, or a button (Sign out, whose form stands after the page); `aria-current="page"` marks the current one with an accent bar |
| `.shell-offer` | One offer above the page, right after a sign-in by email: a labelled region with a sentence, a link and "Not now". Hidden until its script shows it |
| `.shell-main` | The page's content, centred, at most 1200px wide |
| `.shell-footer` | The footer line ("Powered by Registry" on tenant hosts) |

Every control in the bar and the sheet is a touch target of at least 44px
(`--shell-touch-target`). Code, `kbd` and `samp` text in `.shell-main` wraps
anywhere, so a long URL (the connected-apps connector URL) never widens the
page; so do the headings of `.shell-main`, the rows of a workflow's fieldset and
the subdomain preview, where a long name (a slug, a room named with a number)
would. Inside workflow fieldsets (`section[data-component="workflow-content"]`),
radio buttons and checkboxes keep their native size and sit inline beside
their labels.

Signed out, the bar holds the brand and a `.shell-link` to `/auth/login`
("Sign in") in place of the button and the sheet.

#### Using the shell

`templates/layouts/app.html.ep` renders the anatomy above; a page takes it
with `% layout 'app';`, a layout with `% extends 'layouts/app';`. Its
interface:

| Name | Kind | Effect |
|------|------|--------|
| `title` | stash | The page's name; `<title>` reads "title - display name" |
| `data_layout` | stash | `body[data-layout]`, `app` unless set; a layout extending the shell names itself |
| `enable_background_effects` | stash | The grid background and floating shapes behind the page |
| `no_container` | stash | The page in a bare `<main>`, full width, for pages that set their own width (storefronts) |
| `own_main` | stash | The page brings its own `<main>` (the workflow layout); the shell adds none |
| `no_offers` | stash | No offer above this page (the connector's consent) |
| `head` | content block | More `<head>`, after the stylesheets, the brand and the CSRF meta |
| `javascript` | content block | Scripts at the end of `<body>` |

A home's page shows no menu of its own: the bar already carries the viewer's
home menu. Nor does any other page carry a nav or brand bar of its own (a
storefront's fixed nav, a list of platform pages): a link it would hold
belongs in a home's menu or on a home panel.

The error pages render in the shell too, so its lookups (the viewer's home,
the menu, the host's tenant) fail soft: each failure is logged and the bar
falls back to `/`, only the group Account and the platform's host, and the brand to the
tenant's or the platform's name. A request whose database errors still gets
its 500 page in the shell.

The menu is `templates/layouts/_menu.html.ep`, which reads the `home_menu`
helper. `public/js/components/nav-sheet.js` drives the sheet: it removes the
server-rendered `open`, shows the Menu and Close buttons, opens the sheet with
`showModal()` and keeps `aria-expanded` in step, closes it on Close, Escape, a
backdrop click or an entry click, and returns focus to the button. From 768px
it keeps one dropdown open at a time and closes it on Escape or a click
elsewhere. Without script the sheet stays open and the menu renders inline.

The trade-off of hiding the phone's menu in CSS: under 768px with scripting
on, the menu is reachable only through nav-sheet.js. If the script fails to
load, throws, or finds no `showModal()`, `.shell-nav` stays hidden and the
Menu button stays `hidden`, so the phone shows no menu at all (the brand still
links home). The choice buys a first frame with no inline menu on every phone
whose script works.

#### Breakpoints

- **Base (under 768px):** a slim bar with the brand and the Menu button; the
  menu is the full-screen sheet.
- **768px:** the Menu button goes; the groups sit in the bar as dropdowns.
- **1280px:** wider gutters in the bar and the main column.

#### Brand tokens

The shell uses tokens only (no colour literals), so it follows both schemes
and the host tenant's brand without any per-tenant CSS. A tenant's brand
(`templates/brand/_head.html.ep`) overrides:

- `--color-primary`: the accent, used for fills and borders (the Menu button's
  outline, the current entry's bar, focus rings). It carries white text at
  4.5:1 in both schemes.
- `--color-link` in the dark scheme only: the lighter accent variant, used for
  the menu's link text there.

Everything else (`--bg-primary`, `--card-bg`, `--text-primary`,
`--color-border`, `--glow-color`) comes from the scheme.

#### The menu comes from the viewer's home

The menu is not written into the layout. It is the `menu` in the metadata of
the viewer's home (the workflow whose `home_for` names the viewer), each entry a plain link to `/<slug>`, shown only if
`may_start_workflow` admits the viewer. Configuration can hide and arrange
entries but never grant one. A page never adds its own links to the bar; a page
that needs one belongs in a home's menu. The one group that is not from a home is
Account (Add a passkey, Sign out): the layout writes it last, for everyone who is
signed in, whatever their home lists. `public/js/sign-out.js` makes a page that the
browser kept for Back ask the server again once its person has signed out.

## 5. Animation & Effects

### 5.1 Keyframe Animations

#### Glow Pulse
```css
@keyframes glow-pulse {
    0%, 100% { filter: drop-shadow(0 0 20px var(--glow-color)); }
    50% { filter: drop-shadow(0 0 40px var(--glow-color)); }
}
```

#### Grid Movement
```css
@keyframes grid-move {
    0% { transform: translate(0, 0); }
    100% { transform: translate(50px, 50px); }
}
```

#### Float Animation
```css
@keyframes float-1 {
    0%, 100% { transform: translate(0, 0) rotate(0deg); }
    50% { transform: translate(100px, -50px) rotate(180deg); }
}

@keyframes float-2 {
    0%, 100% { transform: translate(0, 0) rotate(0deg); }
    50% { transform: translate(-80px, 30px) rotate(-180deg); }
}
```

### 5.2 Transitions
```css
/* Standard transition */
transition: all 0.3s ease;

/* Theme transition */
transition: background 0.3s ease, color 0.3s ease;
```

### 5.3 Hover Effects
```css
/* Lift effect */
.hover-lift:hover {
    transform: translateY(-10px);
}

/* Scale effect */
.hover-scale:hover {
    transform: scale(1.05);
}

/* Glow effect */
.hover-glow:hover {
    box-shadow: 0 20px 40px var(--glow-color);
}
```

## 6. Background Effects

### 6.1 Grid Background
```css
.grid-background {
    position: fixed;
    top: 0;
    left: 0;
    width: 100%;
    height: 100%;
    background-image:
        linear-gradient(var(--grid-color) 1px, transparent 1px),
        linear-gradient(90deg, var(--grid-color) 1px, transparent 1px);
    background-size: 50px 50px;
    z-index: -2;
    animation: grid-move 20s linear infinite;
}
```

### 6.2 Floating Shapes
```css
.floating-shape {
    position: absolute;
    opacity: 0.3;
}

.shape-blob {
    background: var(--gradient-1);
    border-radius: 30% 70% 70% 30% / 30% 30% 70% 70%;
}

.shape-triangle {
    background: var(--gradient-2);
    clip-path: polygon(50% 0%, 0% 100%, 100% 100%);
}
```

## 7. Glassmorphism Effects

### Glass Card
```css
.glass-card {
    background: var(--card-bg);
    backdrop-filter: blur(10px);
    border: 2px solid var(--glow-color);
    border-radius: 20px;
}
```

## 8. Usage Guidelines

### Component Hierarchy
1. **Primary Actions**: Use `cta-button` with `--gradient-1`
2. **Secondary Actions**: Use `submit-button` with `--gradient-2`
3. **Tertiary Actions**: Use transparent buttons with borders

### Color Application
- **Backgrounds**: Use `--bg-primary` for main sections, `--bg-secondary` for alternating sections
- **Text**: Use `--text-primary` for headers, `--text-secondary` for body text
- **Accents**: Use sparingly for interactive elements and highlights

### Accessibility Considerations
1. **Color Contrast**: Ensure minimum WCAG AA compliance (4.5:1 for normal text, 3:1 for large text)
2. **Focus States**: All interactive elements must have visible focus indicators
3. **Keyboard Navigation**: All interactive elements must be keyboard accessible
4. **Screen Readers**: Use semantic HTML and ARIA labels where necessary

### Page Content Rules
1. The workflow layout prints the page `<h1>` from `title`; do not repeat it in a step template. The shell (`layouts/app`) prints no heading, so a page in it prints its own `<h1>`, and leaves it out when it is asked for as an HTMX fragment to be embedded as a home panel.
2. Body text and backgrounds come from tokens (`--text-primary`, `--bg-primary`, `--card-bg`). Never hard-code colors.
3. Text colors on tinted surfaces use `--color-{success,danger,warning,info}-text`; links use `--color-link` / `--color-link-hover`; gradient text uses `--gradient-text`, gradient button fills use `--gradient-fill`. These meet AA in both themes.
4. A bare `.card` (no `.card-header`/`.card-body`/`.card-footer`) gets padding automatically; siblings inside `.card` and `main` get flow spacing.
5. `.form-group > label` and its direct input/select/textarea are styled; use `.form-actions` for button rows and `.form-help` for hints.
6. Pages use the section 17 classes in `app.css` (`stat-card`, `dashboard-card`, `admin-table`, `item-list`, `status-pill`, `empty-state`, ...). Tailwind-style utility classes do not exist here.
7. `t/playwright/ui-walkthrough.spec.js` checks contrast (AA), phone overflow, focus outlines and theme-before-paint for every page in both themes at 375x812 and 1280x800. Add new pages to its list.

### Responsive Design Patterns
1. **Mobile-First**: Start with mobile layout and enhance for larger screens
2. **Fluid Typography**: Use `clamp()` for responsive font sizes
3. **Flexible Grids**: Use `auto-fit` and `minmax()` for responsive grids
4. **Touch Targets**: Minimum 44x44px for mobile touch targets

## 9. Implementation Examples

### Basic Page Template
```html
<body>
    <!-- Background Effects -->
    <div class="grid-background"></div>
    <div class="floating-shapes">
        <div class="shape shape-blob"></div>
        <div class="shape shape-triangle"></div>
    </div>

    <!-- Navigation -->
    <nav class="navbar">
        <div class="logo gradient-text">Registry</div>
        <div class="nav-buttons">
            <!-- Navigation items -->
        </div>
    </nav>

    <!-- Main Content -->
    <main>
        <section class="hero">
            <h1 class="gradient-text">Title</h1>
            <p class="hero-subtitle">Subtitle</p>
            <button class="cta-button">Action</button>
        </section>

        <section class="features">
            <div class="container">
                <div class="grid">
                    <div class="feature-card">
                        <!-- Card content -->
                    </div>
                </div>
            </div>
        </section>
    </main>

    <!-- Footer -->
    <footer>
        <!-- Footer content -->
    </footer>
</body>
```

### Theme Toggle Implementation
`/public/js/theme.js` is loaded by the shell (`layouts/app`, which every page renders in) as a blocking script in `<head>`, before the stylesheets. It sets `data-theme` on `<html>` before first paint (no flash): the saved `localStorage` `theme` if there is one, otherwise `prefers-color-scheme`, with light as the fallback only when JS or `matchMedia` is unavailable. It follows system changes while no choice is saved, and defines `toggleTheme()`, which saves the choice. Never put `data-theme` on `<body>`.

The shell carries no toggle button, so a viewer's theme follows the system
until a page calls `toggleTheme()`.

```html
<script src="/js/theme.js"></script>
```

## 10. Design Tokens Summary

### Border Radius
- **Buttons**: 50px (pill shape)
- **Cards**: 20px
- **Icons**: 50% (circular)

### Shadows
- **Default**: `0 10px 30px rgba(255, 0, 255, 0.3)`
- **Hover**: `0 15px 40px rgba(255, 0, 255, 0.5)`
- **Glow**: `0 0 20px var(--accent-color)`

### Blur Effects
- **Backdrop**: `blur(10px)`

### Opacity
- **Background Shapes**: 0.3
- **Glass Cards**: 0.85

## 11. CSS File Structure & Organization

The Registry design system is consolidated into two CSS files:

### File Import Order
```html
<!-- The shell (layouts/app) loads these on every page -->
<link rel="stylesheet" href="/css/theme.css">
<link rel="stylesheet" href="/css/app.css">
```

### File Responsibilities

#### `/public/css/theme.css`
- CSS custom properties (design tokens): colors, typography, spacing, shadows, radii, transitions
- Light and dark theme definitions (`[data-theme="dark"]`)
- Vaporwave accent tokens and landing page aliases
- Base reset and typography (html, body, headings, links)
- Keyframe animations (glow-pulse, grid-move, float, spin, pulse)
- Background effects (grid background, floating shapes, noise texture)
- Accessibility (`.sr-only`)
- HTMX loading state
- Responsive animation adjustments

#### `/public/css/app.css`
- Layout containers (`.container`, `.container-sm`, `.container-md`, `.container-lg`)
- Landing page components (`.landing-page`, `.landing-hero`, `.landing-features`, `.landing-feature-card`)
- What an admin writes in any other page (`.page-content`), and its heading (`.page-heading`)
- Less space around a landing page's section (`.landing-features.is-compact`) and above its button (`.landing-cta-container.is-close`)
- The lists that filter programs (`.program-filters`, `.program-filters-label`)
- The elements of platform web components that hold sections (`family-home`, `offer-choice`, `offer-take-back`, `program-list`), shown as blocks
- Buttons (`.btn`, `.landing-cta-button`, `[data-variant]` buttons)
- Cards (`.card`, `.landing-feature-card`)
- Forms (inputs, selects, textareas, labels, help text)
- Workflow components (`[data-component="workflow-*"]`)
- State classes scripts toggle (`.hidden`, `.loading`, `.error`, `.success`)
- Admin, teacher and parent page components (section 17)
- The page shell (section 18)
- Responsive breakpoints (mobile, tablet, desktop)

### Key Rule: Never Use Tailwind Classes

Templates must use the design system classes and CSS custom properties defined in these files. **Do not use Tailwind-style utility classes** like `bg-white`, `text-gray-900`, `rounded-lg`, etc. -- they do not exist in our CSS and will render as nothing.

Instead:
- Use `.card` instead of `bg-white rounded-lg shadow-md`
- Use `.btn` with `data-variant` instead of `bg-green-600 text-white px-4 py-2 rounded`
- Use `.container` instead of `container mx-auto px-4`
- Use CSS custom properties (`var(--color-text-primary)`) for colors
- Use `.landing-feature-card` for feature cards on landing pages

## 12. Extended Design Tokens

### Semantic Color Palette
```css
:root {
    --color-primary: #BF349A;    /* Magenta for primary actions */
    --color-secondary: #2ABFBF;  /* Cyan for secondary actions */
    --color-success: #29A6A6;    /* Teal */
    --color-warning: #BF349A;    /* Magenta */
    --color-danger: #8C2771;     /* Deep purple */
    --color-info: #2ABFBF;       /* Cyan */
}
```

### Complete Spacing Scale
```css
:root {
    --space-0: 0;
    --space-1: 0.25rem;   /* 4px */
    --space-2: 0.5rem;    /* 8px */
    --space-3: 0.75rem;   /* 12px */
    --space-4: 1rem;      /* 16px */
    --space-5: 1.25rem;   /* 20px */
    --space-6: 1.5rem;    /* 24px */
    --space-7: 1.75rem;   /* 28px */
    --space-8: 2rem;      /* 32px */
    --space-10: 2.5rem;   /* 40px */
    --space-12: 3rem;     /* 48px */
    --space-16: 4rem;     /* 64px */
    --space-20: 5rem;     /* 80px */
    --space-24: 6rem;     /* 96px */
}
```

### Complete Typography Scale
```css
:root {
    /* Font Sizes */
    --font-size-xs: 0.75rem;    /* 12px */
    --font-size-sm: 0.875rem;   /* 14px */
    --font-size-base: 1rem;     /* 16px */
    --font-size-lg: 1.125rem;   /* 18px */
    --font-size-xl: 1.25rem;    /* 20px */
    --font-size-2xl: 1.5rem;    /* 24px */
    --font-size-3xl: 1.875rem;  /* 30px */
    --font-size-4xl: 2.25rem;   /* 36px */
    --font-size-5xl: 3rem;      /* 48px */

    /* Font Weights */
    --font-weight-normal: 400;
    --font-weight-medium: 500;
    --font-weight-semibold: 600;
    --font-weight-bold: 700;

    /* Line Heights */
    --line-height-tight: 1.25;
    --line-height-normal: 1.5;
    --line-height-relaxed: 1.75;
}
```

### Shadow System
```css
:root {
    --shadow-sm: 0 1px 2px 0 rgb(0 0 0 / 0.05);
    --shadow-base: 0 1px 3px 0 rgb(0 0 0 / 0.1), 0 1px 2px -1px rgb(0 0 0 / 0.1);
    --shadow-md: 0 4px 6px -1px rgb(0 0 0 / 0.1), 0 2px 4px -2px rgb(0 0 0 / 0.1);
    --shadow-lg: 0 10px 15px -3px rgb(0 0 0 / 0.1), 0 4px 6px -4px rgb(0 0 0 / 0.1);
    --shadow-xl: 0 20px 25px -5px rgb(0 0 0 / 0.1), 0 8px 10px -6px rgb(0 0 0 / 0.1);
}
```

### Border Radius Scale
```css
:root {
    --radius-none: 0;
    --radius-sm: 0.125rem;   /* 2px */
    --radius-base: 0.25rem;  /* 4px */
    --radius-md: 0.375rem;   /* 6px */
    --radius-lg: 0.5rem;     /* 8px */
    --radius-xl: 0.75rem;    /* 12px */
    --radius-2xl: 1rem;      /* 16px */
    --radius-full: 9999px;
}
```

### Transition Speeds
```css
:root {
    --transition-fast: 150ms ease-in-out;
    --transition-base: 250ms ease-in-out;
    --transition-slow: 350ms ease-in-out;
}
```

## 13. Workflow-Specific Components

### Workflow Layout
```css
body[data-layout="workflow"] {
    /* Workflow-specific styling */
    background: var(--bg-primary);
}

/* Background grid effect for workflows */
body[data-layout="workflow"]::before {
    content: '';
    position: fixed;
    top: -50px;
    left: -50px;
    width: calc(100% + 50px);
    height: calc(100% + 50px);
    background-image:
        linear-gradient(var(--grid-color) 1px, transparent 1px),
        linear-gradient(90deg, var(--grid-color) 1px, transparent 1px);
    background-size: 50px 50px;
    z-index: -2;
    animation: grid-move 20s linear infinite;
}

/* Floating shape for workflows */
body[data-layout="workflow"]::after {
    content: '';
    position: fixed;
    width: 300px;
    height: 300px;
    background: var(--gradient-1);
    border-radius: 30% 70% 70% 30% / 30% 30% 70% 70%;
    animation: float-subtle 25s infinite ease-in-out;
    opacity: 0.15;
    z-index: -1;
}
```

### Workflow Components
```css
/* Workflow Header */
header[data-component="workflow-header"] {
    text-align: center;
    margin-bottom: 2rem;
    padding: 2rem;
    background: var(--card-bg);
    backdrop-filter: blur(10px);
    border-radius: 20px;
}

/* Workflow Content Section */
section[data-component="workflow-content"] {
    background: var(--card-bg);
    backdrop-filter: blur(10px);
    border-radius: 20px;
    border: 2px solid var(--glow-color);
    padding: 2rem;
    margin-bottom: 2rem;
}

/* Workflow Navigation Footer */
footer[data-component="workflow-navigation"] {
    display: flex;
    justify-content: space-between;
    gap: 1rem;
    padding: 1.5rem;
    background: var(--card-bg);
    backdrop-filter: blur(10px);
    border-radius: 20px;
}

/* Workflow container */
div[data-component="workflow-container"] {
    max-width: 800px;
    margin: 0 auto;
    padding: 2rem;
}
```

### Workflow Form Elements
```css
/* Inputs within workflow content */
section[data-component="workflow-content"] input[type="text"],
section[data-component="workflow-content"] input[type="email"],
section[data-component="workflow-content"] input[type="tel"],
section[data-component="workflow-content"] input[type="date"] {
    width: 100%;
    padding: 1rem 1.5rem;
    border: 2px solid var(--accent-purple);
    background: var(--card-bg);
    color: var(--text-primary);
    border-radius: 50px;
    font-size: 1rem;
    transition: all 0.3s ease;
}

section[data-component="workflow-content"] textarea {
    border-radius: 1rem; /* Less rounded than text inputs */
}

section[data-component="workflow-content"] select {
    border-radius: 50px;
    padding-right: 2.5rem; /* Space for dropdown arrow */
}
```

## 14. HTMX Integration Patterns

### Loading States
```css
/* Disable interaction during HTMX requests */
.htmx-request section[data-component="workflow-content"] {
    opacity: 0.6;
    pointer-events: none;
}

/* Show loading indicators during requests */
.htmx-indicator {
    display: none;
}
.htmx-request .htmx-indicator {
    display: flex;
    justify-content: center;
    align-items: center;
}

/* Spinner animation for loading */
.spinner {
    border: 3px solid var(--glow-color);
    border-top-color: var(--accent-purple);
    border-radius: 50%;
    width: 40px;
    height: 40px;
    animation: spin 1s linear infinite;
}

@keyframes spin {
    0% { transform: rotate(0deg); }
    100% { transform: rotate(360deg); }
}
```

### Swap Transitions
```css
/* Smooth transitions for HTMX content swaps */
.htmx-swapping {
    opacity: 0;
    transition: opacity var(--transition-base);
}

.htmx-settling {
    opacity: 1;
    transition: opacity var(--transition-base);
}
```

## 15. Utility Classes

There are none. `app.css` has no display, flex, spacing, text-colour or
background helpers (`.d-flex`, `.mt-4`, `.text-center`, `.bg-light`, ...):
pages style through the components above, the section 17 classes and the
shell. A state class a script toggles (`.hidden`, `.loading`, `.error`,
`.success`) lives in `app.css` section 14, and `.sr-only` in `theme.css`.
`t/unit/no-utility-classes.t` fails a template that uses one of the removed
helpers, or a script that toggles a class `app.css` does not define.

## 16. Web Components

The Registry system includes custom web components built with Web Components API.
They run in the browser. A *platform web component*, such as `program-list`, is something else: a part of a Markdown page whose HTML the server writes, described in [Pages in Markdown](architecture/pages.md#platform-web-components).

### Workflow Progress Component

Custom element: `<workflow-progress>`

#### Attributes
```html
<workflow-progress
    data-current-step="2"
    data-total-steps="5"
    data-step-names='["Info", "Payment", "Review", "Submit", "Complete"]'
    data-step-urls='["/step1", "/step2", "/step3", "/step4", "/step5"]'
    data-completed-steps='["1"]'>
</workflow-progress>
```

#### Features
- Shadow DOM encapsulation for style isolation
- Breadcrumb-style progress indicator
- Interactive navigation (click to visit completed steps)
- Keyboard accessible (Enter/Space for navigation)
- HTMX integration for seamless page navigation
- Responsive: hides step names on mobile devices
- Visual states: completed (✓), current (highlighted), upcoming

#### Internal Styling
```css
/* Defined within Shadow DOM */
.progress-step {
    display: flex;
    align-items: center;
    gap: 0.5rem;
}

.step-indicator.completed {
    background: linear-gradient(135deg, #29A6A6, #2ABFBF);
}

.step-indicator.current {
    background: linear-gradient(135deg, #667eea, #9d4edd);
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
```

#### Usage Example
```html
<!-- In workflow templates -->
<workflow-progress
    data-current-step="<%= $current_step %>"
    data-total-steps="<%= $total_steps %>"
    data-step-names='<%= $step_names_json %>'
    data-step-urls='<%= $step_urls_json %>'
    data-completed-steps='<%= $completed_steps_json %>'>
</workflow-progress>
```

## 17. Data Attribute Conventions

### Layout Control
```html
<!-- Activates workflow-specific styling -->
<body data-layout="workflow">

<!-- Controls color theme -->
<body data-theme="dark">  <!-- or "light" -->

<!-- Landing page theme override -->
<body data-landing-theme="dark">
```

### Component Identification
```html
<!-- Workflow components -->
<header data-component="workflow-header">
<section data-component="workflow-content">
<footer data-component="workflow-navigation">
<div data-component="workflow-container">

<!-- Progress tracking -->
<div data-component="workflow-progress">
```

### Button Variants
```html
<!-- Using data attributes for button styling -->
<button data-variant="primary">Primary Action</button>
<button data-variant="secondary">Secondary Action</button>
<button data-variant="success">Success</button>
<button data-variant="danger">Delete</button>
<button data-variant="outline">Outline</button>

<!-- Button sizes -->
<button data-size="sm">Small</button>
<button data-size="lg">Large</button>
<button data-size="xl">Extra Large</button>
```

### Asking Before a Risky Action
```html
<!-- Sent only after a yes -->
<form method="post" action="/admin/domains/42/remove" data-confirm="Remove domain example.com? This cannot be undone.">
  <button type="submit" disabled>Remove</button>
</form>
```

A form that needs a yes first carries its question in `data-confirm`. The shell's `confirm.js`
asks it when the form is submitted; a no sends nothing, by HTMX either. Write the
button `disabled`: `confirm.js` enables it, also in a form HTMX adds later, so if the script does
not load the action cannot be sent unasked. No page uses `onsubmit` or `onclick` for this.

### Sending a Form Once
```html
<form method="post" action="/auth/magic/code" data-send-once="Signing in…">
  <button type="submit" class="btn btn-primary">Sign in</button>
</form>
```

A browser drops the answer to a first press when a second follows. Where that answer matters, as the
session of a sign-in does, the form says in `data-send-once` what its button shows until the answer
is here, and the page loads `/js/send-once.js`. A second press then does nothing. The button works
again when the page comes back with Back, or when no answer came for half a minute.

## 18. Integration with Registry Application

### Current Implementation Status
The design system is **fully integrated** into Registry's Mojolicious templates:

- ✅ CSS files organized in `/public/css/`
- ✅ Base layouts include design system (`templates/layouts/`)
- ✅ Component classes applied throughout templates
- ✅ HTMX compatibility maintained
- ✅ Theme toggle implemented with system preference detection
- ✅ Web components deployed
- ✅ Responsive design patterns in use

### Template Integration Examples

#### Layout Integration
Every page renders in the shell, `templates/layouts/app.html.ep` (see "Page
Shell" in section 4.5): a page takes it with `% layout 'app';`. A workflow step
or landing page takes `% extends 'layouts/workflow';`, and the workflow layout
extends the shell. It names itself in `body[data-layout]`, brings its own
`<main>`, and wraps the page in the heading, the progress and the navigation:

```perl
# In templates/layouts/workflow.html.ep
% extends 'layouts/app', data_layout => 'workflow', own_main => 1;
% content_for head => begin
    <script src="<%= static_url %>/js/components/workflow-progress.js" defer></script>
% end
%# Only the page's own output reaches `content`, so the layout replaces it with what wraps it
% content_with content => begin
<main data-component="workflow-container">
    <header data-component="workflow-header">
        <h1><%= title || brand->{display_name} %></h1>
    </header>
    <workflow-progress data-current-step="..."></workflow-progress>
    <section id="workflow-content" data-component="workflow-content">
        <%= content %>
    </section>
    <footer data-component="workflow-navigation"><%= content 'navigation' %></footer>
</main>
% end
```

The head, the bar, the brand, the theme script, HTMX and the CSRF wiring are
the shell's, once. Under HTMX (`HX-Request: true`, not boosted and not a
history restore) neither `layout` nor `extends` applies, so a step answers with
its own fragment and no shell.

#### Workflow Template Example
```perl
# In templates/workflow/registration_step.html.ep
<div data-component="workflow-container">
    <header data-component="workflow-header">
        <h1 class="gradient-text"><%= $step_title %></h1>
        <p><%= $step_description %></p>
    </header>

    <workflow-progress
        data-current-step="<%= $current_step %>"
        data-total-steps="<%= $total_steps %>"
        data-step-names='<%= $step_names_json %>'
        data-step-urls='<%= $step_urls_json %>'
        data-completed-steps='<%= $completed_steps_json %>'>
    </workflow-progress>

    <section data-component="workflow-content">
        <form hx-post="<%= $next_step_url %>" hx-target="#workflow-container">
            <!-- Form fields -->
            <div class="htmx-indicator spinner"></div>
        </form>
    </section>

    <footer data-component="workflow-navigation">
        <button data-variant="outline" hx-get="<%= $prev_step_url %>">
            Previous
        </button>
        <button data-variant="primary" type="submit">
            Next Step
        </button>
    </footer>
</div>
```

#### HTMX Button Example
```html
<button class="cta-button"
        hx-post="/api/register"
        hx-target="#registration-form"
        hx-indicator="#spinner">
    Join Early Access
</button>
<div id="spinner" class="htmx-indicator spinner"></div>
```

## 12. Performance Considerations

1. **CSS Variables**: Use for dynamic theming without JavaScript overhead
2. **Animation Performance**: Use `transform` and `opacity` for GPU-accelerated animations
3. **Backdrop Filter**: May impact performance on lower-end devices, provide fallbacks
4. **Gradient Complexity**: Limit gradient stops for better rendering performance
5. **Font Loading**: Use system fonts to avoid external font loading delays
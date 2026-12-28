# Tenants edit their own pages in Markdown: design

Status: approved by perigrin, 2026-12-23, with photo upload on day one. Added the
same day, at perigrin's direction: a tenant's own styles, for the whole public
site, and themes with versions, so that a release never changes a tenant's site
unasked.

Base commit: `main` at a7c7395a.

Replaces one ruling in ADR 008: that only the platform operator may change a
template. The rest of ADR 008 stands.

## Intent

perigrin, 2026-12-23:

- "How can we make templates safer?"
- "We can build our own Perl template engine for markdown UI markdown syntax"
- "The tenants *must* be able to edit their own templates from day one"
- "We need to be able to embed web components into the markdown templates"
- "let's limit to platform managed widgets only initially"
- "Workflows tenants build is a day one target for templates … the 576 design
  needs the template work as a pre-condition"

A Registry template is `.ep`: Perl that runs on the server. All tenants share
one database role (ADR 006), so whoever can save one can read every tenant's
data. That is why saving is closed to tenants today. Tenants need a page format
that cannot run code, so that editing can be opened to them.

## Words used here

- **Page:** what a person sees at one address: a workflow step, a workflow's
  landing page, or a route-only page such as the domains page.
- **Page source:** the Markdown that describes a page's content.
- **Platform web component:** a named part Registry supplies, such as a program
  list. A tenant places it in a page with a named block and sets its options.
- **Tenant-built workflow:** one a tenant makes with the workflow builder.
- **Shipped page:** the version of a page that comes with Registry.
- **Contract:** what a page must contain, and may use, for its step to work.

"Day one" means before the first tenant other than the platform goes live.

## Goals

- A tenant's admin can change the words, order, headings and form fields of
  every page the tenant owns, and choose which platform web components appear
  and how.
- Nothing an admin can save runs code, on the server or in a browser.
- An admin cannot save a page that stops its step from working.
- A release never changes how a tenant's pages look or its workflows run until
  its admin says yes. An admin is asked, not left to find out.
- The platform edits its own pages the same way. It is a tenant.
- Every page works without JavaScript wherever it does today.
- A tenant can build a workflow, write its pages, open it to the people it is
  for, and read their answers.

## Non-goals

- **Components written by tenants.** Later, and only in a sandboxed frame. See
  "Later".
- **Loops, conditions or expressions in a page.** Platform web components do
  that work.
- **Pages outside a workflow.** A new page comes from building a workflow; one
  step is enough.
- **Changing a built workflow's steps.** Its pages can be edited at any time.
  Adding, removing or reordering steps comes later.
- **Styles inside a page source.** A page holds no CSS. A tenant's styles are in
  one stylesheet of its own. See "A tenant's own styles".
- **Changing what is in the frame around a page:** layout, menu, header and
  footer. A tenant can style them.
- **Emails.**
- **A visual editor.** Day one is a text box with a preview.

## Anti-goals

Any of these makes it a failure, even if it works:

- Text a tenant saved reaches the Perl template compiler by any path.
- A mistake in a page is silently dropped, so the author thinks it worked.
- A platform web component shows someone a record they could not otherwise see.
- An edited page takes registrations or payments but loses what was entered.
- A platform-only path appears for something a tenant also does.
- A release changes a tenant's site without asking, or mixes parts of two
  versions.
- A tenant's stylesheet locks its admin out, or hides what a family is agreeing
  to or paying.

## Approaches

**What can tenants write?**

1. **Markdown with platform web components (chosen).** Tenants control words,
   order, fields and platform web component settings. They cannot redesign the
   inside of a platform web component.
2. **Markdown with loops and conditions.** More control over how each record is
   shown. We would be building a programming language, and tenants would have to
   learn it.
3. **Sandbox the `.ep` templates we have.** Perl cannot be sandboxed reliably.

**Whose web components?**

1. **Registry's only (chosen: "platform managed widgets only initially").**
2. **Tenants' own as well.** A script on a page can do whatever the person
   viewing it can. A custom domain does not prevent that, because a tenant's
   public, sign-in, parent and admin pages share the one domain.

**How is a platform web component written?**

1. **As a named block (chosen by perigrin, 2026-12-23).** It looks like the form
   blocks, needs no quotes or closing tag, and a page then contains no HTML at
   all, so every piece of HTML can be refused.
2. **As an HTML tag.** Familiar to web developers, but the checker would have to
   tell allowed HTML from the rest.

**How do we add what Markdown UI's syntax lacks?**

1. **Extend the syntax (my call).** One source says everything about a field.
   Pages using our additions will not display properly in Markdown UI's tools.
2. **Keep it pure, with rules in a second file.** Tenants would edit two things
   that must agree.

## What a page looks like

````markdown
# Spring classes at {{tenant.name}}

Wear clothes that can get messy!

``` program-list
# Open for registration
location main-studio
```
````

A form page, here the location form:

````markdown
## Add a location

``` form location "Continue"
text-input name "Name" required=yes
select time_zone @time_zones label="Time zone" required=yes
text-input street_address "Street"
number-input capacity "Capacity" min=1
```
````

There are three things beyond ordinary Markdown.

### 1. Values

`{{tenant.name}}` inserts one value. The page's contract lists the names it may
use; an unknown name is an error on saving. A value is always inserted as text,
never as Markdown or HTML. It works in text, link text, a photo's description,
and the heading and text options of a platform web component. It cannot be used
in a form or in a link's address.

### 2. Form blocks

A block named `form` holds a form: its id and button text on the first line,
then one field per line. A block named `markdown-ui-widget`, which is Markdown
UI's own name for these, is accepted too and holds the same thing as they write
it, including as JSON. That keeps text copied from their tools working. We
accept their syntax for `form`, `text-input`, `button-group`, `select`,
`select-multi` and `slider`. `button-group` becomes radio buttons. Their charts,
quizzes and questions are refused with a message that says Registry does not
support them.

We add:

| Need | Written as |
|---|---|
| A rule or label | `key=value` after the positional parts: `required=yes`, `min=1`, `max=12`, `step=0.5`, `maxlength=80`, `label="Time zone"`, `help="..."` |
| A choice whose label and saved value differ | `[mon="Monday" tue="Tuesday"]` |
| Choices from the tenant's records | `@time_zones`, `@locations`; the contract lists the names |
| More kinds of field | `textarea`, `number-input`, `email-input`, `tel-input`, `date-input`, `time-input`, `datetime-input`, `checkbox`, `file-input` |

Rules:

- `key=value` is always ours. Their syntax gives `=` no meaning, so we read an
  unquoted word containing `=` differently, and refuse unquoted text as below.
- JSON takes the same keys. A key we do not know is an error.
- **Text that does not follow a key is always in quotes:** a label, a placeholder, the default of a text field
  and the button. Markdown UI lets one word go without, and then `text-input
  First Name` is a field named First with the label Name. (My call, 2026-12-24.
  Every example of theirs has the quotes.)
- **A field that does not parse is an error naming its line.** Markdown UI
  silently drops it.
- A field with no label is an error. Their short form has no place for one on
  `select`, `select-multi`, `button-group` and `slider`, which is why `label=` exists. A block
  copied from their tools may need a label added.
- **A field on its own, outside a form, is an error** that says to put it in one.
  Their tools allow it, because a script reports each change. Ours has nowhere to
  send the answer. (My call, 2026-12-24.)
- The server fills in what the author must not control: where the form posts,
  its CSRF token, hidden values the step needs, and whatever the person already
  entered. A saved answer wins over a default.
- Each field shows its own error, and the form shows a summary.
- Rules in a page are for the person filling it in. **The step still checks
  every answer**, exactly as now. Removing `min=1` from a page does not let a
  zero through.

**Beside the Markdown UI specification** (version 0.4, alpha, 12 January 2026,
<https://markdown-ui.com/spec/>, which perigrin pointed to on 2026-12-24):

| Theirs | Ours |
|---|---|
| Extra properties and extra widget types are allowed (7.1, 7.2) | This is what our `key=value` rules and extra kinds of field are |
| A conformant parser supports every standard widget, charts and quizzes included (9.1) | We refuse those, so Registry never claims to conform |
| Blocks become `<markdown-ui-widget>` tags holding encoded JSON, drawn by a script (3.3) | The server writes ordinary HTML form fields, so a form works without JavaScript |
| A widget reports each change as a browser event (4) | A form is posted, as every workflow step expects |
| A block that is not valid is shown as code (6.3) | Saving is refused, with the line and the reason |
| An id may be left out and is made up (3.2) | A field must have one, because it names the answer |

### 3. Platform web component blocks

```` markdown
``` program-list
# Open for registration
location main-studio
```
````

- The word after the backticks names the platform web component.
- A line starting with `# ` is its heading. There can be one, and it is plain
  text. The component picks the heading level that fits the page.
- Every other line is an option: its name, a space, then its value, which runs
  to the end of the line. Quotes are not needed. Straight ones around the whole
  value are not part of it.
- Every option can be left out unless the component says it is required. A block
  with none is just its name.
- An unknown name or option is an error, with the nearest known one suggested. A
  block with no name is ordinary preformatted text.

**Raw HTML is refused,** including comments, `<script>`, `<style>` and
`<iframe>`. This is a deliberate departure from Markdown: CommonMark allows raw
HTML, so a valid Markdown document can be refused here. Pages are CommonMark
without raw HTML, and the editor says so. The error names the line and suggests
a platform web component where one fits. HTML inside a code span or code block
is text and is fine. The browser still receives a real web component: the server
writes the `<program-list>` tag.

**A numbered list that would show other numbers than were typed is refused.**
Markdown keeps only the first number and counts up from it, so `12. June` and
`19. June` would show 12 and 13. The error names the first such line. Numbers in
order are fine, and so is `1.` or `0.` on every line. Any other number on every
line is an error, because `12. June` and `12. July` would show 12 and 13 too.

Links and images:

- A link may go to a relative address, `https`, `http`, `mailto` or `tel`.
  Anything else, such as `javascript:`, is an error. So is an address that starts
  with `//` or `www.`, and a link with no words.
- An image must be one of the tenant's own photos. See "Photos".

## Platform web components

Each platform web component is a Registry class that declares:

- its **name** and a sentence for the editor's list;
- its **options**, each with a type: text, number, yes/no, one of a fixed set,
  or one of the tenant's records by its slug. No option takes HTML, an address,
  a style, or an event such as `onclick`;
- **who may see it**, by role;
- **how it gets its data**, through DAO methods and the request's own tenant and
  person. SQL stays in the DAO layer;
- its **server HTML**, from an `.ep` file shipped with Registry;
- its **script**, if any, as a file Registry serves.

Rules:

- **The server puts real HTML inside the tag it writes.** The script improves
  it. This keeps pages working without JavaScript and lets the Claude connector
  read them.
- **A platform web component checks the person itself,** every time. Placing an
  admin-only platform web component on the public home page shows visitors
  nothing.
- **Form fields inside a platform web component are in the ordinary page,** not
  a shadow root, so they submit normally.
- **A record that has since been deleted** makes the platform web component show
  nothing to visitors. The editor lists the page as needing attention.
- Scripts build text as text, never by joining HTML strings. Two
  existing components break this rule. `workflow-progress` is fixed first;
  `form-builder`, which nothing uses, is deleted (perigrin, 2026-12-23).

**Every converted page starts simple.** A complicated part of a page, such as
the checkout cart or an admin chart, moves whole into one platform web
component. It can be split into smaller platform web components later, when a
tenant asks. This is what makes converting every page practical.

## Contracts

A page's contract is code, kept by page name (`location-management/details`),
not by step class: some classes serve several pages, and steps on the plain base
class have no class of their own to hold one. It lists:

- the values and named lists the page may use;
- the platform web components it may use beyond the general ones;
- **every field its step reads,** each marked required or optional;
- the platform web components it **must** have. The payment page must keep the
  payment component, and the checkout must keep the agreement;
- any fixed text it must show, such as the price. That comes from a platform web
  component, so the tenant cannot reword what Registry has to say exactly.

A field the step does not read is an error on saving, because its answer would
be lost.

**Leaving out an optional field must not erase what is stored.** Some steps
treat a missing answer as a blank one: the location step rebuilds the whole
address from what was sent. So before the step runs, the server fills in the
current value of any optional field the page did not show. For a new record that
is blank. The form carries a signed note of which page version it came from, so
an edit saved while someone is filling in the form cannot confuse this. The
example form above, which leaves out the city, is the test case.

A test renders every shipped page against its contract, so the two cannot drift
apart.

## Workflows a tenant builds

Today the builder saves a workflow and its steps, but four things stop it being
useful:

- Its steps have no pages. Opening a newly built one returns a server error
  (tried 2026-12-23).
- Only admins can open it, because it copies the builder's own roles.
- Nothing shows the answers people give.
- A step given the address `review` runs tenant signup's checks, which sit in
  the web controller. They move into signup's own step.

**Building one.** The builder asks for a name, an address, who it is for, and
the steps. It no longer shows Perl class names. Each step has a name and a kind.

**Kinds of step.** A plain page, which collects the fields its author writes, or
a shipped kind that Registry has marked as usable here. A shipped kind needs its
own contract for this use, since many expect a cart or a booking that another
step made. Day one offers the plain page and "add a user". The server refuses
any other kind when the workflow is saved, not just in the form. This narrows
ADR 002, which lets a tenant use any shipped step class.

**Starter pages.** Each step gets a page when the workflow is created: its name
as a heading and an empty form with a button. The author goes straight to the
page editor. These pages have no shipped version to return to; their history
starts at the starter page.

**The contract of a plain page:**

- exactly one form block, which may have no fields, so there is always a way on;
- any field names the author likes, in lower case, except names Registry uses
  itself, such as `user_id`. Two steps cannot use the same field name, because
  the later answer would replace the earlier one;
- the values and platform web components allowed on any page.

**The page is the rule here.** No step class checks a plain page's answers, so
the server checks them against the page version the person was shown: required
fields, limits, choices and types. A field that page did not have is dropped.

**Who it is for.** The author picks one or more of parents, students, staff and
admins. Everyone chosen must be signed in. The default is admins only. Opening
one to the public waits until there is protection against spam.

**Getting to it.** The workflow has its own address, so any page can link to it.
Adding it to a menu stays with the operator, as ADR 008 has it.

**Reading the answers.** Admins get an answers page for each workflow they
built: one row each time someone finishes it, with who, when and what they said.
Only finished runs are listed. It is a page like any other, made of a platform
web component. Answers may be about children, so staff do not see them, and
Claude cannot read this page until there is a decision on families' details.

**Address clashes later.** If Registry ships a workflow at an address a tenant
already uses, the tenant's keeps it and the operator is told. This is checked
before the new workflow is granted to tenants.

## Photos

An admin uploads photos and uses them in any page as ordinary Markdown images:
`![Children at the pottery wheel](pottery-wheel)`, where the address is the
photo's name.

- **Day one accepts** JPEG, PNG and WebP, up to a size limit. The content is
  checked, not the file name. SVG is refused, because it can hold scripts.
- **Hidden details are removed.** Phone photos often record where they were
  taken, and these may show children. Each upload is saved again as a fresh
  image, at a sensible size, without them. An upload that cannot be read as an
  image is refused.
- **A description is required** in the page, for people who cannot see the
  photo.
- **Stored with the tenant's own data,** as the logo is, because the web
  server's disk does not survive a deploy. Only that tenant's site serves them.
- **Photos are public.** Anyone with the address can see one, and the upload
  page says so.
- **A photo a page uses cannot be deleted** until the page stops using it.
- An unknown photo name is an error on saving.

## Storing pages

- **Shipped pages are files,** next to the `.ep` files they replace. They are
  read from disk and never copied into the database.
- **Only a tenant's own theme is stored,** in a new table in each tenant's
  schema. Each save adds a revision of one page, with the page's name, the
  source, who saved it and when. Nothing is overwritten.
- **The theme's settings are in the tenant's schema too:** the version it is on, and
  whether its theme is its own. A tenant must be able to leave for an install of its
  own and take along what it made and chose
  ([ADR 009](../../decisions/009-a-tenant-can-leave.md)).
- **To show a page:** use the tenant's own theme if it has one, otherwise the
  files of the version it is on. See "Themes and versions".

This has three useful results:

- A tenant on Registry's theme holds a version number, not a copy of the text.
  There is no copy to go stale, or to replace at every start as there is today.
- The platform's edits change the platform's pages only. Today, an edit to the
  platform's row can reach other tenants.
- **Tenant text is never in the `templates` table,** so no mistake in choosing a
  renderer can compile it as Perl. During a deploy the release still serving
  does not know about the new table, so it cannot misread it either.

**Rows edited today.** Converting a page stops its old `templates` row being
shown. So before each conversion, compare that page's row in every schema with
its file, and carry any edit over by hand.

**When `.ep` stops coming from the database.** Once pages are converted, nothing
needs to run Perl from a database row. The `.ep` files that remain (layouts, the
insides of platform web components and Registry's own pages) are served from
disk only. These go:

- the operator's `.ep` editor and the `DBTemplates` plugin;
- the second path in `Registry::Controller::render`, which compiles a step's
  stored template directly. Nothing was found that reaches it, but it is a way
  to the compiler;
- the use of the `templates` table to decide which slugs Registry has taken
  (`Workflow->shipped_slug`, #569). It reads the shipped files instead. This
  must change no later than the first conversion, or some slugs lose their
  protection.

The table itself is dropped in a later release.

All of this was done on 2026-12-26 but the last: see step 9 under
[Order](#order). There are no edited rows to look for before a conversion now.

## Themes and versions

perigrin, 2026-12-23: customers get snapshots of their templates and layouts "so
we can't break them with updates". "One version number per release, tenants pin
to the version … it's more an entire template bundle as well … like a theme or a
skin … you pick the version and you get all the components … or you choose to
write your own and you're now responsible for the whole kit and caboodle".

**A theme is one bundle with one version number:** pages, layouts, base styles,
shipped workflows and their steps, contracts, and every platform web component
with its script. The parts are made for each other and are never mixed between
versions. A tenant is always in one of two states:

| | Registry's theme | Its own theme |
|---|---|---|
| **What it is** | a version it picked | that version, with the tenant's own pages in place of those it changed |
| **Editing pages** | not without making its own theme | any page |
| **New versions** | asked if it wants to upgrade | not offered. It can see what a new version changed and do the same itself |
| **Who keeps the pages working** | Registry | the tenant |

**Registry's theme.** A new tenant starts on the newest version and stays on it.
When a newer one is released its admin is asked, with what changed and a preview
of their site on it: **Upgrade** or **Not now**. Nothing changes until they
answer. One button goes back.

**Its own theme.** The first save of a page asks. As built, the question is a box to
tick: "Use my own pages. Later improvements to the original pages will not change
them. Everything else still updates, and you can go back at any time." Yes stores the
page that was changed and sets `is_own`. **It copies nothing else:** a page that was
not changed is shown from the version the tenant is on, and that version is never
taken out. An admin can show Registry's pages again at any time with one button. Their
own are kept, and one button brings them back.

- **Components and layouts come from the version it was made from,** pinned.
  They are Registry's code and layouts are Perl, so a tenant cannot store them.
  It places and styles them. Writing components of its own comes later, in the
  sandboxed frame.
- **Brand settings are not part of a theme.** Name, logo and accent carry across.
- **A stylesheet alone does not make it its own theme.** It sits on top of
  Registry's, and the upgrade preview shows the two together.
- **Workflows a tenant built are its own** on either kind of theme. The preview
  names any page of theirs that would not work on the new version.

**A workflow someone is part way through** finishes on the version it started
on.

**What reaches every version in use without asking,** a tenant's own theme
included: a security hole, a payment or registration that goes wrong in
Registry's code, and wording the law requires where Registry supplies it. The
admin is told.

**What it costs.** Each version is kept as files, with its component code, and is
tested. A version that was released is never taken out, because the install that a
tenant leaves for must have the version its pages were made from
([ADR 009](../../decisions/009-a-tenant-can-leave.md)). A database change must keep
every version working, not only the previous release. So a theme version is released
on purpose and seldom. It is not every deploy.

**My calls, to check while reading**

- Nobody is ever moved by force.
- The platform's own site is on a theme like any tenant's.
- Only admins are asked.

The version is recorded, and components are built inside a versioned bundle,
from step 3. Own pages come with the editor. Upgrading comes with version 2,
because until then there is nothing to upgrade to.

## Editing

The page editor is a workflow for a tenant's admins, `page-editor`. (Another one,
`template-editor`, edited `.ep` templates for the platform's operator. It was
removed on 2026-12-26.) How an admin uses it is in
[Editing your pages](../../guides/editing-pages.md). All of this is built.

- **List:** every page the tenant owns, by the name people see, marked as
  shipped, edited, or needing attention.
- **Edit:** a text box, with the page's values, lists, fields and platform web
  components listed beside it, each with an example to copy.
- **Preview:** the page as a visitor, parent, student, staff member or admin would
  see it, in a frame below the text box; the author picks one of those who can open
  the page. The tenant's own programs, classes, locations and
  prices are real. **Anything about a person, a booking or a payment is made
  up,** supplied by each platform web component and contract. This is what lets
  a checkout page be previewed without a cart, and it keeps families' details
  out of previews. In the frame no script runs, no form is sent and no link leads
  anywhere, and nothing is stored. A tenant can ask for ten previews in a minute. See
  [How a preview is made](../../architecture/pages.md#how-a-preview-is-made).
- **Save:** refused with every error and its line number. The text is kept. If
  someone else saved the page since it was opened, the save is refused and both
  versions are shown.
- **History:** see any earlier version and restore it. Restoring adds a version.
- **Go back to the original page:** puts back the page as it came with the theme.
  The history stays.

**If a fix that must reach everyone makes a tenant's own page unable to work,**
people see that page from the version its theme was made from, and the admin is
told on their home page and in the editor what to add. A page that cannot work is
never shown.

## A tenant's own styles

perigrin asked for this on 2026-12-23 and chose the whole public site over page
content only, and over a form of colours and fonts.

**Each tenant has one stylesheet.** An admin edits it beside Brand settings, in a
text box with a preview. Each save adds a version, and an earlier one can be
brought back with one button. The platform has one too, as any tenant does.

### Where it applies

| Loads | Never loads |
|---|---|
| Every page the tenant's families, students and visitors see, with the header, menu and footer | Admin and staff pages, the page and style editors, sign-in |
| Pages of workflows the tenant built, for the same people | Pages where Registry or an app asks for permission, and error pages |

The list is decided once, beside the list of who may see a page, and a test
fails for a page on neither side. An admin can open any public page without the
stylesheet, to tell a fault in it from a fault in the page.

### What it cannot do

- **Hide or change a price, the terms, or the button that pays or agrees.**
  Registry marks these parts, and its own rules for them win over the tenant's.
  Hiding what is around such a part, or covering it, must fail as well. This is
  the hardest promise here, so it is proven in a browser first. **If it cannot be
  kept on a page, the stylesheet is left off that page.**
- **Load anything from outside.** `@import` is refused, and so is any address
  except one of the tenant's own photos. The browser's policy refuses outside
  images and fonts as well.
- **Run code.** CSS cannot, and the script policy does not change.

A save that breaks a rule, or that cannot be read as CSS, is refused with the
line number and the reason. Nothing is dropped silently.

### Names to style

- Each platform web component declares its class names, and the editor lists
  them. **They stay the same within a version:** a test holds the list for each.
  What a new version renames is listed when the admin is asked.
- The header, menu, footer and page body have declared names too, and each page
  carries one made from its own name.
- Any block takes an option, `class`, with a name the tenant chooses. It is
  written into the page with a prefix, so it never switches on one of Registry's
  own classes.
- Registry's colours, spacing and type sizes are documented as CSS variables.
  Changing those is the safest way to restyle the site, and the editor starts
  with an example that does.
- Any other class in the page is Registry's, and may change in a new version
  without being listed.

### My calls, to check while reading

- Only admins edit it, not staff.
- Fonts are the ones Registry serves. More can be added for everyone.
- A size limit of 100 KB.
- It is a file at the tenant's own address, with the version in its name, so a
  browser can keep it and a save shows at once.

## Which pages

**Every page a tenant's people see**, about 135 of today's 170 template files,
plus the pages of workflows tenants build. The first piece of work is the exact
list, kept as a test: each page is either converted or listed as Registry's own,
with a reason.

Registry's own, not editable by other tenants:

- layouts, error pages, and shared pieces that are not pages;
- the platform's back office (`platform-*`) and Registry's terms, whose text is
  tied to a version people agreed to. These stay `.ep` files;
- pages where Registry or an app asks for permission: app consent and Stripe
  connection;
- the page editor itself, so a bad edit cannot lock an admin out.

The platform's public site and tenant signup are the platform's own pages. They
are converted, last, and the platform's admin edits them as any tenant edits
theirs.

Sign-in and payment pages can be edited around the parts their contracts
require.

**Who may see a page is still decided before it is rendered.** Today one check
(`%PAGE_AUTHORITY`) is attached to the `.ep` renderer only. It moves to cover
every renderer before the first page is converted.

## Browser protection

Two layers sit behind the format, in case something gets through.

- **No inline scripts.** The script policy drops `'unsafe-inline'`, so a browser
  refuses any script or `onclick` written into a page. Inline scripts and event
  attributes move out of about 22 templates into files. With none left, no
  per-response code is needed. `object-src 'none'` and `base-uri 'none'` are
  added. Structured data (`application/ld+json`) is not a script and stays.
- **No switching tenants from a tenant's page.** The `X-As-Tenant` header and
  `as-tenant` cookie are honoured on any address. They let a person act as
  another tenant they belong to, and a platform operator act as **any** tenant.
  A script on one tenant's page, opened by a signed-in operator, might therefore
  reach them all. They are honoured only on the platform's own address from now
  on.

Registry's own inline styles stay allowed; pages cannot contain any.

Both apply to every page, and must be live before any tenant can save.

## The Claude connector (#576)

**#576 is built after this.** perigrin, 2026-12-23: it "needs the template work
as a pre-condition".

That design stops Claude at the template editor because a template is code. A
page source is not, so once `.ep` editing is gone:

- the `code` stop is lifted, and Claude can help an admin edit a page through
  the same workflow, checks and history. This is safe for families' details only
  because previews never show a real person;
- its non-goal "Editing templates" is removed.

The connector still reads the rendered form. A tenant-built workflow works in it
too, because its steps now have pages. Its answers page is off limits, as above.

## Testing

- **The parser:** every construct above, every refusal, and line numbers.
  Include Markdown UI's own examples for the form blocks we accept.
- **Attack cases:** scripts, event attributes, `javascript:` links, HTML in
  values, options and JSON, badly nested blocks, `.ep` tags such as `<%= 1 %>`,
  and very large or deeply nested input. Each is refused or shown as plain text.
- **Previews:** plant a child and a payer with unmistakable names, preview every
  page as every role, and fail if either name appears.
- **Platform web components:** each one viewed as a visitor, parent, staff
  member, admin and another tenant's admin.
- **Journeys, in a browser:** an admin edits the storefront, previews, saves,
  sees it as a visitor, and restores it. A parent registers through an edited
  checkout page. An admin builds a workflow, writes its pages and opens it to
  parents; a parent completes it; the admin reads the answers and a staff member
  cannot.
- **Plain pages:** answers that break the page's rules, fields the page did not
  have, reserved names, and an edit saved while someone is filling in the form.
- **Photos:** a photo with a recorded location comes back without it; a script
  or SVG named `.jpg` is refused; another tenant's photo is not served.
- **Styles:** a stylesheet that hides everything leaves every admin page and
  sign-in working, and the price, the terms and the Pay button in view on every
  page that has them, at phone and desktop width. Try hiding, covering, moving,
  shrinking and making them see-through, on the part and on what holds it.
  Outside addresses are refused in every form CSS allows. One tenant's
  stylesheet never loads on another's address.
- **Themes:** release a version that changes a page, the layout, a workflow and a
  component. A tenant on the old one sees none of it until its admin upgrades,
  then all of it, and one button goes back. A tenant with its own theme is not
  offered it, and the server refuses it too. Someone part way through a workflow
  finishes it as it was. The main journeys run on every version in use.
- **Converted pages:** the existing tests for each page pass unchanged, except
  where they check markup the conversion was meant to change.
- Real database and templates. No mocks of Registry's own code. Every migration
  only adds.

## Order

1. **Browser protection,** fixing `workflow-progress` and removing the unused
   `form-builder`, and the page check that covers every renderer. Useful on its
   own.
2. **The parser and checker,** with no database or web code in them, so they
   could become a CPAN module later. Built; the format is described in
   [pages.md](../../architecture/pages.md).
3. **Rendering, contracts and storage,** proven on two pages: the location form
   and the storefront. Done. A tenant's own pages are
   [stored and shown](../../architecture/pages.md#a-tenants-own-page).
4. **The editor,** for converted pages. Done, with the preview, and every tenant on
   Solo has it. What was settled:
   - A text from a browser is read in a process of its own, within a time limit,
     before anything else reads it: see
     [Reading a text from a browser](../../architecture/pages.md#reading-a-text-from-a-browser).
   - A process keeps the pages it has read by their length, 500,000 characters in all,
     and not by their number.
   - A save is refused when somebody else saved in between, and both texts are shown.
   - An option can name a record whose short name has a dot or an apostrophe (C5 and
     D4 of the [assessment](../../assessments/page-rendering.md)).
   - A page with a `#` heading and an empty program list has one `h1`.
   - A tenant can save 60 times an hour.
5. **Photos.**
6. **A tenant's own styles.** After photos, because a stylesheet may use them.
7. **Workflows tenants build:** kinds, starter pages, who it is for, answers.
   `page_for` answers only names that a version ships, and a built page has no
   shipped contract (B9), so both have to change.
8. **Converting the rest,** an area at a time: checkout and booking; family pages;
   staff pages; admin tasks; dashboards; sign-in; the platform's public site and
   signup. The storefront was converted in step 3. Back or a reload can send a
   refused form again, so a page that charges or books needs a decision first (A18).
   A refusal at a step called `review` still redirects, which loses what was typed
   (A17). A refused change to an earlier step already answers with the page, if that
   page is converted (B21).
9. **Stop running `.ep` from the database.** Brought forward and done on
   2026-12-26, before steps 4 to 8, because every stored template was a copy of a
   shipped file. The Template Editor workflow is gone too, so step 4 makes the page
   editor as a new workflow. The `templates` table is dropped in the release
   after. See [the plan](../plans/2026-12-26-templates-from-files.md).

Day one needs steps 1 to 8; #576 starts after step 9. Each step is one or more
pull requests, and the site works throughout, because a page not yet converted
still uses its `.ep` file.

## Later

- **Tenants' own components,** in a sandboxed frame without `allow-same-origin`,
  given only the options the tenant sets, and never on sign-in or payment pages.
  The block syntax leaves room: these names would carry a prefix that Registry's
  never use.
- A visual editor.
- Emails.

## Left to the builder

- The Markdown library: `CommonMark`, chosen in step 2 because it gives a syntax
  tree with line numbers. It needs the `libcmark` library in the Docker image.
- Names of classes, tables and file extensions.
- Caching parsed pages.
- The image library, and the photo size limits.
- Limits on source size and nesting: set in step 2, and listed in
  [pages.md](../../architecture/pages.md#limits).
- The first list of platform web components, taken from the pages being
  converted.

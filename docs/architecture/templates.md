# Templates

A page of Registry is made from a file in this repository. There are two kinds:

| Kind | File | Read |
|---|---|---|
| A page in Markdown | `themes/<version>/pages/<name>.md` | [pages.md](pages.md) |
| A template | `templates/<name>.html.ep` | This document |

**Write a new page in Markdown.** `t/unit/page-list.t` refuses a new `.ep` page.
Layouts, partials and the insides of platform web components stay templates. To
turn an old page into Markdown, see
[how to convert a page](pages.md#how-to-convert-a-page).

If both files exist for a name, the Markdown page is shown.

## How a template is found

A template is found by its name, which is its path under `templates/` without
`.html.ep`. The pages of a workflow are named after it:

| Page | Name |
|---|---|
| A step | `<workflow-slug>/<step-slug>` |
| The landing page, shown before a run starts | `<workflow-slug>/index` |

```
templates/
  ├── user-creation/
  │   ├── index.html.ep
  │   ├── info.html.ep
  │   └── complete.html.ep
  └── layouts/
      ├── app.html.ep
      └── workflow.html.ep
```

Templates are files only, and the same for every tenant. There is nothing to import.
To change one, change its file and deploy.

A page in Markdown is different: a tenant can have
[its own version](pages.md#a-tenants-own-page), which is kept in the tenant's
schema. That is text and is never compiled as a template. An admin writes it in the
page editor: see [Editing your pages](../guides/editing-pages.md). So far only the
platform's admin has the editor, and tenants will get it. For each name, the first of these that exists is shown:

1. the tenant's own page, if the tenant's settings say that its pages are its own
2. the Markdown page that comes with Registry
3. the `.html.ep` file

The slug of a workflow and the name of a folder in `templates/` are the same
word. So a tenant cannot make a workflow under the name of a folder that Registry
ships (`Registry::DAO::Workflow->shipped_slug`).

## Writing a template

Templates use Mojolicious's Embedded Perl:

```perl
% layout 'app';  # The shell; a workflow step takes 'workflow', which extends it
% title 'Page Title';

<div class="content">
  <%= stash('variable') %>
  % for my $item (@$items) {
    <div><%= $item->name %></div>
  % }
</div>
```

`<%= %>` escapes what it prints. Use `<%== %>` only for HTML that Registry made.

Helpers that most templates need:

```perl
<%= url_for 'route_name' %>          # Generate URLs
<%= param 'field_name' %>            # Access request parameters
<%= stash 'variable_name' %>         # Access template variables
<%= include 'partial' %>             # Include another template
```

A form. Registry adds the CSRF field to every form, so do not write one:

```perl
<form method="POST" action="<%= url_for 'action' %>">
  <label for="field">Label</label>
  <input type="text" name="field" id="field" value="<%= param 'field' %>">
</form>
```

Rules:

- **Styles:** use the classes and custom properties of the
  [design system](../design-system.md), never utility classes.
- **HTML:** use semantic elements, and break a long template into partials.
- **Scripts:** put them in `public/js/`, one file per behaviour in
  `public/js/pages/`. Load the file where it is needed, and give it its data in
  `data-*` attributes:
  `<script src="<%= static_url %>/js/pages/inbox.js"></script>`
- **No inline script,** event attribute (`onclick`), `javascript:` link or
  `hx-on`. The browser refuses them, and `t/unit/no-inline-scripts.t` fails.
- **A new script ships first.** The static site deploys on its own, so a page that
  must not break gets its script file in an earlier release.
- **Guards:** a page whose authority is not the tenant's own starts with
  `% page_requires('<guard>')`. See
  [Who may run a workflow](workflows.md#who-may-run-a-workflow).

## When a page is not shown

- **"Could not render a response" in the log:** no file has the name asked for.
  Compare the workflow's slug and the step's slug with the file's path.
- **An error from inside the template:** the log gives the file and the line.

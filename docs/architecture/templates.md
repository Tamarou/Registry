# Template System Architecture

## Overview

The Registry template system is designed to be dynamic and user-modifiable,
with filesystem templates serving only as initial bootstrapping content. This
document explains how templates work, where they're stored, and how to work
with them effectively.

**Some pages do not come from here.** A page with a file in
`themes/<version>/pages/` is written in Markdown and shown from the theme, which
`Registry::Theme` reads. So far that is one page,
`location-management/location-details`. Its old rows in the `templates` table are still there, but
they are never shown, whatever they hold. The template editor does not offer them.
[pages.md](pages.md) describes such pages, and
[how to convert one](pages.md#how-to-convert-a-page).

The rest of this document is about the other pages, which are `.ep` templates.

## Core Concepts

### Runtime vs. Bootstrap Templates

- **Runtime Templates**: Stored in the database, these are the actual templates
used by the system. They can be edited through the UI and are tenant-specific.
- **Bootstrap Templates**: Located in `/templates` in the codebase, these
provide initial content and serve as reference implementations. They are only
used to initialize a new system or tenant.

### Template Storage

#### Database Structure
```sql
CREATE TABLE templates (
    id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
    name text NOT NULL,
    slug text NOT NULL,
    content text NOT NULL,
    metadata jsonb DEFAULT '{}',
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp NOT NULL DEFAULT current_timestamp,
    UNIQUE(slug)
);
```

The `metadata` field can include:
- Template type (form, email, document, etc.)
- Required permissions
- Associated workflows
- Custom rendering options

### Template Loading Hierarchy

1. **Tenant-Specific Template**: Looked up first in the tenant's schema
2. **Global Template**: Checked in the registry schema if not found in tenant
3. **Filesystem Template**: Used only during initialization

## Working with Templates

### Adding New Templates

1. Create the bootstrap template in `/templates/[workflow-name]/[template-name].html.ep`
2. Add database migration if the template requires specific metadata
3. Add to the workflow definition where needed
4. Test both bootstrapping and runtime modification scenarios

Example template path:
```
/templates/
  ├── user-creation/
  │   ├── index.html.ep
  │   ├── info.html.ep
  │   └── complete.html.ep
  └── program-creation/
      ├── index.html.ep
      └── ...
```

### Template Structure

Templates use Mojolicious's EP (Embedded Perl) format:

```perl
% layout 'app';  # The shell; a workflow step takes 'workflow', which extends it
% title 'Page Title';

<style>
  /* Prefer page-specific styles in <style> blocks */
  .local-class {
    margin: 1rem;
  }
</style>

<div class="content">
  <%= stash('variable') %>
  % for my $item (@$items) {
    <div><%= $item->name %></div>
  % }
</div>
```

### Modifying Templates

Templates can be modified in two ways:

1. **Development/Bootstrap Changes**:
   - Edit files in `/templates/`
   - These changes will only affect new system installations
   - Existing deployments must manually sync changes

2. **Runtime Changes**:
   - Use the template editor in the UI
   - Changes are stored in the database
   - Changes are immediate and tenant-specific

### Template Helpers

Common helpers available in all templates:

```perl
<%= url_for 'route_name' %>          # Generate URLs
<%= param 'field_name' %>            # Access request parameters
<%= stash 'variable_name' %>         # Access template variables
<%= include 'partial' %>             # Include another template
<%= csrf_token %>                    # Generate CSRF token
```

### Best Practices

1. **Style Management**:
   - Use template-specific `<style>` blocks
   - Keep styles close to their usage
   - Avoid inline styles
   - Use semantic class names

2. **Layout and Structure**:
   - Use semantic HTML elements
   - Keep templates focused and single-purpose
   - Break complex templates into partials

3. **Internationalization**:
   - Use string placeholders for text
   - Support RTL languages through CSS
   - Consider cultural differences in layouts

4. **Testing**:
   - Add template tests in `t/templates/`
   - Test with various data scenarios
   - Verify accessibility compliance

5. **Scripts**:
   - Put scripts in `public/js/`, one file per behaviour in `public/js/pages/`
   - Load the file where the script is needed, and give it its data in `data-*` attributes:
     `<script src="<%= static_url %>/js/pages/inbox.js"></script>`
   - Write no inline script, event attribute (`onclick`), `javascript:` link or `hx-on`: the browser refuses them, and `t/unit/no-inline-scripts.t` fails
   - The static site deploys on its own, so a page that must not break gets its new script file in an earlier release

### Common Patterns

1. **Form Templates**:
```perl
<form method="POST" action="<%= url_for 'action' %>">
  <%= csrf_field %>
  <div class="form-group">
    <label for="field">Label</label>
    <input type="text" name="field" id="field"
           value="<%= param 'field' %>">
    % if (my $error = validation->error('field')) {
      <span class="error"><%= $error %></span>
    % }
  </div>
</form>
```

2. **List Views**:
```perl
<div class="list">
  % for my $item (@$items) {
    <div class="item">
      <h3><%= $item->title %></h3>
      %= include 'item/details', item => $item
    </div>
  % }
</div>
```

## Runtime Modification

### Template Editor

The system includes a built-in template editor that provides:
- Syntax highlighting
- Live preview
- Version history
- Template variables documentation
- Access control

### Version Control

Template changes are versioned in the database:
- Each edit creates a new version
- Previous versions can be restored
- Changes are tracked with metadata
- Audit log of who made changes

### Template Migration

To propagate template changes across environments:
1. Export templates from source environment
2. Review changes in version control
3. Import to target environment using admin tools
4. Test in staging before production

## Security Considerations

1. **Access Control**:
   - Template editing requires specific permissions
   - Template execution context is controlled
   - Variables are properly escaped

2. **Content Security**:
   - CSP headers are enforced: a script written into a template does not run, whether in a template file or in a stored row edited in the template editor
   - User input is sanitized
   - Template injection is prevented

3. **Audit Trail**:
   - All template modifications are logged
   - Changes can be reverted
   - Author information is preserved

## Troubleshooting

Common issues and solutions:

1. **Template Not Found**:
   - Check template path in workflow
   - Verify tenant permissions
   - Check template exists in database

2. **Rendering Errors**:
   - Validate template syntax
   - Check variable availability
   - Review error logs

3. **Performance Issues**:
   - Monitor template size
   - Check database query count
   - Review template caching

## Future Considerations

Planned improvements to the template system:

1. **Template Marketplace**:
   - Share templates between tenants
   - Template rating system
   - Community contributions

2. **Enhanced Editor**:
   - Component library
   - Visual template builder
   - Automated accessibility checks

3. **Performance Optimizations**:
   - Improved caching
   - Template precompilation
   - Lazy loading of components

# ABOUTME: Tests for JavaScript fixes in layout templates and workflow-progress component.
# ABOUTME: Covers issue #128 (dark mode localStorage persistence) and #131 (custom element guard).

use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok like unlike pass )];
defer { done_testing };

use Mojo::File qw(path);

my $app_layout       = path('templates/layouts/app.html.ep');
my $progress_js      = path('public/js/components/workflow-progress.js');

# ---------------------------------------------------------------------------
# Issue #128: Dark mode preference persists via localStorage
# ---------------------------------------------------------------------------

{
    my $theme_js = path('public/js/theme.js')->slurp;

    like( $theme_js, qr/localStorage\.setItem\s*\(\s*['"]theme['"]/, 'theme.js: toggleTheme saves preference to localStorage' );
    like( $theme_js, qr/localStorage\.getItem\s*\(\s*['"]theme['"]/, 'theme.js: page load reads saved theme from localStorage' );
    like( $theme_js, qr/prefers-color-scheme: dark/, 'theme.js: with no saved theme it follows the system preference' );

    # Blocking and in <head>, before the stylesheets: the theme is on <html> before first paint.
    # The workflow layout extends the shell (layouts/app), whose head it shares.
    like( path('templates/layouts/workflow.html.ep')->slurp, qr/^% extends 'layouts\/app'/m,
        'workflow layout: extends the shell, so it gets the shell\'s head' );
    # The shell is the only layout with a <head>: every page renders in it.
    my @heads = grep { $_->slurp =~ /<head>/ } path('templates/layouts')->list->each;
    is( "@heads", "$app_layout", 'the shell is the only layout with its own <head>' );
    my $content = $app_layout->slurp;
    like( $content, qr{<head>.*<script src="[^"]*/js/theme\.js"></script>.*css/theme\.css}s,
        'app layout: loads theme.js in <head> before the stylesheets' );
    unlike( $content, qr/<body[^>]*data-theme/, 'app layout: body does not pin a theme' );
}

# ---------------------------------------------------------------------------
# Issue #131: WorkflowProgress custom element re-registration guard
# ---------------------------------------------------------------------------

{
    my $content = $progress_js->slurp;

    like(
        $content,
        qr/if\s*\(\s*!customElements\.get\s*\(\s*['"]workflow-progress['"]\s*\)\s*\)/,
        'workflow-progress.js: registration is wrapped in customElements.get guard'
    );

    # The guard must appear BEFORE the class definition (not after)
    my $guard_pos = index($content, "if (!customElements.get('workflow-progress'))");
    my $class_pos = index($content, 'class WorkflowProgress');

    ok(
        $guard_pos != -1 && $class_pos != -1 && $guard_pos < $class_pos,
        'workflow-progress.js: customElements.get guard appears before class definition'
    );
}

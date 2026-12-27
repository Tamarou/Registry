# ABOUTME: Test helper: gives a tenant the page editor, which no offer gives one yet: the run right and a copy of the workflow.
# ABOUTME: The rows are those that accepting an offer writes. This file goes when an offer lists the editor.
use 5.42.0;
use warnings;

package Test::Registry::PageEditor;

use Exporter 'import';
our @EXPORT_OK = qw( give_page_editor );

use Test::Registry::OperatorRight qw( grant_in_schema );

# $tenant holds run:page-editor, and registry's page-editor is copied into its schema. Registry must hold the workflow.
sub give_page_editor ( $dao, $tenant ) {
    my $db     = $dao->connect_schema('registry')->db;
    my $editor = $db->query(q{SELECT id FROM registry.workflows WHERE slug = 'page-editor'})->array
        or die "registry has no page-editor workflow to copy\n";
    grant_in_schema( $dao, 'registry', $tenant->id, 'run:page-editor' );
    $db->query( 'SELECT copy_workflow(dest_schema => ?, workflow_id => ?)', $tenant->slug, $editor->[0] );
    return;
}

1;

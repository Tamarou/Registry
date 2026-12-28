# ABOUTME: Workflow step listing the programs whose sessions are on sale, with the price anyone can get.
# ABOUTME: Powers the tenant storefront, the family's home, from the program catalog (DAO::ProgramCatalog).
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::WorkflowSteps::ProgramListing :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
    use Registry::DAO::ProgramCatalog;

    method process ($db, $form_data, $run = undef) {
        # The program-listing step stays on the page. Registration
        # happens by the links into session-checkout the template renders.
        return { stay => 1 };
    }

    method prepare_template_data ($db, $run, $params = {}) {
        my $catalog = Registry::DAO::ProgramCatalog->on_sale($db);

        # The family home's menu, from this step's metadata, as a home hands it
        # to its template. The shell's bar shows it (home_menu), asking the run
        # gate of each entry; a tenant's own storefront template may too.
        my $menu = $self->metadata->{menu};

        return {
            menu    => ref $menu eq 'ARRAY' ? $menu : [],
            $catalog->for_public($params)->%*,
            catalog => $catalog,    # for a page's program lists: one read serves them all
            run     => $run,
        };
    }
}

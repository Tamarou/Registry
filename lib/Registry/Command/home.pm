# ABOUTME: Operator command for a tenant's homes: show a workflow's home metadata, or set it from a JSON file.
# ABOUTME: Writes go through Workflow->set_home, which validates; shell access to the deployment is the operator's authority.
use 5.42.0;
use utf8;
use Object::Pad;

class Registry::Command::home :isa(Mojolicious::Command) {
    use Cpanel::JSON::XS ();
    use Mojo::JSON qw(decode_json);
    use Registry::DAO::Workflow;

    field $description :reader = 'Show or set the home a tenant workflow is';
    field $usage :reader       = <<~"END";
        usage: $0 home show <tenant> <slug>
               $0 home set <tenant> <slug> <file.json>

          show - print the workflow's home (home_for, home_rank, menu) as JSON
          set  - make the workflow the home the JSON object in <file.json> describes:
                 { "home_for": ["admin"], "home_rank": 0,
                   "menu": [ { "slug": "<workflow>", "label": "<text>", "group": "<text>" } ] }
                 Keys of the step's metadata other than these three are kept.

        END

    # The schema of the tenant $slug, as a database handle; dies naming an unknown tenant.
    method tenant_db ($slug) {
        my $dao = $self->app->dao;
        $dao->find( 'Registry::DAO::Tenant', { slug => $slug // '' } )
          or die sprintf "no tenant: %s\n", $slug // '(none)';
        return $dao->connect_schema($slug)->db;
    }

    method show ( $tenant, $slug ) {
        my $home = Registry::DAO::Workflow->home_of( $self->tenant_db($tenant), $slug // '' )
          // die sprintf "no workflow here: %s\n", $slug // '(none)';
        print Cpanel::JSON::XS->new->pretty->canonical->encode($home);
        return;
    }

    method set ( $tenant, $slug, $file = undef ) {
        die "usage: $0 home set <tenant> <slug> <file.json>\n" unless defined $slug && defined $file;
        my $db = $self->tenant_db($tenant);

        die "cannot read $file\n" unless -f $file && -r _;
        open my $fh, '<:raw', $file or die "cannot read $file: $!\n";
        my $json = do { local $/; <$fh> };
        my $home = eval { decode_json($json) };
        die "$file is not valid JSON: $@" if $@;
        die "$file must be a JSON object\n" unless ref $home eq 'HASH';

        Registry::DAO::Workflow->set_home( $db, $slug, $home );
        say "$tenant: $slug is now this home:";
        $self->show( $tenant, $slug );
        return;
    }

    method run ( $cmd = '', $tenant = undef, $slug = undef, @args ) {
        return $self->show( $tenant, $slug )        if $cmd eq 'show';
        return $self->set( $tenant, $slug, @args ) if $cmd eq 'set';
        die "Unknown command `home $cmd`\n" . $self->usage;
    }
}

1;

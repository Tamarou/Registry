# ABOUTME: Data Access Object layer for Registry application database interactions
# ABOUTME: Provides base functionality for all DAO classes and database operations
use 5.42.0;
use utf8;

use builtin      qw(export_lexically);
use Object::Pad;

use Mojo::Pg;
use Registry::DAO::Object;
use Registry::DAO::User;
use Registry::DAO::PlatformSetting;
use Registry::DAO::Tenant;
use Registry::DAO::Location;
use Registry::DAO::Project;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::DAO::WorkflowRun;
use Registry::DAO::Event;
use Registry::DAO::WorkflowSteps;
use Registry::DAO::Family;
use Registry::DAO::FamilyMember;
use Registry::DAO::OutcomeDefinition;

# A handle that prepares every query anew. Mojo::Pg keeps the statements of a connection, and one whose table got or lost
# a column since, as a migration does under the running release, cannot run again: the server refuses its plan ("cached
# plan must not change result type"), or DBI crashes the process on its row buffer, which has the old number of fields.
package Registry::DAO::Handle {
    use parent 'Mojo::Pg::Database';

    sub query ( $self, @args ) {
        $self->dbh->{CachedKids} = {};
        return $self->SUPER::query(@args);
    }
}

class Registry::DAO {
    use Carp         qw(croak);



    field $url :param :reader //= $ENV{DB_URL};
    field $schema :param = 'registry';
    field $pg = do {
        my $pg_obj = Mojo::Pg->new($url)->database_class('Registry::DAO::Handle');
        $pg_obj->search_path( [ $schema, 'public' ] );
        # Mojo::Pg handles UTF-8 by default, but ensure proper client encoding.
        # Every session runs in UTC, so a bare ::date, date_trunc or the text of
        # a timestamptz never depends on the server's default zone; local times
        # are read explicitly with AT TIME ZONE the location's zone.
        $pg_obj->on(connection => sub {
            my ($pg, $dbh) = @_;
            $dbh->do("SET client_encoding = 'UTF8'");
            $dbh->do("SET TimeZone = 'UTC'");
        });
        $pg_obj;
    };
    field $db :reader = do {
        # Mojo::Pg::Database weakens its pg attribute, so a handle that outlives
        # the DAO that made it loses ->pg, and select/insert/update/delete all
        # die with "Can't call method abstract on an undefined value" -- while
        # raw query() keeps working, which is why it hides. Handles get passed to
        # workflow steps that defer to Stripe and settle after their caller has
        # returned, and to jobs that drop the DAO on the line that made it, so
        # the handle has to own its Mojo::Pg. Not a cycle: Mojo::Pg pools DBI
        # handles, not Database objects.
        my $handle = $pg->db;
        $handle->{registry_pg} = $pg;
        $handle;
    };

    sub import(@) {
        no warnings;
        export_lexically(
            DAO               => sub () { 'Registry::DAO' },
            Workflow          => sub () { 'Registry::DAO::Workflow' },
            WorkflowRun       => sub () { 'Registry::DAO::WorkflowRun' },
            WorkflowStep      => sub () { 'Registry::DAO::WorkflowStep' },
            OutcomeDefinition => sub () { 'Registry::DAO::OutcomeDefinition' },
        );
    }

    method begin() { $db->begin }

    # From now on every transaction is read only on this handle, on each connection that its pool opens later, and on what
    # connect_schema gives. No other handle is: docs/architecture/workflows.md says what that leaves open.
    field $is_read_only = 0;
    method read_only() {
        my $sql = 'SET default_transaction_read_only = on';
        $pg->on( connection => sub ( $, $dbh ) { $dbh->do($sql) } ) if !$is_read_only++;
        return $db->query($sql);
    }

    method query ( $sql, @params ) {
        my $res = $db->query( $sql, @params )->expand->hashes;
        wantarray ? $res->to_array->@* : $res->first;
    }

    method select ( $table, $fields = undef, $where = undef, $options = undef ) {
        return $db->select( $table, $fields, $where, $options );
    }

    method delete ( $table, $where = undef ) {
        return $db->delete( $table, $where );
    }

    method find ( $class, $filter = {} ) {
        return unless defined wantarray;

        $class = "Registry::DAO::$class" unless $class =~ /Registry::DAO::/;
        return $class->find( $db, $filter );
    }

    method create ( $class, $data ) {
        $class = "Registry::DAO::$class" unless $class =~ /Registry::DAO::/;
        try { return $class->create( $db, $data ) }
        catch ($e) { croak "Error creating $class: $e" };
    }

    method connect_schema ($schema) {
        my $dao = blessed($self)->new( url => $url, schema => $schema );
        $dao->read_only if $is_read_only;
        return $dao;
    }

    method schema ($new_schema = undef) {
        return $new_schema ? $self->connect_schema($new_schema) : $schema;
    }

    method registry_tenant() {
        return $self->find( 'Registry::DAO::Tenant', { slug => 'registry' } );
    }

    method current_tenant { $schema }

    # Import workflows from YAML files into the database
    method import_workflows ($files, $verbose = 0) {
        use Mojo::File qw(path);
        use YAML::XS qw(Load);
        use Registry::DAO::Workflow;

        # A tenant's workflows come from accepting the platform's offer; rows imported here
        # would be authored by the tenant with no run right, hiding registry's copy.
        die "Workflows import into registry only; schema '$schema' gets platform workflows by accepting the platform offer.\n"
            unless $schema eq 'registry';

        my $output = '';

        # Import each workflow file
        for my $file (@$files) {
            my $yaml = (ref $file ? $file : path($file))->slurp;
            next if Load($yaml)->{draft};

            try {
                my $workflow = Registry::DAO::Workflow->from_yaml($self, $yaml);
                my $step_count = scalar @{ Load($yaml)->{steps} // [] };
                my $message = sprintf "Imported workflow '%s' (%s) with %d steps",
                    $workflow->name, $workflow->slug, $step_count;

                if ($verbose) {
                    say $message;
                } else {
                    $output .= "$message\n";
                }
            }
            catch ($e) {
                my $error = "Error importing workflow $file: $e";
                if ($verbose) {
                    warn $error;
                } else {
                    $output .= "$error\n";
                }
            }
        }

        # A studio whose Solo version was granted without a copy (a migration
        # moved it) or before the workflow existed gets the copy now.
        Registry::DAO::Tenant->reconcile_granted_workflows( $self->db ) if $schema eq 'registry';

        return $output unless $verbose;
    }
}

1;

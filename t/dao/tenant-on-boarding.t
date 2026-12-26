use 5.42.0;
use lib          qw(lib t/lib);
use experimental qw(defer);

use Test::More import => [qw( done_testing is )];
defer { done_testing };

use Mojo::Home;
use Registry::DAO      qw(WorkflowStep);
use Test::Registry::DB ();
use Test::Registry::Helpers;
use YAML::XS           qw( Load );

my $test_db = Test::Registry::DB->new();
my $dao = $test_db->db;
my @files =
  Mojo::Home->new->child('workflows')->list_tree->grep(qr/\.ya?ml$/)->each;
for my $file (@files) {
    next if Load( $file->slurp )->{draft};
    Workflow->from_yaml( $dao, $file->slurp );
}

Registry::DAO::Template->import_from_file( $dao, $_ )
  for Mojo::Home->new->child('templates')->list_tree->grep(qr/\.html\.ep$/)
  ->each;

{
    # create a new tenant
    my ($workflow) = $dao->find( Workflow => { slug => 'tenant-signup' } );
    is $workflow->name, 'Tenant Onboarding', 'Workflow name is correct';
    is $workflow->first_step( $dao->db )->slug, 'landing',
      'First step name is correct';
    is $workflow->last_step( $dao->db )->slug, 'complete',
      'Last step name is correct';
    is $workflow->last_step( $dao->db ) isa Registry::DAO::WorkflowStep,
      1, 'Next step isa WorkflowStep';
    is blessed $workflow->last_step( $dao->db ),
      'Registry::DAO::WorkflowSteps::RegisterTenant',
      'Next step is a WorkflowStep';

    my $run = $workflow->new_run( $dao->db );
    is $run->next_step( $dao->db )->slug, 'landing', 'Next step is landing';
    $run->process( $dao->db, $run->next_step( $dao->db ), {} );
    is $run->next_step( $dao->db )->slug, 'profile', 'Next step is profile';
    $run->process(
        $dao->db,
        $run->next_step( $dao->db ),
        { 
            slug => 'big_cups', 
            name => 'Big Cups Ltd.',
            billing_email => 'billing@bigcups.com',
            billing_address => '123 Main St',
            billing_city => 'Anytown',
            billing_state => 'CA',
            billing_zip => '12345',
            billing_country => 'US'
        }
    );
    is $run->next_step( $dao->db )->slug, 'users', 'Next step is users';
    $run->process(
        $dao->db,
        $run->next_step( $dao->db ),
        {
            users => [
                { username => 'Alice' },
                { username => 'Bob' },
            ]
        }
    );
    # Straight to review: nobody is asked to pick a plan, and the review
    # button is what provisions -- there is nothing to charge on a $0 tier.
    is $run->next_step( $dao->db )->slug, 'review', 'Next step is review';

    # Signup takes no card: no Stripe keys are needed
    local $ENV{STRIPE_PUBLISHABLE_KEY} = undef;
    local $ENV{STRIPE_SECRET_KEY} = undef;

    $run->process( $dao->db, $run->next_step( $dao->db ),
        { terms_accepted => 1, offer_version => platform_solo_offer_version_id($dao) } );
    is $run->next_step( $dao->db )->slug, 'complete', 'Next step is complete';
    $run->process( $dao->db, $run->next_step( $dao->db ), {} );
    is $run->next_step( $dao->db ), undef, 'Next step is correct';

    my ($tenant) =
      $dao->find( Tenant => { name => $run->data->{name} } );
    is $tenant->name, 'Big Cups Ltd.', 'Tenant exists';
    is $tenant->primary_user( $dao->db )->username, 'Alice',
      'Primary user is correct';

    # users associated with the tenant
    my @users = $tenant->users( $dao->db );
    is $users[0]->username, 'Alice', 'First user is correct';

    # check that the tenant is in their own schema
    my $dao2 = Registry::DAO->new( url => $dao->url, schema => $tenant->slug );

    my ($alice) = $dao2->find( User => { username => 'Alice' } );
    is $alice->username, 'Alice', 'User exists';
    my ($bob) = $dao2->find( User => { username => 'Bob' } );
    is $bob->username, 'Bob', 'User exists';

    # Tenant reads registry.tenants, the directory, on any connection, so ask
    # the tenant schema's own (cloned, unused) copy directly.
    is $dao2->db->query('SELECT count(*) FROM tenants')->array->[0], 0,
      'No tenants exists';

    is $dao2->db->query('SELECT count(*) > 0 FROM workflows')->array->[0], 1,
      'It has its workflows';
    is $dao2->db->query('SELECT count(*) FROM templates')->array->[0], 0,
      'and no stored template';
}

#!/usr/bin/env perl
# ABOUTME: Every shipped workflow step is open to the connector or says why not, and only code can open one.
# ABOUTME: A step nobody has judged, a class that forgot to say, and an open class that reaches money or a person fail here.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Object::Pad;
use Test::More;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);
use Test::Registry::SoloVersion qw(accept_solo);
use Module::Runtime qw(require_module);
use Mojo::File qw(path);
use YAML::XS ();
use Registry::DAO;
use Registry::DAO::Tenant;
use Registry::DAO::Workflow;
use Registry::DAO::WorkflowStep;
use Registry::MCP::Stops;

my $STOPS = 'Registry::MCP::Stops';
my $BASE  = 'Registry::DAO::WorkflowStep';
my @REASONS = ( 'money', 'access', 'agreement', 'people', 'not yet' );

# What each shipped step is to the connector, judged by reading what its class
# does and what runs after it. A step added to a workflow is added here too.
my %TABLE = (
    'admin-dashboard'  => { 'dashboard-overview' => 'open' },
    'attendance-check' => {
        'process-tenants'          => 'people',
        'check-missing-attendance' => 'people',
        'check-upcoming-events'    => 'people',
    },
    'entitlement-change' => { map { $_ => 'people' }
            qw( choose-target choose-destination decide await-approval hold-target pay complete-change done ) },
    'entitlement-decision'    => { map { $_ => 'people' } qw( open decide done ) },
    'entitlement-refund'      => { map { $_ => 'people' } qw( choose decide await-approval apply done ) },
    'entitlement-stripe-move' => { map { $_ => 'money' } qw( apply-refund apply-dispute ) },
    'in-studio-booking'       => { map { $_ => 'people' } qw( occurrence offer account hold payment complete done ) },
    'in-studio-class-setup'   => { map { $_ => 'open' }
            qw( class offer-basics offer-price one-time-payment refund-policy change-policy use-policy expiry-policy publish complete ) },
    'in-studio-day-view'  => { day => 'people' },
    'in-studio-schedule'  => { map { $_ => 'open' } qw( schedule complete ) },
    'location-management' => {
        'list-or-create'   => 'open',
        'location-details' => 'open',
        'select-contact'   => 'access',
        'complete'         => 'open',
    },
    'makeup-booking'   => { map { $_ => 'people' } qw( credit occurrence done ) },
    'offer-publishing' => { map { $_ => 'open' }
            qw( resource offer-basics offer-price one-time-payment percentage-of-sales-payment refund-policy
            change-policy use-policy expiry-policy publish complete ) },
    'offer-withdrawal'              => { map { $_ => 'open' } qw( choose confirm complete ) },
    'page-editor'                   => { pages   => 'not yet' },
    'platform-dashboard'            => { landing => 'open' },
    'platform-fee-refund-exception' => { map { $_ => 'money' } qw( find-payment confirm apply complete ) },
    'platform-revenue'              => { landing => 'open' },
    'platform-runbook'              => { landing => 'open' },
    'platform-settings'             => { landing => 'open' },
    'platform-tenants'              => { landing => 'open' },
    'platform-usage'                => { landing => 'open' },
    'program-creation'              => { map { $_ => 'open' }
            qw( program-type-selection curriculum-details requirements-and-patterns review-and-create complete ) },
    'program-location-assignment' => { map { $_ => 'open' }
            qw( select-program choose-locations configure-location generate-events complete ) },
    'program-setup'           => { overview => 'open' },
    'program-type-management' => { map { $_ => 'open' } qw( list-or-create type-details complete ) },
    'registry-storefront'     => { landing => 'open' },
    'session-checkout'        => { map { $_ => 'people' } qw( account children cart hold payment complete done ) },
    'session-setup'           => { map { $_ => 'open' }
            qw( program sessions offer-basics offer-price conditions one-time-payment instalment-payment
            missed-payment-policy refund-policy change-policy use-policy expiry-policy publish complete ) },
    'tenant-signup' => {
        'landing'  => 'not yet',
        'profile'  => 'not yet',
        'users'    => 'not yet',
        'review'   => 'agreement',
        'complete' => 'not yet',
    },
    'tenant-storefront' => { 'program-listing' => 'open' },
    'user-creation'     => { landing => 'open', info => 'open', complete => 'access' },
    'workflow-creation' => { map { $_ => 'not yet' } qw( landing info complete ) },
);

# The step classes, by name, with the text of their files. The base class is one: it is every other's parent.
my $FOLDER = path('lib/Registry/DAO/WorkflowSteps');
my %SOURCE = ( $BASE => path('lib/Registry/DAO/WorkflowStep.pm')->slurp );
for my $file ( $FOLDER->list_tree->grep(qr/\.pm\z/)->each ) {
    my $class = 'Registry::DAO::WorkflowSteps::' . $file->to_rel($FOLDER) =~ s/\.pm\z//r =~ s{/}{::}gr;
    require_module($class);
    $SOURCE{$class} = $file->slurp;
}

# Every shipped workflow by its slug, as its file has it.
my %FILE = map { $_->{slug} => $_ } map { YAML::XS::Load( $_->slurp ) }
    path('workflows')->list_tree->grep(qr/\.ya?ml\z/)->each;

my $test_db = Test::Registry::DB->new;    # held: the database goes with it
my $dao     = $test_db->db;
import_all_workflows($dao);
my $db = $dao->db;

sub workflow ( $slug, $on = $db ) { return scalar Registry::DAO::Workflow->find( $on, { slug => $slug } ) }

sub said ( $workflow, $step_slug, $on = $db ) {
    my $step = $workflow->get_step( $on, { slug => $step_slug } ) or return 'no such step';
    return $STOPS->reason( $on, $workflow, $step ) // 'open';
}

# Workflow $data, with one step for each of @classes, made on $on as its author would.
sub workflow_of ( $on, $data, @classes ) {
    my $workflow = Registry::DAO::Workflow->create( $on, { name => $data->{slug}, description => 'x', %$data } );
    my $n = 0;
    $workflow->add_step( $on, { slug => 'step-' . ++$n, description => 'x', class => $_ } ) for @classes;
    return $workflow;
}

# A step of $class that is in no database.
sub step_of ($class) {
    return $class->new( id => 0, slug => 'x', workflow_id => 0, description => 'x', class => $class );
}

subtest 'every shipped step is where the table says' => sub {
    is_deeply [ sort keys %FILE ], [ sort keys %TABLE ], 'the table has the shipped workflows and no others';

    my %count;
    for my $slug ( sort keys %FILE ) {
        my $workflow = workflow($slug) or fail("$slug is imported"), next;
        my %said     = map { $_->{slug} => said( $workflow, $_->{slug} ) } $FILE{$slug}{steps}->@*;
        is_deeply \%said, $TABLE{$slug}, "$slug: each step, and no other";
        $count{$_}++ for values %said;
    }
    is_deeply \%count, { open => 68, people => 37, 'not yet' => 8, money => 6, access => 2, agreement => 1 },
        'as many of each as were judged';
};

subtest 'each class says it itself' => sub {
    for my $class ( sort keys %SOURCE ) {
        my ($word) = $SOURCE{$class} =~ /^\s*use constant CONNECTOR => '([^']*)';/m;
        ok defined $word, "$class states CONNECTOR" or next;
        ok +( grep { $_ eq $word } 'open', @REASONS ), "$class: '$word' is open or a reason";
        is step_of($class)->connector_stop($db), $word eq 'open' ? undef : $word, "$class answers what it states";
    }
    is $BASE->CONNECTOR,                                              'not yet', 'the base class is closed';
    is Registry::DAO::WorkflowSteps::RecordEntitlementUse->CONNECTOR, 'people',  'a class no workflow uses is judged too';
    is Registry::DAO::WorkflowSteps::PlatformPage->CONNECTOR,         'not yet', 'and so is a parent of open ones';

    class Local::ForgotToSay :isa(Registry::DAO::WorkflowSteps::OfferPrice) { }
    is step_of('Local::ForgotToSay')->connector_stop($db), 'not yet', 'a class that only inherits "open" is closed';
    class Local::SaysUndef :isa(Registry::DAO::WorkflowStep) { use constant CONNECTOR => undef; }
    class Local::SaysNothing :isa(Registry::DAO::WorkflowStep) { use constant CONNECTOR => ''; }
    is step_of($_)->connector_stop($db), 'not yet', "$_ is closed" for qw( Local::SaysUndef Local::SaysNothing );

    my @base_steps = map {
        my $slug = $_;
        map {"$slug/$_->{slug}"} grep { ( $_->{class} // $BASE ) eq $BASE } $FILE{$slug}{steps}->@*
    } keys %FILE;
    is_deeply [ sort keys %Registry::MCP::Stops::BASE_STEP ], [ sort @base_steps ],
        'the steps named in Stops are the shipped steps of the base class';

    my @pages = qw( admin-dashboard program-setup offer-publishing user-creation tenant-storefront registry-storefront
        platform-dashboard platform-tenants platform-revenue platform-usage platform-runbook platform-settings );
    is_deeply [ sort keys %Registry::MCP::Stops::PAGE ], [ sort @pages ], 'the pages named in Stops';
    for my $slug (@pages) {
        ok $STOPS->is_page($slug), "$slug is a page";
        my $workflow = workflow($slug) or fail("$slug is shipped"), next;
        is $STOPS->reason( $db, $workflow, $workflow->first_step($db) ), undef, "$slug: the step the page is of is open";
    }
    ok !$STOPS->is_page($_), ( $_ // 'undef' ) . ' is no page'
        for 'entitlement-decision', 'page-editor', 'in-studio-day-view', 'no-such-workflow', '', undef;
};

# What reaches money, a person's details, an account, a role or terms: its name here,
# what finds it in a class's text, and a line that does it. Prose counts too: a
# comment that speaks of a child is a reason to look.
my $TABLES = join '|', my @TABLES = qw( api_keys entitlements
    entitlement_past_due_invoices entitlement_refunds entitlement_requests entitlement_units entitlement_uses
    family_members holds magic_link_tokens messages message_recipients notifications oauth_tokens passkeys
    payments tenant_users user_preferences user_profiles users waitlist_entries );
my @WORDS = (
    [ 'Stripe',                 qr/Stripe/,                 q[Registry::Service::Stripe->new] ],
    [ 'Payment',                qr/\bPayment\b/,            q[Registry::DAO::Payment->find( $db, {} )] ],
    [ 'Family',                 qr/Family/,                 q[Registry::DAO::Family->list_children( $db, $id )] ],
    [ 'WaitlistEntry',          qr/WaitlistEntry/,          q[my $WAIT = 'Registry::DAO::WaitlistEntry'] ],
    [ 'User->create',           qr/User->create/,           q[Registry::DAO::User->create( $db, {} )] ],
    [ 'admit_new_account',      qr/admit_new_account/,      q[$tenants->admit_new_account( $db, $new )] ],
    [ 'invite_user',            qr/invite_user/,            q[$tenant->invite_user( $db, $new, '' )] ],
    [ 'change_role',            qr/change_role/,            q[$tenant->change_role( $db, $id, 'admin' )] ],
    [ 'record_agreement',       qr/record_agreement/,       q[Registry::Terms::record_agreement( $db, $run )] ],
    [ 'accept_platform_offer',  qr/accept_platform_offer/,  q[$tenant->accept_platform_offer($db)] ],
    [ '->provision',            qr/->provision/,            q[Registry::DAO::Tenant->provision( $db, {} )] ],
    [ 'child',                  qr/child/i,                 q[$db->select( 'x', 'child_id' )] ],
    [ 'family_',                qr/family_/,                q[$data->{family_id}] ],
    [ 'entitlement',            qr/entitlement/i,           q[Registry::DAO::Entitlement->find( $db, {} )] ],
    [ 'User',                   qr/\bUser\b/,               q[$dao->find( User => { id => $id } )] ],
    [ 'Notification',           qr/Notification/,           q[Registry::DAO::Notification->get_recent_for_admin($db)] ],
    [ 'AdminDashboard',         qr/\bAdminDashboard\b/,     q[Registry::DAO::AdminDashboard->waitlist($db)] ],
    [ 'unpaid_obligations',     qr/unpaid_obligations/,     q[Registry::DAO::Tenant->unpaid_obligations($db)] ],
    [ 'enqueue',                qr/enqueue/,                q[$app->minion->enqueue( name => [] )] ],
    [ 'Job::',                  qr/Job::/,                  q[Registry::Job::InstalmentSchedule->run($db)] ],
    [ 'resume_run_ids',         qr/resume_run_ids/,         q[return { resume_run_ids => [$id] }] ],
    [ 'users',                  qr/\busers\b/,              q[$db->select('users')] ],
    [ 'MagicLink',              qr/MagicLink/,              q[Registry::DAO::MagicLinkToken->generate( $db, {} )] ],
    [ 'Message',                qr/Message/,                q[Registry::DAO::Message->send( $db, {} )] ],
    [ 'Email::',                qr/Email::/,                q[Email::Stuffer->to($them)->send] ],
    [ 'get_all_tenant_schemas', qr/get_all_tenant_schemas/, q[Registry::DAO::Tenant->get_all_tenant_schemas($db)] ],
    [ "another tenant's data",  qr/->dao\b|search_path/,    q[$tenant->dao->db] ],
    [ '->refund',               qr/->refund/,               q[$payment->refund_async( $db, {} )] ],
    [ 'payer',                  qr/payer/i,                 q[$payment->{payer_name}] ],
    [ 'parent',                 qr/parent/i,                q[$db->select( 'x', 'parent_id' )] ],
    [ 'student',                qr/student/i,               q[$db->select( 'x', 'student_id' )] ],
    [ 'attendance',             qr/attendance/i,            q[Registry::DAO::Attendance->mark( $db, {} )] ],
    [ 'roster',                 qr/\broster/,               q[$event->roster($db)] ],
    [ 'add_user',               qr/\badd_user\b/,           q[$tenant->add_user( $db, $new, 0, 'admin' )] ],
    [ 'primary_user',           qr/primary_user/,           q[$tenant->primary_user($db)] ],
    [ '->runs',                 qr/->runs\b/,               q[$workflow->runs($db)] ],
    [ 'continuation',           qr/continuation/,           q[$run->continuation($db)] ],
    [ 'workflow_runs',          qr/workflow_runs/,          q[$db->select('workflow_runs')] ],
    [ "SQL on people's tables", qr/(?:\b(?:FROM|JOIN|INTO|UPDATE)\s+(?:[\w\$"{}]+\.)?"?|['"])(?:$TABLES)\b/i,
        qq[\$db->query("SELECT * FROM\n  \$schema.passkeys")] ],
    [ 'a class name put together', qr/::(?:['"]\s*\.|[\$\{])|\brequire_module\b/, q["Registry::DAO::$kind"->find( $db, {} )] ],
);

# The hits in an open class, and in the base class, that do no harm: [ how many, why ]. One more is a new question.
my %ALLOWED = (
    $BASE => {
        'a class name put together' => [ 2, 'It loads the class that a row names, once the allowlist has admitted it; that class answers for itself.' ],
    },
    'Registry::DAO::WorkflowSteps::AdminDashboardOverview' => {
        'Stripe' => [ 1, 'A comment says why an account may stop taking payments.' ],
        'entitlement' => [ 2, "It reads the tenant's own allowance of bulk mail, and a comment names the workflow of decisions." ],
        'parent' => [ 1, 'A comment says who would find out that payments are blocked.' ],
        'Notification' => [ 2, 'Its rows are shown by recent_notifications.html.ep alone, which holds all of them in private_details.' ],
        'AdminDashboard' => [ 10, 'It reads counts, programs, the waitlist and the requests: waitlist_management.html.ep and pending_requests.html.ep hold each entry in private_details.' ],
    },
    'Registry::DAO::WorkflowSteps::ClassBasics' => {
        'workflow_runs' => [ 1, 'It reads one id from its own run, so that a class is made once.' ],
    },
    'Registry::DAO::WorkflowSteps::CreateResource' => {
        'workflow_runs' => [ 1, 'It reads one id from its own run, so that a resource is made once.' ],
        'Stripe' => [ 4, 'Comments say that the account status is read from the tenant row and that nobody is asked for it.' ],
    },
    'Registry::DAO::WorkflowSteps::ExpiryPolicy' => {
        'entitlement' => [ 2, 'Comments say what expires; the step stores a choice and reads no booking.' ],
    },
    'Registry::DAO::WorkflowSteps::GenerateEvents' => {
        'users' => [ 1, 'A comment speaks of who may teach; GenerateOccurrences lists them, staff and admins by role, and their names may be read.' ],
    },
    'Registry::DAO::WorkflowSteps::GenerateOccurrences' => {
        'users' => [ 1, 'It lists the staff and admins who may teach, by role, and their names may be read.' ],
        "SQL on people's tables" => [ 3, 'The one query joins the three tables to list the staff and admins who may teach.' ],
    },
    'Registry::DAO::WorkflowSteps::OfferConditions' => {
        'child' => [ 1, 'A comment says whom a sibling price is for.' ],
        'family_' => [ 4, 'It is part of the name of a condition that the offer stores, and no family is read.' ],
        'entitlement' => [ 4, 'It is part of the name of the same condition, and no booking is read.' ],
    },
    'Registry::DAO::WorkflowSteps::PeopleLanding' => {
        'User' => [ 2, 'It lists admins and staff only, whose names and addresses may be read.' ],
    },
    'Registry::DAO::WorkflowSteps::PercentageOfSalesPaymentPlan' => {
        'Stripe' => [ 1, 'A comment says how many decimal places a rate may have.' ],
    },
    'Registry::DAO::WorkflowSteps::PlatformRunbook' => {
        'unpaid_obligations' => [ 2, 'It gives each payment with its payer, whom platform-runbook/index.html.ep holds in private_details.' ],
    },
    'Registry::DAO::WorkflowSteps::ProgramSetupOverview' => {
        'Stripe' => [ 1, 'The checklist tells the admin to connect an account, and links to the page where they do it.' ],
        'AdminDashboard' => [ 1, 'A comment names the check that refuses to publish without an account.' ],
        "another tenant's data" => [ 1, "A comment says that the connection is in the tenant's own schema." ],
        'parent' => [ 1, 'The checklist says for whom programs are made.' ],
        "SQL on people's tables" => [ 2, 'It is the key of an entry in the checklist, and no table is read.' ],
    },
    'Registry::DAO::WorkflowSteps::PublishOfferVersion' => {
        'workflow_runs' => [ 1, 'It reads one id from its own run, so that a version is made once.' ],
    },
    'Registry::DAO::WorkflowSteps::SessionDays' => {
        'workflow_runs' => [ 1, 'It reads the sessions made from its own run, so that a session is made once.' ],
        'child' => [ 1, 'An error message says for whom a freed seat is held.' ],
    },
    'Registry::DAO::WorkflowSteps::SessionProgram' => {
        'workflow_runs' => [ 1, 'It reads one id from its own run, so that a program is made once.' ],
    },
    'Registry::DAO::WorkflowSteps::TakeBackOffer' => {
        '->refund' => [ 1, "It asks a version for its refund rule in words, and no money moves." ],
    },
    'Registry::DAO::WorkflowSteps::UsePolicy' => {
        'entitlement' => [ 1, 'A comment says what the policy is about; the step stores a choice.' ],
        'attendance' => [ 4, 'It is the name of a choice, optional attendance, and no record of it is read.' ],
    },
);

# The step classes whose code $class can run: itself, its parents, those it names, and theirs.
sub reached ( $class, $source ) {
    my ( %seen, @todo );
    @todo = ($class);
    while ( defined( my $next = shift @todo ) ) {
        next if !defined $source->{$next} || $seen{$next}++;
        push @todo, mro::get_linear_isa($next)->@*, $source->{$next} =~ /\b(Registry::DAO::WorkflowSteps(?:::\w+)+)/g;
    }
    return sort keys %seen;
}

# What is wrong with the open classes of $source (class => text), one sentence for each word found.
# A class answers for its own text and for that of the closed classes it reaches. An open one that
# it reaches answers for itself, and so does the base class.
sub problems ( $source, $allowed = {}, @opened ) {
    my %is_judged = map { $_ => 1 } @opened, grep { $_ eq $BASE || $_->CONNECTOR eq 'open' } keys %$source;
    my @problems;
    for my $class ( sort keys %is_judged ) {
        my $text = join "\n", map { $source->{$_} } $class, grep { !$is_judged{$_} } reached( $class, $source );
        for my $word (@WORDS) {
            my ( $name, $finds ) = @$word;
            my $hits = () = $text =~ /$finds/g;
            my ( $may, $why ) = ( ( $allowed->{$class} // {} )->{$name} // [ 0, '' ] )->@*;
            push @problems, "$class has $name $hits times, not $may" if $hits != $may;
            push @problems, "$class: no sentence says why it may have $name" if $may && $why !~ /\A[A-Z]\S* .+\.\z/;
        }
    }
    return @problems;
}

subtest 'an open class reaches no money and no person' => sub {
    cmp_ok scalar( grep { $_->CONNECTOR eq 'open' } keys %SOURCE ), '>', 30, 'there are open classes to search';
    is_deeply [ problems( \%SOURCE, \%ALLOWED ) ], [], 'none has a word that is not explained';
    ok exists $SOURCE{$_} && ( $_ eq $BASE || $_->CONNECTOR eq 'open' ), "$_ is explained and is searched" for sort keys %ALLOWED;
    my %known = map { $_->[0] => 1 } @WORDS;
    is_deeply [ grep { !$known{$_} } map { keys %$_ } values %ALLOWED ], [], 'and only for words that are looked for';
    is_deeply [ grep { !defined $db->query( 'SELECT to_regclass(?)', "registry.$_" )->array->[0] } @TABLES ], [],
        'the tables that are looked for exist';

    # It lists classes with free places and names nobody. It is closed as the first step of a family's booking.
    my $names_nobody = 'Registry::DAO::WorkflowSteps::ChooseOccurrence';
    for my $class ( sort grep { $_ ne $names_nobody && $_->CONNECTOR !~ /\A(?:open|not yet)\z/ } keys %SOURCE ) {
        ok scalar( grep {/\A\Q$class\E has /} problems( \%SOURCE, \%ALLOWED, $class ) ),
            $class . ', closed for ' . $class->CONNECTOR . ', is found when it is opened';
    }
};

class Registry::DAO::WorkflowSteps::PlantedOpen :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'open';
}
class Registry::DAO::WorkflowSteps::PlantedClosed :isa(Registry::DAO::WorkflowStep) {
    use constant CONNECTOR => 'access';
}
class Registry::DAO::WorkflowSteps::PlantedChild :isa(Registry::DAO::WorkflowSteps::PlantedClosed) {
    use constant CONNECTOR => 'open';
}

subtest 'a class that makes an account cannot be opened by mistake' => sub {
    my $planted = 'Registry::DAO::WorkflowSteps::Planted';
    my $makes   = q[Registry::DAO::User->create( $db, { name => $name } );];
    my sub found ( $name, %texts ) {
        my @found = problems( { %SOURCE, map { ( "$planted$_" => $texts{$_} ) } keys %texts }, \%ALLOWED );
        return scalar grep { $_ eq "$planted$name has User->create 1 times, not 0" } @found;
    }
    ok found( 'Open',  Open   => $makes ),                  'one that does it itself';
    ok found( 'Child', Closed => $makes, Child => '1;' ),   'one whose parent does it';
    ok found( 'Open',  Open   => 'Registry::DAO::WorkflowSteps::CreateUser->process($db)' ), 'one that calls a step class that does it';
    is_deeply [ problems( { %SOURCE, "${planted}Open" => '1;' }, \%ALLOWED ) ], [], 'one that does nothing is not found';

    for my $word (@WORDS) {
        my ( $name, undef, $does ) = @$word;
        is_deeply [ grep {/\A\Q${planted}Open has $name \E/} problems( { "${planted}Open" => $does } ) ],
            ["${planted}Open has $name 1 times, not 0"], "found: $name";
    }
    is_deeply [ grep {/sentence/} problems( { "${planted}Open" => $makes }, { "${planted}Open" => { 'User->create' => [ 1, 'ok' ] } } ) ],
        ["${planted}Open: no sentence says why it may have User->create"], 'and an exception needs a sentence';
};

subtest 'no data opens a step' => sub {
    my @open = map {"Registry::DAO::WorkflowSteps::$_"} qw( ProgramTypeList OfferPrice PublishOfferVersion );
    is $_->CONNECTOR, 'open', "$_ is an open class" for @open;

    # Accepting the platform's offer is what gives a tenant its copies of the workflows.
    accept_solo( $db, Registry::DAO::Tenant->provision( $db, { name => 'Stops', slug => 'stops', users => [] } ) );
    my $tenant = Registry::DAO->new( url => $dao->url, schema => 'stops' );
    my $on     = $tenant->db;
    is said( workflow( 'program-creation', $on ), 'review-and-create', $on ), 'open', "a tenant's copy of a shipped workflow is open";
    is said( workflow( 'program-creation', $on ), 'complete',          $on ), 'open', 'its step of the base class too';

    my $own = workflow_of( $on, { slug => 'our-own', authored_by => 'stops' }, @open, $BASE );
    is said( $own, "step-$_", $on ), 'not yet', "a tenant's own workflow, step $_" for 1 .. 4;

    # A row from before shipped slugs were refused to tenants.
    $on->query(q{DELETE FROM workflow_steps WHERE workflow_id = (SELECT id FROM workflows WHERE slug = 'program-type-management')});
    $on->query(q{DELETE FROM workflows WHERE slug = 'program-type-management'});
    my $borrowed = workflow_of( $on, { slug => 'program-type-management', authored_by => 'stops' }, @open );
    is said( $borrowed, 'step-1', $on ), 'not yet', "a tenant's own workflow under a shipped slug";

    my $built = workflow_of( $db, { slug => 'platform-own', authored_by => 'registry' }, @open, $BASE );
    is said( $built, "step-$_" ), 'not yet', "one that the platform's admin built, step $_" for 1 .. 4;

    my $asks = { connector => 'open', CONNECTOR => 'open' };
    for my $case ( [ 'page-editor', 'pages' ], [ 'workflow-creation', 'info' ], [ 'makeup-booking', 'credit' ] ) {
        my ( $slug, $step_slug ) = @$case;
        my $step = workflow($slug)->get_step( $db, { slug => $step_slug } );
        $step->update( $db, { metadata => { -json => $asks } }, { id => $step->id } );
        is_deeply workflow($slug)->get_step( $db, { slug => $step_slug } )->metadata, $asks, "$slug/$step_slug asks to be open";
        is said( workflow($slug), $step_slug ), $TABLE{$slug}{$step_slug}, 'and is as closed as before';
    }

    my $added = workflow('program-type-management')->add_step( $db, { slug => 'added', description => 'x', metadata => $asks } );
    is $STOPS->reason( $db, workflow('program-type-management'), $added ), 'not yet',
        'a step of the base class that was added to a shipped workflow';

    # What add_step returns is of the base class. Even at a step that is open by name it does not speak for its row.
    local $Registry::MCP::Stops::BASE_STEP{'program-creation/made'} = 'open';
    my $made = workflow('program-creation')->add_step( $db,
        { slug => 'made', description => 'x', class => 'Registry::DAO::WorkflowSteps::CreateUser' } );
    is $STOPS->reason( $db, workflow('program-creation'), $made ), 'not yet', 'the object that add_step returns';
    is $made->connector_stop($db), 'not yet', 'also when it is asked itself';
    is said( workflow('program-creation'), 'made' ), 'access', 'and its row, once read, is what its class says';

    is $STOPS->reason( $db, workflow('program-creation'), workflow('program-type-management')->get_step( $db, { slug => 'complete' } ) ),
        'not yet', 'a step that is given with a workflow it is not of';
};

subtest 'the first stop of a workflow' => sub {
    is $STOPS->first_stop( $db, workflow('session-setup') ), undef, 'one that runs to its end has none';
    is_deeply $STOPS->first_stop( $db, workflow('user-creation') ), { step => 'complete', reason => 'access' },
        'one that stops in the middle';
    is_deeply $STOPS->first_stop( $db, workflow('location-management') ), { step => 'select-contact', reason => 'access' },
        'also when an open step follows';
    is_deeply $STOPS->first_stop( $db, workflow('makeup-booking') ), { step => 'credit', reason => 'people' },
        'one that is closed from the first step';
    is_deeply $STOPS->first_stop( $db, workflow_of( $db, { slug => 'no-steps', authored_by => 'registry' } ) ),
        { step => undef, reason => 'not yet' }, 'one without steps does not pass for one that runs to its end';

    ok $STOPS->may_enter($_),  "a run may be brought to a step closed for $_"     for qw( money access agreement );
    ok !$STOPS->may_enter($_), "a run may not be brought to a step closed for '$_'" for 'people', 'not yet';
};

done_testing;

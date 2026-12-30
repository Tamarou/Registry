#!/usr/bin/env perl
# ABOUTME: Every task that list_workflows offers is carried out through /mcp, to its end or to the step that is closed, as two admins.
# ABOUTME: A shipped workflow without answers in Test::Registry::Walks fails, so one that is added later is covered. No call reaches Stripe.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED REGISTRY_BASE_DOMAINS )} = ( 'Test', 1, 'localhost' ) }

use 5.42.0;
use utf8;
use lib qw(lib t/lib);
use List::Util   qw( uniq );
use Mojo::JSON qw( encode_json from_json true );
use Scalar::Util qw( refaddr );
use Test::More;
use Test::Registry::Conversation;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as );
use Test::Registry::Mojo;
use Test::Registry::Walks;
use Registry::DAO::WorkflowRun;
use Registry::Service::Stripe;

# A live key, with which Registry refuses to speak to Stripe outside production.
local $ENV{STRIPE_SECRET_KEY} = 'sk_live_dies_when_it_is_used';

my $test_db = Test::Registry::DB->new;
$ENV{DB_URL} = $test_db->uri;
my $talks = Test::Registry::Conversation->new( dao => $test_db->db );
my $walks = Test::Registry::Walks->new( talks => $talks );
subtest 'every workflow is walked to its end or its stop' => sub {
    ok !eval { Registry::Service::Stripe->from_env; 1 }, 'whatever would speak to Stripe dies';
    my %answers;
    push $answers{ $_->[0] }->@*, $_ for $walks->walks;
    for my $who (qw( admin platform )) {
        my %listed = map { $_->{slug} => $_ } $talks->given( $who, 'list_workflows' )->{workflows}->@*;
        is_deeply [ sort grep { $listed{$_}{is_task} } keys %listed ], [ sort keys %answers ], "$who: each task has answers here, and no other";
        for my $slug ( sort grep { !$listed{$_}{is_task} } keys %listed ) {
            ok length $talks->given( $who, 'read_page', { page => $slug } )->{text}, "$who: $slug is a page to read";
            like $talks->refusal( $who, 'start_run', { workflow => $slug } ), qr/is a page and not a task/, 'and nothing to start';
        }
        for my $walk ($walks->walks) {
            my $slug = $walk->[0];
            my $stop = $listed{$slug}{stops_at};
            my $at   = $walks->walk( $who, $walk );
            is( $at->{outcome}, $stop ? 'stopped' : 'finished', "$who: $slug, $walk->[1]: " . ( $stop ? 'it stops' : 'it ends' ) ) or diag encode_json($at);
            is_deeply [ $at->{step}, $at->{stop}{reason} ], [ $stop->@{qw( step reason )} ], "... at $stop->{step}, as the list said" if $stop;
        }

        # Without a program there is nothing to answer, and that is said.
        my $at = $talks->submit( $who => $talks->start( $who => 'program-location-assignment' ), {} );
        is_deeply [ $at->@{qw( outcome step )} ], [ 'refused', 'select-program' ], "$who: program-location-assignment without a program goes nowhere";
        ok scalar $at->{errors}->@*, 'and says why';
    }
    is_deeply [ $talks->errors ], [], 'nothing died on the way';
};

# What is stored of a run, but for what tells one press of a button from the next.
sub stored ( $who, $run ) { return Registry::DAO::WorkflowRun->find( $walks->db($who), { id => $run } )->data }

# Each step is answered, and then again without an answer, as when somebody goes back to it: what is stored stays.
subtest 'a submit without answers loses nothing' => sub {
    my ( %kept, %passed_over );
    for my $who (qw( admin platform )) {
        for my $walk ($walks->walks) {
            my $what = "$who: $walk->[0], $walk->[1]";
            $walks->walk( $who, $walk, after => sub ( $at, $next ) {
                if ( $next->{run} ne $at->{run} ) { $passed_over{"$at->{workflow}/$at->{step}"} = 1; return $next }
                $kept{"$at->{workflow}/$at->{step}"} = 1;
                my $was = stored( $who, $at->{run} );
                $walks->back_to( $who, $at );
                my $again = $talks->status( $who, $at );
                my $given = $talks->submit( $who => $again, {} );
                is_deeply stored( $who, $at->{run} ), $was, "$what: $at->{step} keeps what is stored" . ( $given->{outcome} eq 'refused' ? ", and says: $given->{errors}[0]" : '' );
                return $next if $next->{outcome} eq 'finished';
                $walks->back_to( $who, $next );
                return $talks->status( $who, $at );
            } );
        }

        # The same of a record that is there.
        $walks->db($who)->query(q{UPDATE program_types SET config = config || '{"description":"By the sea","default_capacity":8,"kept":"yes"}' WHERE slug = 'summer-camp'});
        my $type = $walks->db($who)->query('SELECT to_jsonb(t)::text FROM program_types t WHERE slug = ?', 'summer-camp')->array->[0];
        my $at   = $talks->submit( $who => $talks->start( $who => 'program-type-management' ), {}, option => 'Summer Camp -- By the sea: Edit' );
        my $saved = $talks->submit( $who => $at, {} );
        is $saved->{outcome}, 'finished', "$who: a program type is saved without a change" or diag encode_json($saved);
        is_deeply without_time( $walks->db($who)->query('SELECT to_jsonb(t)::text FROM program_types t WHERE slug = ?', 'summer-camp')->array->[0] ), without_time($type), '... and is as it was';
        my $place = sub { without_time( $walks->db($who)->query( 'SELECT to_jsonb(l)::text FROM locations l WHERE id = ?', $walks->twins($who)->[0] )->array->[0] ) };
        $walks->db($who)->query( q{UPDATE locations SET name = 'Boat House', capacity = 9, address_info = '{"street":"1 Quay","city":"Rye"}', metadata = '{"note":"key"}' WHERE id = ?}, $walks->twins($who)->[0] );
        my $was = $place->();
        $at = $talks->submit( $who => $talks->start( $who => 'location-management' ), {}, option => 'Boat House -- Rye: Edit' );
        $saved = $talks->submit( $who => $at, {} );
        is $saved->{outcome}, 'stopped', "$who: a location is saved without a change" or diag encode_json($saved);
        is_deeply $place->(), $was, '... and is as it was';
    }
    is_deeply [ keys %passed_over ], ['program-setup/overview'], 'only the list that starts tasks is passed over: it stores nothing';
    ok $kept{$_}, "$_ is not" for qw( user-creation/info session-setup/sessions location-management/location-details program-location-assignment/generate-events offer-withdrawal/confirm );
};
sub without_time ($json) { my $row = from_json($json); delete $row->{updated_at}; return $row }

# At each step every required field that has no value yet is left out once, with the others answered as the walk does.
subtest 'a required field that is left empty is refused in words' => sub {
    my %left_out;
    for my $walk ( $walks->walks ) {
        $walks->walk( 'admin', $walk, look => sub ( $at, $answers, $option ) {
            my ($form) = defined $option ? grep { $_->{option} eq $option } $at->{options}->@* : $at;
            return if $form->{starts};
            my @fields = ( $form->{fields} // [] )->@*;

            # The button that is pressed may send the form as it is.
            return if grep { my $field = $_; grep { $_->{skips_required} && $_->{value} eq ( $answers->{ $field->{name} } // '' ) } ( $field->{choices} // [] )->@* } @fields;
            for my $field ( grep { $_->{required} } @fields ) {
                my $value = $field->{value};
                next if ref $value eq 'ARRAY' ? @$value : $field->{type} eq 'yes_no' ? $value : length( $value // '' );
                my %rest = %$answers;
                delete $rest{ $field->{name} };
                my $told = $talks->submit( admin => $walks->copy_of( 'admin', $at ), \%rest, defined $option ? ( option => $option ) : () );
                my $what = "$at->{workflow}/$at->{step} without $field->{name}";
                is $told->{outcome}, 'refused', $what;
                like $told->{errors}[0] // '', qr/\w+ \w+/, '... in words: ' . ( $told->{errors}[0] // 'none' );
                $left_out{$what} = 1;
            }
        } );
    }
    cmp_ok scalar( keys %left_out ), '>', 25, 'many were left out' or diag join "\n", sort keys %left_out;
};

# What the controls of a page lack: a name of their own to a screen reader, and for radio buttons a question of their own.
sub unnamed ($dom) {
    my @lack;
    my $says = sub ($node) { return $node && $node->all_text =~ /\S/ };
    my $is_named = sub ($node) {
        return $says->($node) if !defined $node->{'aria-labelledby'} && !defined $node->{'aria-label'};
        return ( $node->{'aria-label'} // '' ) =~ /\S/ || $says->( $dom->at( sprintf '[id="%s"]', $node->{'aria-labelledby'} // '' ) );
    };
    my %radio;
    for my $control ( $dom->at('main')->find('input, select, textarea')->each ) {
        my $type = $control->{type} // '';
        next if $type =~ /\A(?:hidden|submit|button|reset|image)\z/;
        my $name = $control->{name} // '';
        push @lack, 'a control without a name: ' . $control->to_string =~ s/\s+/ /gr if !length $name && $control->ancestors('form')->size;
        push $radio{ refaddr( $control->ancestors('form')->first->tree ) . " $name" }->@*, $control if $type eq 'radio';
        my $label = $control->ancestors('label')->first // ( defined $control->{id} ? $dom->at( sprintf 'label[for="%s"]', $control->{id} ) : undef );
        push @lack, "$name has no label" unless $says->($label) || ( $control->{'aria-label'} // $control->{'aria-labelledby'} ) && $is_named->($control);
    }
    for my $buttons ( values %radio ) {
        my $name  = $buttons->[0]{name};
        my $group = $buttons->[0]->ancestors('fieldset, [role=radiogroup], [role=group]')->first;
        if ( !$group ) { push @lack, "the radio buttons $name are in no group"; next }
        my $legend = $group->children('legend')->first;
        push @lack, "the radio buttons $name have no legend" unless $says->($legend) || ( $group->{'aria-label'} // $group->{'aria-labelledby'} ) && $is_named->($group);
        # What depends on the choice may follow in the same group.
        push @lack, "the legend around the radio buttons $name is of another field before them" if $group->at('input:not([type=hidden]), select, textarea')->{name} ne $name;
    }
    return sort { $a cmp $b } uniq @lack;
}

subtest 'every field has a name and a label' => sub {
    my ( %shown, %hidden );
    for my $who (qw( admin platform )) {
        my $browser = Test::Registry::Mojo->new('Registry');    # an app of its own, which knows this person only
        $browser->app->log->level('fatal');
        authenticate_as( $browser, $talks->who($who)->{user} );
        my $look    = sub ( $address, $what ) {
            my $dom = $browser->get_ok( $address => $who eq 'platform' ? { Host => 'localhost' } : $talks->host($who) )->status_is(200)->tx->res->dom;
            is_deeply [ unnamed($dom) ], [], "$who: $what";
            $shown{$what} = $dom;
            for my $input ( $dom->find('main form')->grep( sub { ( $_->{action} // '' ) eq $address } )->map( sub { $_->find('input[type=hidden]')->each } )->each ) {
                $hidden{"$what: $input->{name}"}{ $input->{value} // '' } = 1 if $what =~ m{/} && $input->{name} !~ /\A(?:csrf_token|_page_note)\z/;
            }
        };
        $walks->walk( $who, $_, look => sub ( $at, @ ) {
            $look->( join( '/', '', $at->@{qw( workflow run step )} ), "$at->{workflow}/$at->{step}" );

            # The connector gives each field the same.
            my @fields = map { ( $_->{fields} // [] )->@* } $at, ( $at->{options} // [] )->@*;
            is_deeply [ grep { !length( $_->{label} // '' ) || !length( $_->{name} // '' ) } @fields ], [], '... also for an app';
        } ) for $walks->walks;
        $look->( "/$_", $_ ) for map { $_->{slug} } grep { $_->{is_page} } $talks->given( $who, 'list_workflows' )->{workflows}->@*;
    }

    # A hidden value is sent as it is when the answer comes, and nobody agreed to it. So it may say what the form always does, or
    # which record is opened, which is shown before anything is changed. What else is done or for whom is a field or a button.
    my %OPENS = map { $_ => 1 } 'location-management/list-or-create: id', 'program-type-management/list-or-create: slug';
    my %SAYS  = (
        'location-management/list-or-create: action'     => 'edit new',
        'offer-publishing/publish: action'               => 'publish',
        'offer-withdrawal/choose: action'                => 'choose',
        'in-studio-class-setup/publish: action'          => 'publish',
        'program-type-management/list-or-create: action' => 'edit new',
        'session-setup/publish: action'                  => 'publish',
    );
    is_deeply { map { $_ => join ' ', sort keys $hidden{$_}->%* } grep { !$OPENS{$_} } keys %hidden }, \%SAYS, 'no hidden value decides what is done, or for whom';

    is $shown{'admin-dashboard'}->at('#event-date')->{'aria-label'}, 'Day', 'the date on the dashboard too';
};

done_testing;

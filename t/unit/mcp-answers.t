#!/usr/bin/env perl
# ABOUTME: Registry::MCP::Answers lays the answers of the Claude connector over a form, and sends what a browser would for the rest.
# ABOUTME: Every open form of every shipped workflow is read off the real application, filled with what is stored.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use lib qw(lib t/lib);

use List::Util qw(sum);
use Mojo::DOM;
use Mojo::JSON qw(decode_json true false);
use Test::More;
use Test::Registry::CpuTime qw(least_cpu_time);
use Test::Registry::DB;
use Test::Registry::Fixtures;
use Test::Registry::Helpers qw( authenticate_as days_from_now import_all_workflows join_tenant );
use Test::Registry::Mojo;
use Registry::DAO::Offer;
use Registry::DAO::ProgramType;
use Registry::DAO::Project;
use Registry::DAO::Resource;
use Registry::DAO::Workflow;
use Registry::FormNote;
use Registry::MCP::Answers;
use Registry::MCP::PageText;
use Registry::MCP::Stops;

my @warnings;
local $SIG{__WARN__} = sub { push @warnings, @_ };

my $ACTION = '/session-setup/run-1/sessions';
my $SAVE   = '<button>Save</button>';

sub forms_of ($html) { return Registry::MCP::PageText->read( $html, { action => $ACTION, own_path => '/session-setup' } )->{forms} }
sub form_of ($inside) { return forms_of(qq{<main><form method="POST" action="$ACTION">$inside</form></main>})->[0] }
sub lay ( $inside, $answers = {} ) { return Registry::MCP::Answers->lay( form_of($inside), $answers ) }

# What is sent, or the refusal itself, which is then no such thing.
sub sent    (@args) { my $laid = lay(@args); return $laid->{data} // $laid }
sub refused (@args) {
    my $laid = lay(@args);
    ok !exists $laid->{data}, 'nothing is to be sent' or diag explain $laid;
    return join "\n", @{ $laid->{refused} // [] };
}

my $EVERY = <<~'HTML';
    <input type="hidden" name="id" value="7"><input type="hidden" name="tag" value="a"><input type="hidden" name="tag" value="b">
    <input name="fixed" value="of old" readonly><div hidden><input name="unseen" value="kept"></div>
    <label>Name <input name="name" value="  Main &amp; Hall "></label>
    <label>Notes <textarea name="notes">
    One
      two</textarea></label>
    <label>Seats <input type="number" name="seats" value="12"></label>
    <label>Day <input type="date" name="day" value="2027-06-07"></label>
    <label>Start <input type="time" name="start" value="09:30"></label>
    <label>Until <input type="datetime-local" name="until" value="2027-06-07T09:30"></label>
    <label>Address <input type="email" name="email" value="ada@example.test"></label>
    <label>Teacher <select name="teacher"><option value="">Nobody</option><option value="5">Ada</option><option value="6" selected>Bo</option></select></label>
    <fieldset><legend>Queue</legend><label><input type="radio" name="queue" value="none"> None</label><label><input type="radio" name="queue" value="yes" checked> Yes</label></fieldset>
    <fieldset><legend>Days</legend><label><input type="checkbox" name="days[]" value="1" checked> Monday</label>
      <label><input type="checkbox" name="days[]" value="2"> Tuesday</label><label><input type="checkbox" name="days[]" value="3" checked> Wednesday</label></fieldset>
    <label>Rooms <select name="rooms" multiple><option selected>A<option>B</select></label>
    <label><input type="checkbox" name="public" value="1" checked> Shown to families</label>
    <label><input type="checkbox" name="waiver"> A waiver is needed</label>
    <button>Save</button>
    HTML
my %EVERY = (
    id => '7', tag => [ 'a', 'b' ], fixed => 'of old', unseen => 'kept', name => '  Main & Hall ', notes => "One\r\n  two", seats => '12',
    day => '2027-06-07', start => '09:30', until => '2027-06-07T09:30', email => 'ada@example.test', teacher => '6', queue => 'yes',
    'days[]' => [ '1', '3' ], rooms => 'A', public => '1',
);

subtest 'what is left out keeps its value' => sub {
    is_deeply sent($EVERY), \%EVERY, 'without answers every value is sent as it stands, and the hidden ones';
    my %answer = (
        name => 'Annex', notes => "Three\nfour\r\nfive", seats => 20, day => '2027-07-01', start => '10:00', until => '2027-07-01T10:00',
        email => 'bo@example.test', teacher => 5, queue => 'none', 'days[]' => [ 3, 2 ], rooms => ['B'], public => true, waiver => true,
    );
    my %becomes = ( %answer, notes => "Three\r\nfour\r\nfive", 'days[]' => [ '2', '3' ], rooms => 'B', public => '1', waiver => 'on' );
    is_deeply sent( $EVERY, { $_ => $answer{$_} } ), { %EVERY, $_ => $becomes{$_} }, "an answer to $_ changes that and nothing else" for sort keys %answer;
    is_deeply sent( $EVERY, \%answer ), { %EVERY, %becomes }, 'and all at once';

    is_deeply sent( $EVERY, { waiver => 'on', public => 1, 'days[]' => 2 } ), { %EVERY, waiver => 'on', 'days[]' => '2' }, 'a tick by its own value, and one of a list alone';
    is_deeply sent( $EVERY, { rooms => [ 'B', 'A', 'B' ] } )->{rooms}, [ 'A', 'B' ], 'a list is in the order of the page, each once';
    is_deeply sent( '<input type="checkbox" name="n" value="a">' x 2 . $SAVE, { n => ['a'] } ), { n => 'a' }, 'also where two choices have one value';
    is_deeply sent( $EVERY, decode_json('{"seats":20,"public":true,"waiver":false}') ), { %EVERY, seats => 20 }, 'as JSON gives them';
    ok !( grep { ref } @{ sent( $EVERY, \%answer ) }{qw( seats public waiver teacher )} ), 'plain text, as a browser posts it';

    my $form   = form_of($EVERY);
    my $before = join '', explain $form;
    Registry::MCP::Answers->lay( $form, \%answer )->{data}{tag}[0] = 'changed';
    is join( '', explain $form ), $before, 'the form itself stays as it was read';

    # A checkbox after a hidden one of its name, so that no tick is an answer too.
    my $tick = '<input type="hidden" name="t" value="0"><input type="checkbox" name="t" value="1"';
    is_deeply [ sent("$tick checked>$SAVE"), sent( "$tick checked>$SAVE", { t => false } ), sent( "$tick>$SAVE", { t => true } ) ],
        [ { t => [ '0', '1' ] }, { t => '0' }, { t => [ '0', '1' ] } ], 'the hidden one of the same name goes first';

    # Rows that repeat a name are kept, in their order. An answer cannot say which it is for.
    my $rows = join '', map { qq{<input name="row" value="$_">} } qw( a b a );
    is_deeply sent("$rows$SAVE"), { row => [ 'a', 'b', 'a' ] }, 'every row of one name';
    like refused( "$rows$SAVE", { row => 'c' } ), qr/^The form has 3 fields named "row", so .* in Registry, in the browser\.$/, 'and an answer to one of them is refused';
};

subtest 'an empty answer empties' => sub {
    my sub without (@names) { my %rest = %EVERY; delete @rest{@names}; return \%rest }
    is_deeply sent( $EVERY, { $_ => '' } ), { %EVERY, $_ => '' }, "an empty text empties $_" for qw( name notes seats day start until email );
    is_deeply sent( $EVERY, { teacher => '' } ), { %EVERY, teacher => '' }, 'and is the choice whose value it is';
    is_deeply sent( $EVERY, { $_->[0] => $_->[1] } ), without( $_->[0] ), "$_->[0]: nothing is ticked, so nothing is sent"
        for [ 'days[]' => [] ], [ 'days[]' => false ], [ rooms => [] ], [ rooms => false ], [ public => false ], [ public => [] ];
    is_deeply sent( $EVERY, { waiver => false } ), \%EVERY, 'also one that was not ticked';

    is refused( $EVERY, { $_->[0] => undef } ), qq{"$_->[0]" was answered with null: leave it out to keep its value, or send $_->[1].}, "null says neither, so $_->[0] is refused"
        for [ name => '"" to empty it' ], [ seats => '"" to empty it' ], [ teacher => 'one of its choices' ], [ 'days[]' => '[] to untick all of it' ], [ public => 'false to untick it' ];
    like refused( $EVERY, { queue => '' } ), qr/^"" is not a choice of "queue"\. Its choices are: "none" \(None\), "yes" \(Yes\)\.$/, 'radios cannot be unticked, as in a browser';
};

subtest 'an answer the form does not have is refused by name' => sub {
    is refused( $EVERY, { nmae => 'x', days => [1] } ), join( "\n", 'The form has no field "days".', 'The form has no field "nmae".',
        'Its fields are: "name", "notes", "seats", "day", "start", "until", "email", "teacher", "queue", "days[]", "rooms", "public" and "waiver".' ),
        'each field that is not there, and once those that are';
    my $absent = refused( $EVERY, { idx => '8' } );
    for my $hidden (qw( id tag fixed unseen )) {
        is refused( $EVERY, { $hidden => '8' } ), $absent =~ s/idx/$hidden/r, "$hidden is hidden, and the words are those for one that is not there";
    }
    is refused( "<input type=\"hidden\" name=\"id\" value=\"7\">$SAVE", { id => 1 } ), qq{The form has no field "id".\nIt has none that can be answered.}, 'a form without fields says so';
    is refused( '<input name="off" disabled><input name="on">' . $SAVE, { off => 1 } ), qq{The form has no field "off".\nIts fields are: "on".}, 'nor has it one that is switched off';

    like refused( $EVERY, { teacher => 9 } ), qr/^"9" is not a choice of "teacher"\. Its choices are: "" \(Nobody\), "5" \(Ada\), "6" \(Bo\)\.$/, 'a value that is no choice';
    like refused( $EVERY, { teacher => 'Ada' } ), qr/^"Ada" is not a choice of "teacher"/, 'nor is the word that is shown for one';
    like refused( $EVERY, { 'days[]' => [ 1, 8, 9 ] } ), qr/^"8" and "9" are not choices of "days\[\]"\. Its choices are: "1" \(Monday\)/, 'one of several';
    my sub choices ($n) { return '<select name="n">' . join( '', map {"<option value=\"$_\">No $_</option>"} 1 .. $n ) . "</select>$SAVE" }
    like refused( choices(20), { n => 0 } ), qr/ Its choices are: "1" \(No 1\), .*"20" \(No 20\)\.$/, 'twenty choices are listed';
    is refused( choices(21), { n => 0 } ), '"0" is not a choice of "n". Its 21 choices are with the field, where the form was given.', 'more are not';
    is refused( "<select name=\"n\"></select>$SAVE", { n => 0 } ), '"0" is not a choice of "n". It has none now.', 'and one without any says so';
    like refused( "<select name=\"n\"><option value=\"1\" disabled>Ada<option value=\"2\">Bo</select>$SAVE", { n => 1 } ), qr/^"1" is not a choice .*: "2" \(Bo\)\.$/, 'one that cannot be chosen is none';

    is refused( $EVERY, { $_ => ['x'] } ), qq{"$_" takes one value, and a list was given.}, "a list for $_" for qw( name notes seats day teacher queue );
    is refused( $EVERY, { $_->[0] => $_->[1] } ), qq{"$_->[0]" takes $_->[2], and $_->[3] was given.}, "$_->[0] with $_->[3]"
        for [ name => { a => 1 }, 'one value', 'an object' ], [ name => true, 'one value', 'true' ], [ seats => false, 'one value', 'false' ],
            [ teacher => { a => 1 }, 'one value', 'an object' ], [ queue => true, 'one value', 'true' ], [ 'days[]' => { a => 1 }, 'a list of values', 'an object' ],
            [ 'days[]' => true, 'a list of values', 'true' ], [ 'days[]' => [ 1, [2] ], 'a list of values', 'a list in a list' ],
            [ 'days[]' => [ 1, {} ], 'a list of values', 'an object in a list' ], [ 'days[]' => [ 1, undef ], 'a list of values', 'null in a list' ],
            [ 'days[]' => [ true ], 'a list of values', 'true in a list' ], [ public => {}, 'true or false', 'an object' ], [ public => ['1'], 'true or false', 'a list' ],
            [ public => 'no', 'true or false', '"no"' ], [ waiver => 0, 'true or false', '"0"' ], [ public => 'false', 'true or false', '"false"' ];
    is refused( $EVERY, { name => "Hall\nTwo" } ), '"name" takes one line, and a text with a line break was given.', 'a line break where a browser has one line';
    is refused( $EVERY, { $_->[0] => "a$_->[1]b" } ), qq{"$_->[0]" holds a character that no form can send.}, sprintf( '%s with U+%04X', $_->[0], ord $_->[1] )
        for [ name => "\0" ], [ notes => "\0" ], [ notes => chr 0xd800 ];
    like refused( $EVERY, [] ), qr/^The answers are an object with the name of each field and its value\.$/, 'answers that are no object';

    is refused( $EVERY, { nope => 1, id => 2, teacher => 9, name => [], 'days[]' => {} } ) =~ tr/\n//, 5, 'all refusals at once, and the list of the fields';
    is_deeply [ ( split /\n/, refused( $EVERY, { map { ( "no$_" => 1 ) } 10 .. 34 } ) )[ 19, 20 ] ],
        [ 'The form has no field "no29".', 'Nor has it 5 more that were answered.' ], 'twenty by name, and the number of the others';
    my $odd = "x\"\n\x{202e}\x{e0041}" . 'y' x 500;
    my $said = ( split /\n/, refused( $EVERY, { $odd => 1 } ) )[0];
    is $said, 'The form has no field "x\"\u{a}\u{202e}\u{e0041}' . 'y' x 95 . '…".', 'a name is repeated on one line, not at length, and with what cannot be seen';
};

subtest 'a button must be named' => sub {
    my $two = '<input name="name" value="Week 1"><button name="action" value="add">Add this session</button><button name="action" value="continue">Continue</button>';
    is refused($two), 'Say which: Add this session, or Continue. That is "action" with "add", or "action" with "continue".', 'neither is pressed by itself';
    is_deeply sent( $two, { action => 'add' } ), { name => 'Week 1', action => 'add' }, 'the one that is named';
    like refused( $two, { action => 'Continue' } ), qr/^"Continue" is not a choice of "action"\. Its choices are: "add" \(Add this session\), "continue" \(Continue\)\.$/, 'by its value';
    is refused( $two, { nope => 1 } ) =~ s/\n.*//sr, 'The form has no field "nope".', 'with every other refusal';
    like refused( $two, { nope => 1 } ), qr/^Say which: Add this session, or Continue\./m, 'at once';

    is refused('<button name="confirm" value="1">Create program</button>'), 'Say which: Create program. That is "confirm" with "1".', 'also where there is one alone';
    is_deeply sent( $two . $SAVE ), { name => 'Week 1' }, 'but not where a button without a name sends the form';
    my $apart = join '', map { qq{<button name="$_" value="1">\u$_</button>} } qw( save publish drop );
    is refused($apart), 'Say which: Save, Publish, or Drop. That is "save" with "1", "publish" with "1", or "drop" with "1".', 'buttons of several names';
    is_deeply sent( $apart, { publish => 1 } ), { publish => '1' }, 'one of them is enough';
    is refused( $apart, { publish => 1, drop => 1 } ), 'Only one button can be pressed, and "publish" and "drop" were answered.', 'and two are too many';

    is_deeply sent( '<fieldset><legend>Which?</legend><input type="radio" name="r" value="1" required><input type="radio" name="r" value="2"></fieldset>' . $SAVE ), {},
        'radios that nobody chose are the refusal of the step, as is all that is required';
};

subtest 'the note of the page goes back as it came' => sub {
    my $note = Registry::FormNote->seal( 'secret', { run => 'run-1', page => 'location-management/location-details', form => 'location', fields => [qw( name city )], version => 3 } );
    my $form = qq{<input type="hidden" name="_page_note" value="$note"><input name="name" value="Hall">$SAVE};
    is sent($form)->{_page_note}, $note, 'letter for letter';
    is sent( $form, { name => 'Annex' } )->{_page_note}, $note, 'also with an answer';
    ok Registry::FormNote->open( 'secret', sent($form)->{_page_note} ), 'and it opens';
    unlike refused( $form, { _page_note => 'x' } ), qr/\Q$note\E/, 'it cannot be answered, and is not told';
};

# What a browser sends for the form $form of $dom, without a press of a button: what Mojo::DOM's val gives for each of its
# successful controls, and what a browser makes of that. It is written apart from Registry::MCP::PageText on purpose.
sub browser_sends ( $dom, $form ) {
    my %sent;
    my $id = $form->attr('id') // '';
    for my $control ( $dom->find('input, select, textarea')->each ) {
        my $owner = $control->attr('form');
        next unless defined $owner ? $owner eq $id : grep { $_->tree == $form->tree } $control->ancestors('form')->each;
        my ( $tag, $type, $name ) = ( $control->tag, lc( $control->attr('type') // '' ), $control->attr('name') );
        next if !length( $name // '' ) || exists $control->attr->{disabled} || $type =~ /\A(?:submit|image|button|reset)\z/;
        next if $control->ancestors('fieldset[disabled]')->grep( sub {
            my $legend = $_->children('legend')->first;
            return !$legend || !grep { $_->tree == $legend->tree } $control->ancestors('legend')->each;
        } )->size;
        next if $type =~ /\A(?:radio|checkbox)\z/ && !exists $control->attr->{checked};
        my $value = $control->val;
        if ( $tag eq 'select' && !defined $value && !exists $control->attr->{multiple} && !$control->find('option[selected]')->size ) {
            my $first = $control->find('option:not([disabled])')->first( sub { !$_->ancestors('optgroup[disabled]')->size } );
            $value = $first ? $first->val : undef;
        }
        $value //= '' if $tag ne 'select';
        $value =~ s/\A\r?\n// if $tag eq 'textarea';
        $value = '' if $type eq 'number' && $value !~ /\A-?[0-9.]+\z/;    # a browser shows no other, and sends none
        push $sent{$name}->@*, map { s/\r\n?|\n/\r\n/gr } ref $value ? @$value : $value // ();
    }
    $_ = @$_ == 1 ? $_->[0] : $_ for values %sent;
    return \%sent;
}

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);
my %user;
for my $role (qw( admin staff )) {
    $user{$role} = Test::Registry::Fixtures::create_user( $dao, { username => "lay_$role", name => qq{Lay "$role" & <co>}, email => "$role\@lay.test", user_type => $role } );
    join_tenant( $dao, $user{$role}, $role );
}
my $t = Test::Registry::Mojo->new('Registry');
$t->ua->max_redirects(0);
authenticate_as( $t, $user{admin} );

# The forms of the page that $t shows which send the step, each beside what a browser sends for it, or none for a page without.
my %seen;    # by step: how often a page of it was compared, and with how many values in fields
sub compare_page ( $slug, $step ) {
    my $html     = $t->tx->res->text;
    my $dom      = Mojo::DOM->new($html);
    my $sends    = qr{\A/\Q$slug\E(?:/[^/]+/\Q$step\E)?\z};
    my @browsers = $dom->at('main')->find('form')->grep( sub { lc( $_->attr('method') // '' ) eq 'post' && ( $_->attr('action') // '' ) =~ $sends } )->each;
    my $seen     = $seen{"$slug/$step"} //= { forms => 0, filled => 0 };
    return unless @browsers;

    my $action = $browsers[0]->attr('action');
    my $forms  = Registry::MCP::PageText->read( $html, { action => $action, own_path => "/$slug" } )->{forms};
    is scalar @$forms, scalar @browsers, "$slug/$step: every form is read";
    for my $i ( keys @$forms ) {
        my $browser = browser_sends( $dom, $browsers[$i] );
        my $button  = $browsers[$i]->at('button[name]');
        my %press   = $button && !$browsers[$i]->at('button[type=submit]:not([name])') ? ( $button->attr('name') => $button->attr('value') ) : ();
        is_deeply( Registry::MCP::Answers->lay( $forms->[$i], \%press ), { data => { %$browser, %press } }, "$slug/$step: as a browser sends it" )
            or diag explain $forms->[$i];
        $seen->{forms}++;
        $seen->{filled} += grep { my $value = $browser->{ $_->{name} }; defined $value && length $value } $forms->[$i]{fields}->@*;
    }
    return;
}

# A browser sends a number, a date or a time where the form asks for one, and an app may send anything. Sends each such field
# of the page that $t shows a word, with the other answers as they should be: the run stays where it is, and nothing is stored.
# What the other answers make needless is passed over, so %COUNTS has those with which a field counts.
my %COUNTS = (
    seats_per_occurrence => { class_mode => 'create', class_name => 'Of words', location_id => '' },
    capacity             => { resource_mode => 'create', resource_name => 'Of words', resource_kind => 'finite', waitlist => 'none' },
    credit_days          => { use => 'makeup' },
    max_per_term         => { use => 'makeup', credit_days => 30 },
    grace_days           => { missed_payment => 'grace' },
);
my %refuses;    # by step, the fields of which that was tried: whether the step refused
sub send_words ( $slug, $step, $action, $answers ) {
    my ($run) = $action =~ m{/([0-9a-f-]{36})/};
    my $row   = sub { return $db->query( 'SELECT data::text, latest_step_id FROM workflow_runs WHERE id = ?', $run )->hash };
    my $tables = $db->query(q{SELECT string_agg( format( 'SELECT %L AS t, count(*) AS n FROM registry.%I', table_name, table_name ), ' UNION ALL ' ) FROM information_schema.tables
        WHERE table_schema = 'registry' AND table_type = 'BASE TABLE' AND table_name <> 'workflow_run_steps'})->array->[0];
    my $rows   = sub { return { map { $_->{t} => $_->{n} } $db->query($tables)->hashes->each } };
    my @fields = map { $_->{fields}->@* } grep { $_->{fields} } Registry::MCP::PageText->read( $t->tx->res->text, { action => $action } )->{forms}->@*;
    for my $field ( grep { $_->{type} =~ /\A(?:number|date|time|datetime)\z/ } @fields ) {
        my ( $was, $had ) = ( $row->(), $rows->() );
        $t->post_ok( $action => form => { %$answers, ( $COUNTS{ $field->{name} } // {} )->%*, $field->{name} => 'five' } );
        my $now = $row->();
        is_deeply $rows->(), $had, "$slug/$step: $field->{name} as a word makes nothing";
        unlike $now->{data}, qr/"five"/, 'and is not kept';
        my $refused = ( $now->{latest_step_id} // '' ) eq ( $was->{latest_step_id} // '' );
        $refuses{"$slug/$step"}{ $field->{name} =~ s/[0-9a-f-]{36}/ID/r } ||= $refused;
        is $now->{data}, $was->{data}, 'nor is anything else' if $refused;
        $db->query( 'UPDATE workflow_runs SET data = ?::jsonb, latest_step_id = ? WHERE id = ?', $was->{data}, $was->{latest_step_id}, $run );
    }
    return;
}

# Goes through $slug as an admin in a browser, answering its steps, and compares the page of each step as it is shown first,
# and once more when the run is at its last question, filled with what was answered.
sub walk ( $slug, @steps ) {
    $t->reset_session;
    authenticate_as( $t, $user{admin} );
    $t->get_ok("/$slug")->status_is(200);
    my @before;
    while (1) {
        my $dom = $t->tx->res->dom->at('main');
        my ($action) = grep { m{\A/\Q$slug\E/[^/]+/[^/]+\z} } $dom->find('form')->map( attr => 'action' )->compact->each, $t->tx->req->url->path->to_string;
        if ( !$action ) {    # a page before the first step
            my $first = Registry::DAO::Workflow->find( $db, { slug => $slug } )->first_step($db)->slug;
            compare_page( $slug, $first );
            return if !@steps;
            $t->post_ok( "/$slug" => form => {} )->status_is(302);
            $t->get_ok( $t->tx->res->headers->location )->status_is(200);
            next;
        }
        my ($step) = $action =~ m{([^/]+)\z};
        compare_page( $slug, $step );
        my $next = shift @steps // return;
        is $step, $next->[0], "$slug: the walk is at $next->[0]" or return;
        push @before, $action;
        if ( !@steps ) {
            for my $address (@before) {
                $t->get_ok($address)->status_is(200);
                compare_page( $slug, $address =~ m{([^/]+)\z} );
            }
        }
        send_words( $slug, $step, $action, $next->[1] ) unless ( $next->[1]{action} // '' ) eq 'continue';    # with that button the fields are needless
        $t->post_ok( $action => form => { $next->[1]->%* } );
        $t->get_ok( $t->tx->res->headers->location ) if $t->tx->res->code == 302;    # "Add this session" shows the step again
        $t->status_is( 200, "$slug/$step is answered" );
    }
}

my $TYPED = qq{\r\n  Two "lines" & <b>one</b>\r\n\r\nthree \x{e9}  };

subtest 'without answers the form is what a browser would send' => sub {
    is_deeply sent($EVERY), browser_sends( map { $_, $_->at('form') } Mojo::DOM->new("<form>$EVERY</form>") ), 'a form with every kind of field';

    my %place   = map { $_ => Test::Registry::Fixtures::create_location( $db, {
        name => qq{"$_" & <Hall>}, slug => lc, capacity => 25, address_info => { street_address => '1 "A" & B', city => 'Tampa', state => 'FL', postal_code => '33601' } } ) } qw( North South );
    my $class   = Registry::DAO::Project->create( $db, { name => 'Raku', seats_per_occurrence => 6, metadata => { location_id => $place{North}->id } } );
    my $program = Registry::DAO::Project->create( $db, { name => 'Walk Club', status => 'published', metadata => {} } );
    Test::Registry::Fixtures::create_resource( $db, { name => 'Studio seats', kind => 'finite', capacity => 12 } );
    my ( $north, $teacher ) = ( $place{North}->id, $user{staff}->id );

    my @policies = (
        [ 'refund-policy' => { refund => 'full_until_cutoff', cutoff_hours => 72, approval => 'required' } ],
        [ 'change-policy' => { change => 'window', window_hours => 48, fee_cents => 5, targets => 'same_offer', price_difference => 'charge_and_refund', approval => 'required' } ],
        [ 'use-policy'    => { use => 'optional_attendance' } ],
        [ 'expiry-policy' => { expiry => 'end_of_occurrence' } ],
        [ publish         => { action => 'publish' } ],
    );
    my $price = [ 'offer-price' => { price_cents => 4500, currency => 'USD', units_per_acceptance => 1, per_booking_cap => 4 } ];
    my %week  = ( first_day => '2027-06-07', last_day => '2027-06-11', weekdays => [ 1 .. 5 ], start => '09:00', minutes => 420, capacity => 12,
        waitlist => 'queue', offer_hold_hours => 48, teacher_id => $teacher, action => 'add' );

    walk( 'program-type-management', [ 'list-or-create' => { action => 'new' } ],
        [ 'type-details' => { name => 'Art "Class"', description => $TYPED, session_pattern => 'weekly', default_capacity => 12 } ] );
    walk( 'program-type-management', [ 'list-or-create' => { action => 'edit', slug => Registry::DAO::ProgramType->find( $db, { name => 'Art "Class"' } )->slug } ], [ 'type-details' => { name => 'Art "Class"' } ] );
    walk( 'program-creation', [ 'program-type-selection' => { program_type_slug => 'summer-camp' } ],
        [ 'curriculum-details' => { name => 'Pottery & "Wheel"', description => $TYPED, learning_objectives => "One\nTwo", materials_needed => 'Clay', skills_developed => "\nThrow" } ],
        [ 'requirements-and-patterns' => { min_age => 5, max_age => 12, min_grade => 'K', max_grade => '6', staff_ratio => '1:8', pattern_type => 'weekly',
            duration_weeks => 8, sessions_per_week => 5, session_duration_minutes => 60, default_start_time => '09:30' } ],
        [ 'review-and-create' => { confirm => 1 } ] );
    walk( 'location-management', [ 'list-or-create' => { action => 'edit', id => $north } ],
        [ 'location-details' => { name => 'The "North"', time_zone => 'America/Chicago', street_address => '1 A & B', city => 'Tampa', state => 'FL', postal_code => '33601', capacity => 30 } ],
        [ 'select-contact' => { contact_mode => 'existing', contact_id => $teacher } ] );
    walk( 'session-setup', [ program => { program_mode => 'create', program_name => 'Camp', location_id => $north } ], [ sessions => { %week, name => 'Week "1"' } ],
        [ sessions => { %week, name => 'Week 2' } ], [ sessions => { action => 'continue' } ] );
    my @weeks = map { Registry::DAO::Resource->find( $db, { name => $_ } )->id } 'Week "1"', 'Week 2';
    my ($camp) = Registry::DAO::Project->find( $db, { name => 'Camp' } );
    walk( 'session-setup', [ program => { program_mode => 'existing', project_id => $camp->id, location_id => $north } ], [ sessions => { action => 'continue' } ],
        [ 'offer-basics' => { resource_ids => \@weeks, offer_name => 'Early "bird"' } ], $price, [ conditions => { sibling => 'any', early_bird_until => '2027-05-01T08:30' } ],
        [ 'one-time-payment' => { one_time => 'offered' } ], [ 'instalment-payment' => { instalments => 'offered', count => 3, cadence => 'monthly', surcharge_pct => '2.5' } ],
        [ 'missed-payment-policy' => { missed_payment => 'keep_and_owe' } ], @policies );
    walk( 'in-studio-class-setup', [ class => { class_mode => 'existing', class_project_id => $class->id } ], [ 'offer-basics' => { offer_name => 'One seat' } ], $price,
        [ 'one-time-payment' => { one_time => 'offered' } ], @policies );
    walk( 'in-studio-schedule', [ schedule => { class_project_id => $class->id, location_id => '', teacher_id => $teacher, weekdays => [qw( saturday sunday )],
        start_time => '02:30', duration => 60, first_date => '2027-03-13', last_date => '2027-03-14' } ] );
    walk( 'offer-publishing', [ resource => { resource_mode => 'class', class_project_id => $class->id } ], [ 'offer-basics' => { offer_name => 'Figure nights' } ], $price,
        [ 'one-time-payment' => { one_time => 'declined' } ], [ 'percentage-of-sales-payment' => { percentage_of_sales => 'offered', rate_percent => '2.5' } ], @policies );
    my $nights = Registry::DAO::Offer->find( $db, { name => 'Figure nights' } )->id;
    walk( 'offer-withdrawal', [ choose => { action => 'choose', offer => $nights } ], [ confirm => { action => 'off_sale' } ] );
    walk( 'offer-withdrawal', [ choose => { action => 'choose', offer => $nights } ], [ confirm => { action => 'remove' } ] );
    walk( 'program-location-assignment', [ 'select-program' => { project_id => $program->id } ], [ 'choose-locations' => { location_ids => [ map { $_->id } values %place ] } ],
        [ 'configure-location' => { map { ( "location_configs[$_][capacity]" => 'many', "location_configs[$_][schedule]" => 'custom', "location_configs[$_][notes]" => $TYPED ) } map { $_->id } values %place } ],
        [ 'configure-location' => { map { ( "location_configs[$_][capacity]" => 5, "location_configs[$_][schedule][monday]" => '15:00' ) } map { $_->id } values %place } ],
        [ 'generate-events' => { 'generation_params[start_date]' => days_from_now(7), 'generation_params[duration_weeks]' => 1, confirm_generation => 1 } ] );
    walk( 'user-creation', [ info => { name => 'Tess', email => 'tess@lay.test', user_type => 'staff' } ] );
    walk($_) for qw( admin-dashboard program-setup registry-storefront tenant-storefront platform-dashboard platform-tenants platform-revenue platform-usage platform-runbook platform-settings );

    is_deeply [ map { my $step = $_; map {"$step: $_"} grep { !$refuses{$step}{$_} } sort keys $refuses{$step}->%* } sort keys %refuses ], [], 'a word is refused where a number, a date or a time belongs';

    # No open step is missed: one that a workflow gets later has to be walked here too.
    my %open;
    for my $slug ( map { $_->{slug} } Registry::DAO::Workflow->rows_in_schema( $db, 'registry' ) ) {
        my $workflow = Registry::DAO::Workflow->find( $db, { slug => $slug } );
        for my $step ( map { $workflow->get_step( $db, { slug => $_->{slug} } ) } $workflow->get_ordered_steps($db)->@* ) {
            $open{ "$slug/" . $step->slug } = 1 if !Registry::MCP::Stops->reason( $db, $workflow, $step );
        }
    }
    is_deeply [ grep { !$seen{$_} } sort keys %open ], [], 'every open step was shown';
    cmp_ok sum( map { $_->{filled} } values %seen ), '>', 120, 'and most fields had a value';
};

subtest 'a stored value that is no choice any more' => sub {
    # The page of a class whose teacher, number 7, has left: it marks none of the teachers that there are.
    my $page = '<label>Teacher <select name="teacher">' . join( '', map { qq{<option value="$_->[0]">$_->[1]</option>} } [ 5, 'Ada' ], [ 6, 'Bo' ] ) . "</select></label>$SAVE";
    is form_of($page)->{fields}[0]{value}, '5', 'the first choice is shown, as a browser shows it';
    is_deeply sent($page), { teacher => '5' }, 'and it is what is sent';
    is_deeply sent( $page, { teacher => 6 } ), { teacher => '6' }, 'another can be chosen';
    is refused( $page, { teacher => 7 } ), '"7" is not a choice of "teacher". Its choices are: "5" (Ada), "6" (Bo).', 'but not the one who left';
    is_deeply sent( $page =~ s/(?=<option value="5")/<option value="">Nobody<\/option>/r ), { teacher => '' }, 'nobody, where that comes first';

    is_deeply sent( $page =~ s/value="5"/value="5" disabled selected/r ), {}, 'one that is still there but cannot be chosen is sent by no browser';
    is_deeply sent( '<fieldset>' . join( '', map { qq{<input type="checkbox" name="days" value="$_"} . ( $_ == 2 ? ' checked disabled>' : ' checked>' ) } 1 .. 3 ) . "</fieldset>$SAVE" ),
        { days => [ '1', '3' ] }, 'nor is a tick that cannot be changed';
};

subtest 'a form that holds something private is refused' => sub {
    my $secret = '<label>Name <input name="name" value="Hall"></label><p data-private>Zoe Quill</p><input type="hidden" name="child" value="Zoe" data-private>' . $SAVE;
    my $words  = 'This form holds details of a person that are not shown here, and without them they could be lost. The person can fill it in themselves in Registry, in the browser.';
    is refused($secret), $words, 'without answers';
    is refused( $secret, { name => 'Annex' } ), $words, 'with every field answered';
    is refused( $secret, { nope => 1, child => 2, name => [] } ), $words, 'and nothing else is said of it';
    is refused( '<input name="name"><input type="file" name="photo">' . $SAVE, { name => 'Hall' } ),
        'This form takes a file, which cannot be sent from here. The person can fill it in themselves in Registry, in the browser.', 'nor can one be sent that takes a file';
};

subtest 'a hostile size costs no more than its length' => sub {
    my $many  = join '', map {qq{<input name="f[$_][x]" value="$_">}} 1 .. 3_000;
    my $boxes = join '', map {qq{<input type="checkbox" name="n" value="$_">}} 1 .. 3_000;
    my $deep  = 'x';
    $deep = [$deep] for 1 .. 20_000;
    my %case = (
        '3,000 answers that fit'        => [ $many,  { map { ( "f[$_][x]" => 'y' x 50 ) } 1 .. 3_000 } ],
        '20,000 answers that do not'    => [ $many,  { map { ( "g[$_]" => 1 ) } 1 .. 20_000 } ],
        '3,000 lists for one value'     => [ $many,  { map { ( "f[$_][x]" => [1] ) } 1 .. 3_000 } ],
        '20,000 values that are none'   => [ $boxes, { n => [ map {"no$_"} 1 .. 20_000 ] } ],
        '20,000 times the same choice'  => [ $boxes, { n => [ (1) x 20_000 ] } ],
        '20,000 rows of one name'       => [ '<input name="n" value="1">' x 20_000, { n => 1 } ],
        'a list of 20,000 levels'       => [ $boxes, { n => $deep } ],
        'a text of 2,000,000'           => [ '<textarea name="n"></textarea>', { n => "\r" x 2_000_000 } ],
        'a name of 2,000,000'           => [ $boxes, { "\0" x 2_000_000 => 1 } ],
        'a value of 2,000,000'          => [ $boxes, { n => '"' x 2_000_000 } ],
    );
    for my $what ( sort keys %case ) {
        my ( $inside, $answers ) = $case{$what}->@*;
        my $form = form_of( $inside . $SAVE );
        my $laid;
        my $time = least_cpu_time( 1, sub { $laid = Registry::MCP::Answers->lay( $form, $answers ) } );
        ok $time < 1, "$what: in time" or diag "$time s";
        next if $laid->{data};
        cmp_ok length( join '', $laid->{refused}->@* ), '<', 60 * keys(%$answers) + 2_000, 'and a refusal of a length that fits';
    }
};

is_deeply \@warnings, [], 'and nothing is warned of';

done_testing;

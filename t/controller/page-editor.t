#!/usr/bin/env perl
# ABOUTME: Editing and saving a page: what the form opens with, what each save comes to, and that no answer loses the text that was typed.
# ABOUTME: Every typed text holds a marked word, which after each request is in no run and not in the log.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use CommonMark;
use Mojo::File;
use Mojo::IOLoop;
use Mojo::Parameters;
use Mojo::Promise;
use Mojo::URL;
use Mojo::Util qw(steady_time url_escape);
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::CpuTime qw(least_cpu_time);
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::ReadingChild qw(reading_child);
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Location;
use Registry::DAO::ProgramType;
use Registry::DAO::Tenant;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
use Registry::Middleware::RateLimit;
use Registry::PageReader;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $FRONT   = 'tenant-storefront/program-listing';
my $DETAILS = 'location-management/location-details';
my %SHIPPED = map { $_ => Registry::Theme->version(1)->source($_) } $FRONT, $DETAILS;

# In every text that is typed here. No token holds it, because tokens are hexadecimal.
my $MARK = 'xyzzy';
my $LIST = "``` program-list\n```\n";
my sub front   ($words) { return "# $MARK $words\n\n$LIST" }
# One that takes some tenths of a second to read, so that a signal reaches the process that reads it, on a busy machine too.
my sub long_front ($words) { return front($words) . "\n" . ( '*a ' x 20_000 ) }
my sub details ($words) { return $SHIPPED{$DETAILS} =~ s/\n\n/\n\n$MARK $words\n\n/r }

my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
my $tenant    = $audiences->tenant;

my $other = Registry::DAO::Tenant->provision( $db, { name => 'Kilnyard', slug => 'kilnyard', users => [] } );
accept_solo( $db, $other );
my %in = map { $_ => $dao->connect_schema($_)->db } qw( clayhouse kilnyard );

# A second admin of the same tenant.
my $second = Registry::DAO::User->create( $db, { username => 'clay_second', name => 'Second <Admin>', user_type => 'admin', email => 'second@clayhouse.test' } );
$tenant->add_user( $db, $second, 0, 'admin' );
$db->query( 'SELECT copy_user(dest_schema => ?, user_id => ?)', 'clayhouse', $second->id );
my $theirs = Test::Registry::Mojo->new('Registry');
$theirs->ua->max_redirects(0);
authenticate_as( $theirs, $second );
my $mine    = $audiences->client('tenant admin');
my $visitor = $audiences->client('visitor, tenant');
my %HOST    = ( Host => $audiences->tenant_host );

Registry::DAO::Location->create( $in{clayhouse}, { name => 'Old <Hall>', slug => 'old-hall', time_zone => 'America/New_York' } );
Registry::DAO::Location->create( $in{clayhouse}, { name => 'Annexe', slug => 'The Annexe ', time_zone => 'America/New_York' } );
Registry::DAO::ProgramType->create( $in{clayhouse}, { name => 'Evening Clay', slug => 'evening-clay' } );

# All that the applications log, at the level that tells the most.
my @logged;
for my $app ( map { $_->app } $mine, $theirs, $visitor ) {
    $app->log->level('trace')->unsubscribe('message');
    $app->log->on( message => sub ( $, $level, @lines ) { push @logged, "[$level] @lines" } );
}

my sub rows ( $slug = 'clayhouse' ) { return $in{$slug}->query('SELECT id, page, source, saved_by FROM theme_pages ORDER BY saved_at, id')->hashes->to_array }
my sub sources () { return [ map { $_->{source} } rows()->@* ] }
my sub is_own ( $slug = 'clayhouse' ) { return Registry::DAO::ThemeSettings->of( $in{$slug} )->is_own ? 1 : 0 }
my sub set_own ($is_own) { Registry::DAO::ThemeSettings->save( $in{clayhouse}, { version => 1, is_own => $is_own } ); return }
my sub start_again ( $is_own = 0 ) {
    $_->query('DELETE FROM theme_pages') for values %in;
    set_own($is_own);
    @logged = ();
    return;
}

my sub words_of ($node)            { return $node->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr }
my sub at       ( $t, $selector ) { return $t->tx->res->dom->at($selector) }

# What a browser takes from a textarea or a pre: it makes all line ends one kind, and drops the first line break.
my sub text_in ( $t, $selector ) { my $node = at( $t, $selector ); return $node && $node->text =~ s/\r\n?/\n/gr =~ s/\A\n//r }
my sub said ( $t, $role = 'alert' ) { my $node = at( $t, "[data-page-editor] [role=$role]" ); return $node ? words_of($node) : '' }

# Nothing that was typed is in a run or in the log. The word may stand there percent-encoded or in JSON.
my sub nothing_kept_ok ($what) {
    my $runs = $in{clayhouse}->query('SELECT coalesce(data::text, $$$$) FROM workflow_runs')->arrays->flatten;
    my @found = grep {/$MARK/i} $runs->each, @logged;
    ok $runs->size && !@found, "$what: no run and no line of the log holds what was typed" or diag map { substr( $_, 0, 300 ) . "\n" } @found;
    return;
}

# Opens a page and returns its form as a browser would send it: { action, fields }.
my sub form_in ($t) {
    my $form = at( $t, 'form[data-page-form]' ) or return undef;
    my %fields = map { $_->{name} => $_->{value} } $form->find('input[type=hidden], input[type=checkbox][checked]')->each;
    return { action => $form->{action}, fields => { %fields, do => $form->at('button[name=do]')->{value}, source => text_in( $t, 'textarea[name=source]' ) } };
}
my sub open_page ( $t, $page ) {
    $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $page ) => {%HOST} )->status_is(200);
    return form_in($t);
}

# Sends the form with these fields in place of its own, with the line ends that a browser sends, and returns the form that comes back.
my sub send_form ( $t, $form, %but ) {
    my %headers = ( %HOST, ( delete $but{headers} // {} )->%* );
    my %fields  = ( $form->{fields}->%*, %but );
    delete @fields{ grep { !defined $fields{$_} } keys %fields };
    $fields{source} = $fields{source} =~ s/\n/\r\n/gr if defined $fields{source};
    $t->post_ok( $form->{action} => \%headers => form => \%fields )->status_is(200);
    nothing_kept_ok('after it');
    return form_in($t);
}

# The text is in the box, to the letter, and the page says that it is not saved.
my sub text_kept_ok ( $t, $text, $what ) {
    ok( ( text_in( $t, 'textarea[name=source]' ) // '' ) eq $text, "$what: the text is in the box, to the letter" );
    ok at( $t, 'textarea[name=source][data-unsaved]' ), "$what: which is marked as not saved";
    ok at( $t, '[data-page-editor] [role=alert][tabindex="-1"][autofocus]' ), "$what: the focus is on what is said";
    unlike words_of( at( $t, '[data-page-editor]' ) ), qr/Everyone sees this now/, "$what: and nobody is said to see it";
    return;
}

my sub visit ( $t = $visitor, $host = $audiences->tenant_host ) { return $t->get_ok( '/' => { Host => $host } )->status_is(200)->tx->res->dom }

# A promise that nobody waits for has settled once a later reading of the same tenant has.
my sub settle_all () {
    Registry::PageReader->read_p( [ { version => 1, name => $FRONT, source => $LIST } ], { tenant => 'clayhouse' } )->wait;
    return;
}

subtest 'a page is opened with its text and its help' => sub {
    start_again();
    my %title = ( $FRONT => 'Front page: programs', $DETAILS => 'Adding or changing a location' );
    for my $page ( sort keys %title ) {
        my $form = open_page( $mine, $page );
        is words_of( at( $mine, '[data-page-editor] h1' ) ), $title{$page}, "$page: by the name people use";
        ok $form->{fields}{source} eq $SHIPPED{$page}, 'with the text of its file';
        is_deeply [ $form->{fields}->@{qw( page opened do )} ], [ $page, '', 'save' ], 'and a form that knows of no revision';
        ok !at( $mine, '[data-unsaved]' ), 'nothing is unsaved';
        is said($mine), '', 'and nothing is wrong';
        like words_of( at( $mine, 'form[data-page-form]' ) ), $page eq $FRONT ? qr/Everyone sees this at once\. Preview it first\./ : qr/Staff and admins see this at once\. Preview it first\./, 'it is said who sees a save';
    }
    my sub headings () { return $mine->tx->res->dom->find('.page-help h2')->map( sub { words_of($_) } )->to_array }
    open_page( $mine, $DETAILS );
    is_deeply headings(), [ 'How to write', 'Words we fill in', 'Lists to choose from', 'Questions on the form' ], 'the help of the form, without a heading that has nothing under it';
    like words_of( at( $mine, '.page-help' ) ), qr/Use it in headings and sentences, not inside a form\./, 'and where a value may not stand';
    open_page( $mine, $FRONT );
    is_deeply headings(), [ 'How to write', 'Words we fill in', 'Ready-made parts (platform web components)', 'Your places and kinds of program' ], 'that of the front page';
    my $help = words_of( at( $mine, '.page-help' ) );
    like $help, qr/You can add a line: location (?:old-hall|"The Annexe ") Shows only the programs at this place\. Your other places are listed below\. program-type/, 'each line to add stands apart';
    unlike $help, qr/``` program-list location/, 'and not in the block that is copied';
    my $records = $mine->tx->res->dom->find('[data-records] li')->map('all_text')->to_array;
    is_deeply [ grep {/Hall|Annexe|Evening/} @$records ], [ 'Type "The Annexe " for Annexe', 'Type old-hall for Old <Hall>', 'Type evening-clay for Evening Clay' ],
        'the records of the tenant, as they must be typed';

    # A stored text that starts with blank lines.
    start_again(1);
    my $blank = "\n\n" . front('after two blank lines');
    $in{clayhouse}->insert( 'theme_pages', { page => $FRONT, source => $blank, base_version => 1, saved_by => $second->id } );
    my $form = open_page( $mine, $FRONT );
    ok $form->{fields}{source} eq $blank, 'blank lines at the start are there';
    is $form->{fields}{opened}, rows()->[0]{id}, 'the form knows the revision';
    ok !exists $form->{fields}{make_own} && !at( $mine, '[name=make_own]' ), 'and asks nothing';

    # One that has a problem opens with its own text and what is wrong.
    my $broken = "# $MARK broken\n\n{{no.such}}\n\n$LIST";
    $in{clayhouse}->insert( 'theme_pages', { page => $FRONT, source => $broken, base_version => 1, saved_by => $second->id } );
    $form = open_page( $mine, $FRONT );
    ok $form->{fields}{source} eq $broken, 'an own page with a problem has its own text';
    like said($mine), qr/This page has a problem\. Visitors see the original page\. Line 3, "\{\{no\.such\}\}": /, 'its error, and what visitors see';
    ok !at( $mine, '[data-unsaved]' ), 'nothing is unsaved';

    set_own(0);
    $form = open_page( $mine, $FRONT );
    ok $form->{fields}{source} eq $SHIPPED{$FRONT}, 'while visitors see the original, that is what opens';
    is $form->{fields}{opened}, rows()->[-1]{id}, 'and the form knows the newest revision all the same';
    like words_of( at( $mine, '[data-page-editor]' ) ), qr/You are looking at the original page, which visitors see\. You have your own version, version 2, of \w+ \d+, \d{4} at [\d:]+ [AP]M UTC: see its history\./, 'which is said';
    is at( $mine, '[data-page-editor] .panel-muted a' )->{href}, '/page-editor?page=tenant-storefront%2Fprogram-listing&view=history', 'with a link to it';

    for my $unknown ( 'no/such', '', "$FRONT\n", 'page-editor/pages', '../x' ) {
        $mine->get_ok( Mojo::URL->new('/page-editor')->query( page => $unknown ) => {%HOST} )->status_is( 404, 'no such page: ' . url_escape $unknown );
    }
    $mine->get_ok( "/page-editor?page=$FRONT&page=$FRONT" => {%HOST} )->status_is( 404, 'nor two at once' );
    $in{clayhouse}->query(q{UPDATE workflows SET slug = 'gone' WHERE slug = 'location-management'});
    $mine->get_ok( "/page-editor?page=$DETAILS" => {%HOST} )->status_is( 404, 'nor one whose workflow the tenant lacks' );

    # Somebody who writes it at that moment keeps the text.
    set_own(1);
    my $lost = details('of a page that went');
    send_form( $mine, $form, page => $DETAILS, source => $lost );
    text_kept_ok( $mine, $lost, 'a page that went' );
    like said($mine), qr/There is no page called "\Q$DETAILS\E" here now\. Nothing is saved/, 'which is said';
    $in{clayhouse}->query(q{UPDATE workflows SET slug = 'location-management' WHERE slug = 'gone'});
};

subtest 'the ways on from a page' => sub {
    start_again(1);
    my $links = sub { return [ map { [ $_->text, $_->{href} ] } $mine->tx->res->dom->find('form[data-page-form] ~ .item-meta-row a')->each ] };
    my $both  = [ [ 'History', '/page-editor?page=tenant-storefront%2Fprogram-listing&view=history' ], [ 'All pages', '/page-editor' ] ];
    my $form  = open_page( $mine, $FRONT );
    is_deeply $links->(), $both, 'the history and the list, below the box';
    send_form( $mine, $form, source => "# $MARK\n" );
    is_deeply $links->(), $both, 'after a mistake too';
};

subtest 'why nobody can open a page' => sub {
    my $why  = 'Nobody can open this page now, because your plan does not include it.';
    my $said = sub { return words_of( at( $mine, 'form[data-page-form]' ) ) };
    my $kept = sub { return scalar( () = words_of( at( $mine, '[data-page-editor]' ) ) =~ /Your text is kept\./g ) };
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    for my $is_own ( 1, 0 ) {
        start_again($is_own);
        my $form = open_page( $mine, $DETAILS );
        like $said->(), qr/\Q$why\E\z/, 'it is said beside Save';
        is $kept->(), 0, 'the original text is not called theirs';
        $in{clayhouse}->insert( 'theme_pages', { page => $DETAILS, source => details('ours'), base_version => 1, saved_by => $second->id } );
        open_page( $mine, $DETAILS );
        like $said->(), qr/\Q$why\E Your text is kept\.\z/, 'one of their own is kept';
        is $kept->(), 1, 'which is said once';
    }
    set_own(1);
    my $form = open_page( $mine, $DETAILS );
    send_form( $mine, $form, source => "# $MARK\n" );
    is $kept->(), 0, 'a text that is refused is not said to be kept';
    send_form( $mine, $form, source => details('again') );
    is $kept->(), 1, 'one that is saved is, once';
    $in{clayhouse}->insert( 'theme_pages', { page => $DETAILS, source => "# $MARK\n", base_version => 1, saved_by => $second->id } );
    open_page( $mine, $DETAILS );
    like said($mine), qr/\AThis page has a problem\. \Q$why\E Line/, 'with a problem too';
    is $kept->(), 1, 'and it is kept, once';
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});
};

subtest 'a save is shown at the next request' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );
    my $back = send_form( $mine, $form, source => front('Spring') );
    is said( $mine, 'status' ), 'Saved. Everyone sees this now. See the page Go on with this page', 'it says so';
    ok at( $mine, '[data-page-editor] [role=status][tabindex="-1"][autofocus]' ), 'with the focus on it';
    is_deeply $mine->tx->res->dom->find('[data-page-editor] [role=status] a')->map( attr => 'href' )->to_array, [ '/', '/page-editor?page=tenant-storefront%2Fprogram-listing' ], 'the links';
    ok !at( $mine, '[data-unsaved]' ), 'nothing is unsaved';
    is_deeply sources(), [ front('Spring') ], 'it is stored with one kind of line end';
    is rows()->[0]{saved_by}, ( grep { $_->[0] eq 'tenant admin' } $audiences->audiences )[0][1]->id, 'by who saved it';
    is $back->{fields}{opened}, rows()->[0]{id}, 'the form that comes back has the new revision';
    like words_of( visit()->at('main') ), qr/$MARK Spring/, 'a visitor sees it';
    unlike words_of( visit( $visitor, 'kilnyard.localhost' )->at('main') ), qr/$MARK/, "but not at the other tenant's";
    is scalar rows('kilnyard')->@*, 0, 'which has no revision';

    send_form( $mine, $back, source => front('Summer') );
    like said( $mine, 'status' ), qr/\ASaved\./, 'the form that came back saves again';
    like words_of( visit()->at('main') ), qr/$MARK Summer/, 'and a visitor sees that';
    is open_page( $mine, $FRONT )->{fields}{source}, front('Summer'), 'the way back to the editor opens it';
    $mine->get_ok( '/page-editor' => {%HOST} );
    like words_of( at( $mine, qq{[data-page="$FRONT"][data-state=own]} ) ), qr/Changed by Tenant Admin, /, 'the list has the new state, with the name';

    $form = open_page( $mine, $DETAILS );
    send_form( $mine, $form );
    is said( $mine, 'status' ), 'Nothing was changed. See the page Go on with this page', 'the original text saved as it is changes nothing';
    is scalar rows()->@*, 2, 'and stores nothing';

    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    send_form( $mine, $form, source => details('nobody sees') );
    is said( $mine, 'status' ), 'Saved. Nobody can open this page now, because your plan does not include it. Your text is kept. Go on with this page', 'of a page that nobody can open, that is said';
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});
};

subtest 'a mistake keeps the text and lists every error' => sub {
    start_again(1);
    my $before = words_of( visit()->at('main') );
    my $form   = open_page( $mine, $FRONT );
    my $wrong  = "\n# $MARK & \"wrong\"\n\n{{no.such}}\n\n``` program-list\nlocation nowhere-at-all\n```\n\n``` form x\ntext-input\n```\n  trailing  \n\n";
    for my $headers ( {}, { 'HX-Request' => 'true' } ) {
        my $what = keys %$headers ? 'with HX-Request' : 'without it';
        my $back = send_form( $mine, $form, source => $wrong, headers => $headers );
        text_kept_ok( $mine, $wrong, $what );
        my @errors = $mine->tx->res->dom->find('.page-errors li')->map( sub { words_of($_) } )->each;
        cmp_ok scalar @errors, '>=', 2, "$what: every error is listed";
        like $errors[0], qr/\ALine 4, "\{\{no\.such\}\}": \S/, "$what: the first with its line, and how that starts";
        like "@errors", qr/Line 10, "``` form x": \S/, "$what: and another";
        is_deeply [ $back->{fields}->@{qw(page opened)} ], [ $FRONT, '' ], "$what: the form can be sent again";
    }
    my $record = front('x') =~ s/(program-list\n)/$1location old-hal\n/r;
    send_form( $mine, $form, source => $record );
    like said($mine), qr/Line 4, "location old-hal": There is no location called old-hal\. Did you mean old-hall\?/, 'also what only the tenant can tell';
    is_deeply $mine->tx->res->dom->find('.page-errors code')->map('text')->to_array, [qw( old-hal old-hall )], 'what stands between backticks is code';
    text_kept_ok( $mine, $record, 'a record' );
    send_form( $mine, open_page( $mine, $DETAILS ), source => "# $MARK\n" );
    is_deeply $mine->tx->res->dom->find('.page-errors code')->map('text')->to_array, [ 'location', '``` form location' ], 'also when backticks stand in it';
    unlike said($mine) =~ s/``` form location//r, qr/`/, 'and no backtick is left over';
    send_form( $mine, $form, source => '' );
    like said($mine), qr/Nothing is saved\. Line 1: \S/, 'an empty text has a line without a quote';

    # Errors that are about more than one line, and about no line.
    my $open = "# $MARK\n\n$LIST\n``` program-list\nlocation old-hall\n\n# x\n";
    send_form( $mine, $form, source => $open );
    text_kept_ok( $mine, $open, 'a block that is not closed' );
    $in{clayhouse}->insert( 'theme_pages', { page => $FRONT, source => front($_), base_version => 1, saved_by => $second->id } ) for 1 .. 60;
    $form = open_page( $mine, $FRONT );
    send_form( $mine, $form, source => front('the 61st') );
    like said($mine), qr/\ANothing is saved\. Your pages were saved 60 times in the last hour\. Try again in 60 minutes\.\z/, 'too many saves have no line';
    text_kept_ok( $mine, front('the 61st'), 'too many saves' );
    is scalar rows()->@*, 60, 'nothing was stored';
    $in{clayhouse}->query('DELETE FROM theme_pages');
    is words_of( visit()->at('main') ), $before, 'and the storefront is as it was';
};

subtest 'the first save asks' => sub {
    start_again();
    my $form = open_page( $mine, $FRONT );
    ok at( $mine, 'input[name=make_own]:not([checked])' ), 'the box is there and not ticked';
    like words_of( at( $mine, 'form[data-page-form]' ) ),
        qr/Use my own pages\. Later improvements to the original pages will not change them\. Everything else still updates, and you can go back at any time\./, 'with what it means';
    my $back = send_form( $mine, $form, source => front('first') );
    is said($mine), 'Tick the box to use your own pages. Nothing is saved yet.', 'without the tick it asks';
    text_kept_ok( $mine, front('first'), 'the question' );
    is_deeply [ sources(), is_own() ], [ [], 0 ], 'nothing is stored';
    for my $no ( '0', '', 'on', 'yes' ) {
        send_form( $mine, $form, source => front('first'), make_own => $no );
        is_deeply [ sources(), is_own() ], [ [], 0 ], "nor with '$no'";
    }

    $back = send_form( $mine, $back, source => "# $MARK\n", make_own => 1 );
    is $back->{fields}{make_own}, 1, 'after a mistake the box is still ticked';
    is is_own(), 0, 'and nothing is decided';
    $back = send_form( $mine, $back, source => front('first') );
    like said( $mine, 'status' ), qr/\ASaved\. Everyone sees this now\./, 'with it, it is saved';
    is_deeply [ sources(), is_own() ], [ [ front('first') ], 1 ], 'and the tenant sees its own';
    like words_of( visit()->at('main') ), qr/$MARK first/, 'as a visitor does';
    ok !at( $mine, '[name=make_own]' ), 'the box is gone';
    send_form( $mine, $back, source => front('next') );
    like said( $mine, 'status' ), qr/\ASaved\./, 'the next save does not ask';

    # The original text, with a tick.
    start_again();
    send_form( $mine, open_page( $mine, $FRONT ), make_own => 1 );
    like said( $mine, 'status' ), qr/\AThis page was not changed\. Your own pages are shown from now on\./, 'a tick alone is told as what it is';
    is is_own(), 1, 'which it is';
};

subtest 'the question and the mistakes come in one answer' => sub {
    start_again();
    my $form  = open_page( $mine, $FRONT );
    my $wrong = "# $MARK\n\n{{no.such}}\n\n$LIST";
    my $back  = send_form( $mine, $form, source => $wrong );
    text_kept_ok( $mine, $wrong, 'both' );
    my @told = $mine->tx->res->dom->find('[role=alert]')->map( \&words_of )->each;
    is scalar @told, 2, 'two things are told';
    like $told[0], qr/\ANothing is saved\. Line 3, "\{\{no\.such\}\}": /, 'the mistake at the top';
    is words_of( at( $mine, '[role=alert] + .form-group > #make_own' )->parent->previous ), 'Tick the box to use your own pages. Nothing is saved yet.', 'and the question right above its box';
    is at( $mine, '#make_own' )->{'aria-describedby'}, at( $mine, '#make_own_asks' )->{id}, 'which it belongs to';
    is_deeply [ sources(), is_own() ], [ [], 0 ], 'nothing is stored';

    my $long = 'a' x 102_401;
    send_form( $mine, $form, source => $long );
    like said($mine), qr/This page is too long to read/, 'also of a text that is too long';
    ok at( $mine, '#make_own_asks' ), 'with the question';
};

subtest 'text that may show otherwise is saved, with a hint' => sub {
    start_again(1);
    my $pasted = "\x{2022} $MARK\n\x{2022} clay\n\n    in a box\n\n$LIST";
    my $back   = send_form( $mine, open_page( $mine, $FRONT ), source => $pasted );
    like said( $mine, 'status' ), qr/\ASaved\. Everyone sees this now\./, 'it is saved';
    is_deeply sources(), [$pasted], 'as it was typed';
    is_deeply $mine->tx->res->dom->find('[data-hints] li')->map( \&words_of )->to_array, [
        qq{Lines 1 to 2, "\x{2022} $MARK": These lines begin with \x{2022}. Begin each with - and a space to make a list.},
        'Line 4, "in a box": This line begins with spaces or a tab, so it shows in a grey box. Take them out if you do not want that.',
    ], 'and each hint has its lines';
    send_form( $mine, $back, source => front('plain') );
    ok !at( $mine, '[data-hints]' ), 'a text without any has none';
};

# A text that is refused is read like one that is stored. The limiter is switched off for the other subtests.
subtest 'a tenant may press Save twenty times in a minute' => sub {
    local $ENV{REGISTRY_RATE_LIMIT_DISABLED} = 0;
    local $Registry::Middleware::RateLimit::WINDOW_SECONDS = 600;    # no minute ends in the middle, however slow the machine
    start_again(1);
    my $notes = Mojo::File::tempfile();
    my $parse = CommonMark->can('parse_document');
    no warnings 'redefine';
    local *CommonMark::parse_document = sub (@args) { $notes->open('>>')->syswrite("read\n") if $args[1] =~ /$MARK/; return $parse->(@args) };
    my sub reads () { return scalar split /\n/, $notes->slurp }
    my $form  = open_page( $mine, $FRONT );
    my $wrong = "# $MARK {{no.such}}\n\n$LIST";
    for my $press ( 1 .. 20 ) { send_form( $mine, $form, source => $press == 20 ? front('stored') : $wrong ) }
    my $before = reads();
    cmp_ok $before, '>=', 20, 'each is read';

    my $told = 'Your pages were saved or put back too often within a minute, so nothing is saved. Wait a minute, and press Save again. Your text is still in the box.';
    for my $text ( $wrong, front('right') ) {
        send_form( $mine, $form, source => $text );
        is said($mine), $told, 'the next is told to wait';
        text_kept_ok( $mine, $text, 'who waits' );
    }
    is reads(), $before, 'and is not read';
    is scalar sources()->@*, 1, 'nor stored';
    send_form( $mine, $form, source => $wrong, _must_wait => 0 );
    is said($mine), $told, 'and no form says that it need not wait';
    send_form( $mine, $form, source => 'a' x 600_000 );
    like said($mine), qr/\AWhat you sent is too long to show here, and nothing is saved\./, 'a text that is too long to come back is told that';

    # Nothing else is held up. Another tenant's saves are in page-preview.t, where one application serves two.
    open_page( $mine, $FRONT );
    is words_of( visit()->at('main') ) =~ /$MARK stored/ ? 1 : 0, 1, 'visitors see the page';

    local $Registry::Middleware::RateLimit::WINDOW_SECONDS = 0;
    send_form( $mine, open_page( $mine, $FRONT ), source => front('later') );
    like said( $mine, 'status' ), qr/\ASaved\./, 'after the minute it is saved';
};

subtest 'who sees a page that not everyone can open' => sub {
    start_again(1);
    send_form( $mine, open_page( $mine, $DETAILS ), source => details('ours') );
    like said( $mine, 'status' ), qr/\ASaved\. Staff and admins see this now\./, 'is said after a save';
    my sub screen ($view) { $mine->get_ok( Mojo::URL->new('/page-editor')->query($view) => {%HOST} )->status_is(200); return words_of( at( $mine, '[data-page-editor]' ) ) }
    my @history = ( page => $DETAILS, view => 'history' );
    like screen( [@history] ), qr/Staff and admins see it at once, and your versions stay.*Staff and admins see this version now\./, 'in the history';
    set_own(0);
    like screen( [@history] ), qr/Staff and admins see the original page now\./, 'while the original pages are shown';
    like screen( [ page => $DETAILS ] ), qr/You are looking at the original page, which staff and admins see\./, 'on the page';
    like words_of( at( $mine, '[data-page-editor]' ) ), qr/Staff and admins see this at once/, '... beside Save';
    like screen( [] ), qr/You have your own version\. Staff and admins see the original.*If you press this, staff and admins see your versions of: Adding/, 'in the list';
    set_own(1);
    $in{clayhouse}->insert( 'theme_pages', { page => $DETAILS, source => "# $MARK\n", base_version => 1, saved_by => $second->id } );
    like screen( [ page => $DETAILS ] ), qr/This page has a problem\. Staff and admins see the original page\./, 'with a problem';
    like screen( [] ), qr/Has a problem.*Staff and admins see the original page\./, '... in the list too';
    unlike screen( [@history] ), qr/visitors/i, 'and no visitor is named';
};

subtest 'the question names the pages that come back' => sub {
    start_again(1);
    send_form( $mine, open_page( $mine, $FRONT ),   source => front('kept') );
    send_form( $mine, open_page( $mine, $DETAILS ), source => details('kept') );
    set_own(0);
    my $form = open_page( $mine, $FRONT );
    my $also = qr/Staff and admins will also see your versions of: Adding or changing a location\./;
    like words_of( at( $mine, 'form[data-page-form]' ) ), $also, 'when it is opened';
    send_form( $mine, $form, source => front('again') );
    like words_of( at( $mine, 'form[data-page-form]' ) ), $also, 'and when it asks';
    unlike words_of( at( $mine, 'form[data-page-form]' ) ), qr/versions of:[^.]*Front page/, 'but not the page itself';

    # One that was put back to the original text is none that comes back.
    $in{clayhouse}->insert( 'theme_pages', { page => $DETAILS, source => $SHIPPED{$DETAILS}, base_version => 1, saved_by => $second->id } );
    open_page( $mine, $FRONT );
    unlike words_of( at( $mine, 'form[data-page-form]' ) ), qr/will also see/, 'nor one with the original text';
};

subtest 'somebody else saved meanwhile' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );
    send_form( $theirs, open_page( $theirs, $FRONT ), source => "\n" . front('theirs') );
    my $back = send_form( $mine, $form, source => front('mine') );
    like said($mine), qr/\ASecond <Admin> saved this page on \w+ \d\d, \d{4} at [\d:]+ [AP]M UTC, after you opened it\. Nothing of yours is saved\.\z/, 'who and when';
    text_kept_ok( $mine, front('mine'), 'a clash' );
    is text_in( $mine, 'pre[data-saved-source]' ), "\n" . front('theirs'), 'their text is beside it, to the letter';
    is words_of( at( $mine, '.saved-version h2' ) ), 'The saved one: version 1', 'with its number in the history';
    is_deeply sources(), [ "\n" . front('theirs') ], 'nothing of mine is stored';
    is words_of( at( $mine, 'button[name=do]' ) ), 'Replace it with mine', 'the button says what it does';

    my $keep = $mine->tx->res->dom->find('form[data-page-form] a')->first;
    is words_of($keep), 'Keep the saved one', 'and the link';
    $mine->get_ok( $keep->{href} => {%HOST} )->status_is(200);
    is form_in($mine)->{fields}{source}, "\n" . front('theirs'), 'which shows theirs';

    # A mistake on the way does not forget which version was seen.
    $back = send_form( $mine, $back, source => "# $MARK\n" );
    $back = send_form( $mine, $back, source => front('mine') );
    like said( $mine, 'status' ), qr/\ASaved\./, 'mine takes its place';
    is_deeply sources(), [ "\n" . front('theirs'), front('mine') ], 'and theirs stays in the history';

    # A name that is not known here, and an id that is no revision of this page.
    $in{clayhouse}->insert( 'theme_pages', { page => $FRONT, source => front('gone'), base_version => 1, saved_by => '11111111-2222-4333-8444-555555555555' } );
    send_form( $mine, $back, source => front('late') );
    like said($mine), qr/\ASomeone who has left saved this page on /, 'someone who has left';
    for my $opened ( 'no id', '11111111-2222-4333-8444-555555555555', undef ) {
        my $again = send_form( $mine, $back, source => front('blind'), opened => $opened );
        like said($mine), qr/saved this page on /, 'a form that knows no revision replaces none: ' . ( $opened // 'none' );
        is $again->{fields}{opened}, rows()->[-1]{id}, 'and now it has seen the newest';
    }
    is scalar rows()->@*, 3, 'nothing was stored';
};

subtest 'two tabs of one browser' => sub {
    start_again(1);
    my ( $older, $newer ) = map { open_page( $mine, $FRONT ) } 1 .. 2;
    is $older->{action}, $newer->{action}, 'they share a run';
    send_form( $mine, $newer, source => front('newer tab') );
    send_form( $mine, $older, source => front('older tab') );
    like said($mine), qr/\AYou saved this page on .*, in another tab or before you pressed Back\. The text in the box is not saved\.\z/, 'on one page, the older form is refused';
    text_kept_ok( $mine, front('older tab'), 'the older tab' );
    is_deeply sources(), [ front('newer tab') ], 'and one is stored';

    start_again(1);
    my %form = map { $_ => open_page( $mine, $_ ) } $FRONT, $DETAILS;
    send_form( $mine, $form{$FRONT},   source => front('one') );
    send_form( $mine, $form{$DETAILS}, source => details('two') );
    like said( $mine, 'status' ), qr/\ASaved\./, 'on two pages, each is saved';
    is_deeply { map { @$_{qw(page source)} } rows()->@* }, { $FRONT => front('one'), $DETAILS => details('two') }, 'as itself';
};

subtest 'your own save after Back is told as yours' => sub {
    start_again();
    my $form = open_page( $mine, $FRONT );
    for ( 1 .. 2 ) {
        send_form( $mine, $form, source => front('once'), make_own => 1 );
        like said( $mine, 'status' ), qr/\ASaved\. Everyone sees this now\./, 'the same form, sent twice, is saved';
        is_deeply sources(), [ front('once') ], 'with one row';
    }
    send_form( $mine, $form, source => front('after Back'), make_own => 1 );
    like said($mine), qr/\AYou saved this page on /, 'with another text it is told as my own save';
    unlike words_of( at( $mine, '[data-page-editor]' ) ), qr/Tenant Admin saved|after you opened it/, "and not as somebody's";
    text_kept_ok( $mine, front('after Back'), 'after Back' );
};

subtest 'a save after going back to the shipped pages' => sub {
    start_again(1);
    send_form( $theirs, open_page( $theirs, $FRONT ), source => front('long ago') );
    set_own(0);
    my $form = open_page( $mine, $FRONT );
    ok $form->{fields}{source} eq $SHIPPED{$FRONT}, 'the original opens';
    send_form( $mine, $form, source => front('anew'), make_own => 1 );
    like said( $mine, 'status' ), qr/\ASaved\. Everyone sees this now\./, 'and the save is not called a clash';
    is_deeply [ sources(), is_own() ], [ [ front('long ago'), front('anew') ], 1 ], 'both are there';
};

subtest 'a page pasted from a word processor' => sub {
    start_again(1);
    my $line  = "\x{201c}Clay\x{201d} \x{2013} it\x{2019}s\tfun\x{2026} caf\x{e9}\x{a0}open\n\n";
    my $paste = front('pasted') . "\n" . $line x int( 80_000 / length $line );
    cmp_ok length $paste, '>', 79_000, 'a long text';
    my $form = open_page( $mine, $FRONT );
    send_form( $mine, $form, source => $paste );
    like said( $mine, 'status' ), qr/\ASaved\./, 'it is saved';
    ok sources()->[0] eq $paste, 'to the letter';
    ok open_page( $mine, $FRONT )->{fields}{source} eq $paste, 'and opens so';
    like words_of( visit()->at('main') ), qr/\x{201c}Clay\x{201d} \x{2013} it\x{2019}s fun/, 'and is shown';
};

subtest 'a page that is too slow keeps the text' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );

    # Held, so that the clock stops it whatever the machine.
    reading_child()->then( sub ($pid) { kill STOP => $pid } );
    send_form( $mine, $form, source => long_front('slow') );
    like said($mine), qr/\ANothing is saved\. This page takes too long to read\./, 'too slow, without a line';
    text_kept_ok( $mine, long_front('slow'), 'too slow' );

    my $held;
    reading_child()->then( sub ($pid) { $held = $pid; kill STOP => $pid } );
    my @line = map { Registry::PageReader->read_p( [ { version => 1, name => $FRONT, source => $LIST } ], { tenant => 'clayhouse' } ) } 1 .. 4;
    send_form( $mine, $form, source => front('busy') );
    like said($mine), qr/\ANothing is saved\. We are busy just now\./, 'a full line, without a line of the text';
    text_kept_ok( $mine, front('busy'), 'a full line' );
    kill CONT => $held;
    Mojo::Promise->all(@line)->wait;
    is_deeply sources(), [], 'nothing is stored';
};

subtest 'a reading that fails keeps the text' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );
    reading_child()->then( sub ($pid) { kill KILL => $pid } );
    my $back = send_form( $mine, $form, source => long_front('killed') );
    is said($mine), 'Something went wrong, and nothing was saved. Try again.', 'the process dies';
    text_kept_ok( $mine, long_front('killed'), 'the process dies' );
    my @errors = grep {/\A\[error\]/} @logged;
    is scalar @errors, 1, 'one line in the log';
    like $errors[0], qr/The page \Q$FRONT\E was not saved: .*ended by signal 9/, 'says why';

    # A database that refuses, and tells the text in its second line.
    @logged = ();
    $in{clayhouse}->query(q{CREATE FUNCTION refuse_it() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION '%', repeat( 'long ', 100 ) USING DETAIL = NEW.source; END $$});
    $in{clayhouse}->query('CREATE TRIGGER refuse_it BEFORE INSERT ON theme_pages FOR EACH ROW EXECUTE FUNCTION refuse_it()');
    $back = send_form( $mine, $back, source => front('refused') );
    is said($mine), 'Something went wrong, and nothing was saved. Try again.', 'the database refuses';
    text_kept_ok( $mine, front('refused'), 'the database refuses' );
    @errors = grep {/\A\[error\]/} @logged;
    is scalar @errors, 1, 'one line in the log';
    unlike $errors[0], qr/\n./, 'and no more than one';
    cmp_ok length $errors[0], '<', 300, 'which is short';
    $in{clayhouse}->query('DROP FUNCTION refuse_it() CASCADE');
    send_form( $mine, $back );
    like said( $mine, 'status' ), qr/\ASaved\./, 'the form that came back can be sent again';
};

subtest 'the shipped pages came back while you wrote' => sub {
    start_again(1);
    send_form( $mine, open_page( $mine, $DETAILS ), source => details('other') );
    my $form = open_page( $mine, $FRONT );
    set_own(0);
    send_form( $mine, $form, source => front('unaware') );
    is said($mine), 'Tick the box to use your own pages. Nothing is saved yet.', 'the question is asked';
    text_kept_ok( $mine, front('unaware'), 'the question' );
    like words_of( at( $mine, 'form[data-page-form]' ) ), qr/Staff and admins will also see your versions of: Adding or changing a location\./, 'with the other pages';
    is_deeply [ sources(), is_own() ], [ [ details('other') ], 0 ], 'nothing is stored';

    # While the text is read.
    set_own(1);
    reading_child()->then( sub ($) { set_own(0) } );
    my $back = send_form( $mine, $form, source => front('unaware') );
    is is_own(), 0, 'what the other admin decided stays';
    is_deeply sources(), [ details('other'), front('unaware') ], 'the text is stored';
    like said( $mine, 'status' ), qr/\AYour text is saved, but visitors see the original page: /, 'and it says who sees what';
    unlike words_of( at( $mine, '[data-page-editor]' ) ), qr/Everyone sees this now/, 'nobody is said to see it';
    unlike words_of( visit()->at('main') ), qr/$MARK/, 'and nobody does';
    send_form( $mine, $back, make_own => 1 );
    like said( $mine, 'status' ), qr/\ASaved\. Everyone sees this now\./, 'with the box ticked, people do';
    like words_of( visit()->at('main') ), qr/$MARK unaware/, 'as a visitor finds';
};

subtest 'a third save while you were choosing' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );
    my $them = send_form( $theirs, open_page( $theirs, $FRONT ), source => front('second') );
    my $choosing = send_form( $mine, $form, source => front('mine') );
    is text_in( $mine, 'pre[data-saved-source]' ), front('second'), 'the version that was there';
    send_form( $theirs, $them, source => front('third') );
    my $again = send_form( $mine, $choosing );
    is text_in( $mine, 'pre[data-saved-source]' ), front('third'), 'the newest is shown';
    text_kept_ok( $mine, front('mine'), 'the third save' );
    is_deeply sources(), [ front('second'), front('third') ], 'and nothing is stored';
    send_form( $mine, $again );
    is sources()->[-1], front('mine'), 'once it was seen, mine takes its place';
};

subtest 'a page at the limit and one over it come back whole' => sub {
    start_again(1);
    my $words = "\x{1f3fa} \x{645}\x{631}\x{62d}\x{628}\x{627} \x{1f468}\x{200d}\x{1f469}\x{200d}\x{1f467}\n";
    my $start = front('long') . "\n";
    my $most  = $start . substr $words x 10_000, 0, 102_400 - length $start;
    is length $most, 102_400, 'as long as a page may be';
    my $form = open_page( $mine, $FRONT );
    send_form( $mine, $form, source => $most );
    like said( $mine, 'status' ), qr/\ASaved\./, 'it is saved, with the line ends of a browser';
    ok sources()->[0] eq $most, 'to the letter';
    $form = open_page( $mine, $FRONT );
    ok $form->{fields}{source} eq $most, 'and opens so';

    my $over = $start . substr $words x 30_000, 0, 300_000 - length $start;
    send_form( $mine, $form, source => $over );
    like said($mine), qr/This page is too long to read/, '300,000 characters are refused';
    text_kept_ok( $mine, $over, '300,000 characters' );
    my $html = front('from a site') . join '', map {"<p class=\"c$_\"><b>Clay $_</b></p>\n\n"} 1 .. 150;
    send_form( $mine, $form, source => $html );
    like said($mine), qr/more mistakes than the 100 told here/, 'and more than a hundred mistakes';
    text_kept_ok( $mine, $html, 'more than a hundred mistakes' );
    is scalar rows()->@*, 1, 'nothing more is stored';
};

# Sends this body as it is, and returns the answer.
my sub send_body ( $address, $type, $body ) {
    my $ua = $mine->ua;
    $mine->tx( $ua->start( $ua->build_tx( POST => $address => { %HOST, 'Content-Type' => $type } => $body ) ) );
    return $mine->tx->res;
}

# The fields of the form with this text, in the order of the page, as a browser sends them.
my sub in_order ( $form, $source, %but ) {
    my %fields = ( $form->{fields}->%*, make_own => 1, %but, source => $source );
    return map { [ $_ => $fields{$_} ] } qw( csrf_token page opened source make_own do );
}

subtest 'a request that is cut says so' => sub {
    start_again(1);
    my $form   = open_page( $mine, $FRONT );
    my $too    = 'x' x ( 17 * 1024 * 1024 );
    my %fields = map { @$_ } in_order( $form, "$MARK $too" );
    my %order  = (
        "the browser's" => [qw( csrf_token page opened source make_own do )],
        'do first'      => [qw( csrf_token page opened make_own do source )],
        'page last'     => [qw( csrf_token do source opened page )],
    );
    for my $what ( sort keys %order ) {
        @logged = ();
        my $res = send_body( $form->{action}, 'application/x-www-form-urlencoded', join '&', map { "$_=" . url_escape $fields{$_} } $order{$what}->@* );
        is $res->code, 200, "$what: it is answered";
        is said($mine), 'What you sent is too long to show here, and nothing is saved. Press Back to have your text whole, and make it shorter.', "$what: and says that it was cut";
        ok at( $mine, '[data-page-editor] [role=alert][tabindex="-1"][autofocus]' ), "$what: with the focus on it";
        cmp_ok length $res->body, '<', 100_000, "$what: the part that came is not shown as if it were whole";
        is_deeply sources(), [], "$what: nor stored";
        nothing_kept_ok($what);
    }
};

subtest 'a text far over the limit does not hold the server up' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );
    my $many = 15_500_000;
    my $part = 'part-of-a-form';
    my $time_of = sub ($source, %but) {
        my $body = join( '', map {"--$part\r\nContent-Disposition: form-data; name=\"$_->[0]\"\r\n\r\n$_->[1]\r\n"} in_order( $form, $source, %but ) ) . "--$part--\r\n";
        my $res;
        my $time = least_cpu_time( 1, sub { $res = send_body( $form->{action}, "multipart/form-data; boundary=$part", $body ) } );
        return ( $time, $res );
    };

    # A post that asks for nothing takes a sixth of a second, and the slowest of these took 7.8.
    my %text = ( 'line breaks' => "\n" x $many . 'a', x => 'x' x $many, 'ampersands' => '&' x $many, quotes => '"' x $many, 'carriage returns' => "\r" x $many, 'both line ends' => "\r\n" x ( $many / 2 ) );
    for my $what ( sort keys %text ) {
        for my $page ( $FRONT, 'no/such' ) {
            my ( $time, $res ) = $time_of->( $text{$what}, page => $page );
            is $res->code, 200, "$what, $page: it is answered";
            like said($mine), qr/\AWhat you sent is too long to show here, and nothing is saved\./, 'and says so';
            cmp_ok $time, '<', 1, 'in less than a second of the processor';
        }
    }

    # The most that is shown again, and one more.
    my $most = '&' x 500_000;
    my ( $time, $res ) = $time_of->($most);
    ok text_in( $mine, 'textarea[name=source]' ) eq $most, 'half a million characters are shown again, to the letter';
    like said($mine), qr/\ANothing is saved\. This page is too long to read/, 'with what is wrong';
    cmp_ok $time, '<', 1, 'in less than a second too';
    $time_of->("&$most");
    ok !at( $mine, 'textarea' ), 'one more is not';
    is_deeply sources(), [], 'nothing is stored';
};

subtest 'a browser that has left loses no save' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );
    my @warned;
    local $SIG{__WARN__} = sub ($warning) { push @warned, $warning };
    my $cookies = join '; ', map { $_->name . '=' . $_->value } $mine->ua->cookie_jar->all->@*;
    my $body    = Mojo::Parameters->new( { $form->{fields}->%*, source => front('and gone') }->%* )->to_string;
    my $pid;
    my $reading = reading_child()->then( sub ($child) { kill STOP => $pid = $child } );
    my $left    = 0;
    Mojo::IOLoop->client( { port => $mine->ua->server->nb_url->port } => sub ( $, $error, $stream ) {
        $stream->on( close => sub { $left = 1 } );
        $stream->write( "POST $form->{action} HTTP/1.1\r\nHost: $HOST{Host}\r\nCookie: $cookies\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: "
                . length($body) . "\r\n\r\n$body" );
        $reading->then( sub { shutdown $stream->handle, 2 } );
    } );
    my $deadline = steady_time() + 15;
    my $tick     = Mojo::IOLoop->recurring( 0.02 => sub { } );
    my $wait     = sub ($until) { Mojo::IOLoop->one_tick while !$until->() && steady_time() < $deadline };
    $wait->( sub {$left} );
    ok $left && $pid, 'the browser left while the text was read';
    is_deeply sources(), [], 'before anything was stored';
    Mojo::IOLoop->one_tick for 1 .. 5;
    kill CONT => $pid if $pid;
    $wait->( sub { sources()->@* } );
    Mojo::IOLoop->one_tick for 1 .. 20;
    Mojo::IOLoop->remove($tick);
    is_deeply sources(), [ front('and gone') ], 'it is stored all the same';
    is_deeply [ @warned, grep {/\A\[(?:error|fatal)\]/} @logged ], [], 'and nothing went wrong';
};

subtest 'the run and the log hold nothing typed' => sub {
    start_again(1);
    my $form = open_page( $mine, $FRONT );
    send_form( $mine, $form, map { $_ => "$MARK $_" } qw( name note source do extra ) );
    send_form( $mine, $form, source => "# $MARK\n" );
    ok scalar( grep {/\A\[(?:trace|debug)\]/} @logged ), 'the log tells of the requests';
    my $runs = $in{clayhouse}->query(q{SELECT data::text FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = 'page-editor'})->arrays->flatten;
    ok $runs->size, 'there are runs';
    is_deeply $runs->grep(qr/$MARK|source|opened|make_own/)->to_array, [], 'and none has a field of the form';
    nothing_kept_ok('at the end');
};

subtest 'what changes a page by a form changes nothing by a link' => sub {
    start_again();
    my $form   = open_page( $mine, $FRONT );
    my %fields = ( $form->{fields}->%*, source => front('by a link'), make_own => 1 );
    delete $fields{csrf_token};    # each session has its own, which the client adds
    my $state  = sub { return [ rows(), is_own() ] };
    my $before = $state->();
    for my $verb (qw( get_ok head_ok )) {
        $mine->reset_session;
        authenticate_as( $mine, ( grep { $_->[0] eq 'tenant admin' } $audiences->audiences )[0][1] );
        $mine->$verb( Mojo::URL->new('/page-editor')->query(%fields) => {%HOST} )->status_is( 200, "$verb: in a session without a run" );
        $mine->$verb( Mojo::URL->new( $form->{action} )->query(%fields) => {%HOST} )->status_is( 200, 'and at the address of one' );
        settle_all();
        is_deeply $state->(), $before, "$verb: nothing has changed";
    }
    send_form( $mine, { action => $form->{action}, fields => \%fields } );
    is_deeply [ sources(), is_own() ], [ [ front('by a link') ], 1 ], 'which the same fields do by the form';
};

subtest 'a save cannot be sent where its answer is lost' => sub {
    start_again();
    my $form   = open_page( $mine, $FRONT );
    my %fields = ( $form->{fields}->%*, source => front('astray'), make_own => 1 );
    delete $fields{csrf_token};
    my $visit  = $mine->get_ok( '/location-management' => {%HOST} )->status_is(200)->tx->res->dom->at('form[action*="/location-management/"]')->{action};
    my $count  = sub { return $in{clayhouse}->query(q{SELECT count(*) FROM workflow_runs r JOIN workflows w ON w.id = r.workflow_id WHERE w.slug = 'page-editor'})->array->[0] };
    my %way    = (
        'the method of a link'       => '/page-editor?_method=GET',
        'the same, at a run'         => "$form->{action}?_method=GET",
        'a call from another run'    => $visit =~ s{[^/]+\z}{callcc/page-editor}r,
    );
    for my $what ( sort keys %way ) {
        $mine->reset_session if $what eq 'the method of a link';
        authenticate_as( $mine, ( grep { $_->[0] eq 'tenant admin' } $audiences->audiences )[0][1] );
        $mine->get_ok( '/' => {%HOST} );
        my $had = $count->();
        $mine->post_ok( $way{$what} => {%HOST} => form => {%fields} );
        like $mine->tx->res->code, qr/\A(?:200|302)\z/, "$what: it is answered";
        is $count->(), $had + ( $what eq 'the same, at a run' ? 0 : 1 ), "$what: with a run of its own, or not";
        settle_all();
        is_deeply [ sources(), is_own() ], [ [], 0 ], "$what: nothing is saved";
        unlike $mine->tx->res->text, qr/Everyone sees this now/, "$what: and nobody is told so";
        nothing_kept_ok($what);
    }
};

done_testing;

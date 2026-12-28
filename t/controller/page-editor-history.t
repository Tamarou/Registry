#!/usr/bin/env perl
# ABOUTME: The way back in the page editor: the history of a page, putting an earlier version back, the original page, and the original pages of the whole site.
# ABOUTME: Each answer says what visitors see then, and nothing goes back by a link, unasked, or without saying so when it did not.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::Promise;
use Mojo::URL;
use Mojo::Util qw(url_escape);
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw( authenticate_as import_all_workflows );
use Test::Registry::Mojo;
use Test::Registry::ReadingChild qw(reading_child);
use Test::Registry::SoloVersion qw(accept_solo);
use Registry::DAO::Location;
use Registry::DAO::Tenant;
use Registry::DAO::ThemePage;
use Registry::DAO::ThemeSettings;
use Registry::DAO::User;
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

# In every text that is stored here. No token holds it, because tokens are hexadecimal.
my $MARK = 'xyzzy';
my $LIST = "``` program-list\n```\n";
my sub front   ($words) { return "# $MARK $words\n\n$LIST" }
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
my ($me)    = map { $_->[1] } grep { $_->[0] eq 'tenant admin' } $audiences->audiences;
my $mine    = $audiences->client('tenant admin');
my $visitor = $audiences->client('visitor, tenant');
my %HOST    = ( Host => $audiences->tenant_host );

# All that the applications log.
my @logged;
for my $app ( map { $_->app } $mine, $visitor ) {
    $app->log->level('trace')->unsubscribe('message');
    $app->log->on( message => sub ( $, $level, @lines ) { push @logged, "[$level] @lines" } );
}

my sub rows ( $slug = 'clayhouse' ) { return $in{$slug}->query('SELECT id, page, source, saved_by FROM theme_pages ORDER BY saved_at, id')->hashes->to_array }
my sub sources ( $slug = 'clayhouse' ) { return [ map { $_->{source} } rows($slug)->@* ] }
my sub settings ( $slug = 'clayhouse' ) { return $in{$slug}->query('SELECT version, is_own::int FROM theme_settings')->hash }
my sub stored () { return { map { $_ => [ rows($_), settings($_) ] } keys %in } }
my sub set_own ( $is_own, $slug = 'clayhouse' ) { Registry::DAO::ThemeSettings->save( $in{$slug}, { version => 1, is_own => $is_own } ); return }
my sub start_over ( $is_own = 1 ) {
    $_->query('DELETE FROM theme_pages') for values %in;
    set_own($is_own);
    @logged = ();
    return;
}

# A revision, put in without a check, and its id.
my sub plant ( $source, %but ) {
    my $slug = delete $but{slug} // 'clayhouse';
    return $in{$slug}->insert( 'theme_pages', { page => $FRONT, source => $source, base_version => 1, saved_by => $me->id, %but }, { returning => 'id' } )->hash->{id};
}

my sub words_of ($node) { return $node ? $node->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr : '' }
my sub dom ()           { return $mine->tx->res->dom }
my sub said ( $role = 'alert' ) { return words_of( dom()->at("[data-page-editor] [role=$role][tabindex='-1'][autofocus]") ) }
my sub screen ()        { return dom()->at('[data-page-editor]')->{'data-page-editor'} }
my sub entries ()       { return dom()->find('[data-revision]')->to_array }

my sub history ( $page = $FRONT, %more ) {
    $mine->get_ok( Mojo::URL->new('/page-editor')->query( page => $page, view => 'history', %more ) => {%HOST} );
    return $mine->tx->res->code;
}
my sub list () { $mine->get_ok( '/page-editor' => {%HOST} )->status_is(200); return }

# The form whose button asks for $do, as a browser would send it, { action, fields }, or undef. One of several is for $revision.
my sub form_for ( $do, $revision = undef ) {
    my $form = dom()->find('[data-page-editor] form')->first( sub {
        my $button = $_->at('button[name=do]') // return 0;
        my $id     = $_->at('[name=revision]');
        return $button->{value} eq $do && ( !defined $revision || $id && $id->{value} eq $revision );
    } ) // return undef;
    return {
        action => $form->{action},
        button => words_of( $form->at('button[name=do]') ),
        words  => words_of($form),
        fields => { do => $do, map { $_->{name} => $_->{value} } $form->find('input[type=hidden], input[type=checkbox][checked]')->each },
    };
}
my sub send_form ( $form, %but ) {
    my %fields = ( $form->{fields}->%*, %but );
    delete @fields{ grep { !defined $fields{$_} } keys %fields };
    $mine->post_ok( $form->{action} => {%HOST} => form => \%fields )->status_is(200);
    return;
}

my sub visit ( $host = $audiences->tenant_host ) { return words_of( $visitor->get_ok( '/' => { Host => $host } )->status_is(200)->tx->res->dom->at('main') ) }

# A promise that nobody waits for has settled once a later reading of the same tenant has.
my sub settle_all () {
    Registry::PageReader->read_p( [ { version => 1, name => $FRONT, source => $LIST } ], { tenant => 'clayhouse' } )->wait;
    return;
}
my sub nobody_is_told_ok ($what) { return unlike words_of( dom()->at('[data-page-editor]') ), qr/Everyone sees this now/, "$what: nobody is said to see it" }

subtest 'the versions are listed newest first' => sub {
    start_over();
    is history(), 200, 'a page without a version has a history';
    is_deeply entries(), [], 'with nothing in it';
    like words_of( dom()->at('[data-page-editor]') ), qr/You have not changed this page yet\./, 'which is said';
    ok !form_for('start-again'), 'and nothing to go back from';

    my @ids = ( plant( front('one') ), plant( front('two'), saved_by => $second->id ), plant( front('three') ) );
    plant( details('elsewhere'), page => $DETAILS );
    list();
    my $link = dom()->find(qq{[data-page="$FRONT"] a})->first( sub { $_->text eq 'History' } );
    is $link->{href}, '/page-editor?page=tenant-storefront%2Fprogram-listing&view=history', 'the list of pages leads there';
    $mine->get_ok( $link->{href} => {%HOST} )->status_is(200);
    is words_of( dom()->at('h1') ), 'History of "Front page: programs"', 'the page by its name';
    is_deeply [ map { $_->{'data-revision'} } entries()->@* ], [ reverse @ids ], 'newest first, and none of another page';
    my @said = map { words_of($_) } entries()->@*;
    like $said[0], qr/\AVersion 3 Saved by Tenant Admin on \w+ \d\d, \d{4} at [\d:]+ [AP]M UTC\. Visitors see this version now\. Look at it\z/, 'its number, who and when, and that people see it';
    like $said[1], qr/\AVersion 2 Saved by Second <Admin> on [^.]+ UTC\. Look at it Put this one back\z/, 'another person';
    like words_of( dom()->at('[data-page-editor]') ), qr/Everyone sees an earlier version as soon as you put it back\./, 'it is said that putting back is public';
    unlike "@said[1, 2]", qr/Visitors/, 'the others are not seen';
    ok !form_for( 'put-back', $ids[2] ), 'the newest cannot be put back';
    is form_for( 'put-back', $_ )->{button}, 'Put this one back', 'and an earlier one can' for @ids[ 0, 1 ];
    unlike $mine->tx->res->text, qr/$MARK/, 'no text is in the list';

    # What people see is said of a version that has a problem too, and while the original pages are shown.
    my $broken = plant("# $MARK\n\n{{no.such}}\n\n$LIST");
    history();
    like words_of( entries()->[0] ), qr/Has a problem\. Visitors see the original page\./, 'a newest version with a mistake is not called seen';
    $in{clayhouse}->delete( 'theme_pages', { id => $broken } );
    set_own(0);
    history();
    unlike words_of( entries()->[0] ), qr/Visitors/, 'nor one that is not shown';
    like words_of( dom()->at('[data-page-editor] .panel-muted') ), qr/\AVisitors see the original page now\./, 'which is said above';
    set_own(1);

    plant( front('gone'), saved_by => '11111111-2222-4333-8444-555555555555' );
    history();
    like words_of( entries()->[0] ), qr/Saved by someone who has left/, 'a person who is not there';

    start_over();
    @ids = map { plant( front($_) ) } 1 .. 50;
    history();
    is scalar entries()->@*, 50, 'fifty are listed';
    my sub numbers () { return [ map { words_of($_) =~ /\AVersion (\d+) / } entries()->@* ] }
    is_deeply numbers(), [ reverse 1 .. 50 ], 'the oldest is version 1';
    unlike words_of( dom()->at('[data-page-editor]') ), qr/newest 50/, 'and nothing more is said';
    push @ids, plant( front(51) );
    history();
    is_deeply [ map { $_->{'data-revision'} } entries()->@* ], [ reverse @ids[ 1 .. 50 ] ], 'of 51 the newest fifty are';
    like words_of( dom()->at('[data-page-editor]') ), qr/Only the newest 50 versions are listed\./, 'with a sentence';

    is_deeply numbers(), [ reverse 2 .. 51 ], 'and have the numbers that they had';
    for ( [ 0, 1 ], [ 30, 31 ], [ 50, 51 ] ) {
        history( $FRONT, revision => $ids[ $_->[0] ] );
        is words_of( dom()->at('[data-page-editor] h2') ), "Version $_->[1]", 'as on the page of a version, also of one that is not listed';
    }
    $in{clayhouse}->query('UPDATE theme_pages SET saved_at = now()');
    history();
    my %listed;
    @listed{ map { $_->{'data-revision'} } entries()->@* } = numbers()->@*;
    my ($one) = grep { $listed{$_} == 30 } keys %listed;
    history( $FRONT, revision => $one );
    is words_of( dom()->at('[data-page-editor] h2') ), 'Version 30', 'and when all were saved at the same moment';

    # Fifty texts are not fetched to show a line about each.
    my $saves = Registry::DAO::ThemePage->saves( $in{clayhouse}, $FRONT, 2, front(50) );
    is_deeply [ map { $_->{id} } @$saves ], [ ( sort { $b cmp $a } @ids )[ 0, 1 ] ], 'the database gives as many as are asked for';
    is_deeply [ sort keys $saves->[0]->%* ], [qw( id is_original number same_as saved_at saved_by )], 'and none of the texts';

    # The version that has the original text, wherever it stands.
    start_over();
    @ids = map { plant($_) } front('one'), $SHIPPED{$FRONT}, front('two'), $SHIPPED{$FRONT};
    history();
    is_deeply [ map { words_of($_) =~ /This is the original page\./ ? 1 : 0 } entries()->@* ], [ 1, 0, 1, 0 ], 'the original page is marked';
    like words_of( entries()->[0] ), qr/Visitors see this version now\./, 'and still said to be seen';
    unlike words_of($_), qr/The same text as/, 'which says enough' for entries()->@*;
    for ( [ $ids[1], 1 ], [ $ids[2], 0 ] ) {
        history( $FRONT, revision => $_->[0] );
        is words_of( dom()->at('[data-page-editor]') ) =~ /This is the original page\./ ? 1 : 0, $_->[1], 'also where a version is looked at';
    }

    for my $unknown ( [ 'no/such', view => 'history' ], [ $FRONT, view => 'no-such-view' ], [ $FRONT, view => [ 'history', 'history' ] ] ) {
        my ( $page, %query ) = @$unknown;
        is history( $page, %query ), 404, 'nothing else is found';
    }
};

subtest 'an earlier version is shown as text' => sub {
    start_over();
    my $hostile = join "\n", '', '', "# $MARK & \"quotes\"", '</pre></bdi><script>alert(1)</script><img src=x onerror=alert(1)>', 'RAN<%= 7 * 191 %>', q{%= 'RAN' . 7 * 191}, '% die "x";',
        '{{tenant.name}}', '&lt;i&gt; &amp;amp;', '  trailing  ', '', $LIST;
    my $id = plant($hostile);
    plant( front('now') );
    is history( $FRONT, revision => $id ), 200, 'it is shown';
    is dom()->at('pre[data-version-source]')->text =~ s/\A\n//r, $hostile, 'to the letter';
    unlike $mine->tx->res->text, qr/RAN1337/, 'no Perl ran';
    is dom()->find('[data-page-editor] :is(script, img)')->size, 0, 'and no mark is HTML';
    like words_of( dom()->at('[data-page-editor]') ), qr/Saved by Tenant Admin on \w+ \d\d, \d{4}/, 'with who and when';
    is form_for( 'put-back', $id )->{button}, 'Put this one back', 'it can be put back from there';

    history( $FRONT, revision => rows()->[1]{id} );
    ok !form_for('put-back'), 'but not the newest';
    like words_of( dom()->at('[data-page-editor]') ), qr/Visitors see this version now\./, 'which is seen';
};

subtest 'an earlier version is put back' => sub {
    start_over();
    my $old = plant( front('Spring'), saved_by => $second->id );
    plant( front('Summer') );
    like visit(), qr/$MARK Summer/, 'a visitor sees the newest';
    history();
    send_form( form_for( 'put-back', $old ) );
    is screen(), 'history', 'the answer is the history';
    is said('status'), 'Version 1 is put back as version 3. Everyone sees this now. See the page', 'it says so';
    is dom()->at('[data-page-editor] [role=status] a')->{href}, '/', 'with a link';
    is_deeply sources(), [ map { front($_) } qw( Spring Summer Spring ) ], 'a new revision has the old text, and nothing is gone';
    is rows()->[2]{saved_by}, $me->id, 'by the one who pressed';
    is scalar entries()->@*, 3, 'the history has one more';
    is entries()->[0]{'data-revision'}, rows()->[2]{id}, 'which is the newest';
    is_deeply [ map { words_of($_) =~ /The same text as version (\d+)\./ ? $1 : 0 } entries()->@* ], [ 1, 0, 0 ], '... and says which one it repeats';
    like visit(), qr/$MARK Spring/, 'a visitor sees it';
    is scalar rows('kilnyard')->@*, 0, 'and the other tenant has none';

    # From the page of the version, and one with the text that is there already.
    my $middle = rows()->[1]{id};
    history( $FRONT, revision => $middle );
    my $form = form_for('put-back');
    for ( 1 .. 2 ) {
        send_form($form);
        like said('status'), qr/\AVersion \d+ is put back as version \d+\. Everyone sees this now\./, 'the same form, sent twice, says the same';
        is scalar rows()->@*, 4, 'and stores one row';
    }
    history();
    send_form( form_for( 'put-back', $middle ) );
    is said('status'), 'Nothing was changed: version 4, the newest, has the same text. See the page', 'the text that is there already is told as that';
    is scalar rows()->@*, 4, 'and stored once';

    # Nobody can open the page.
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    my $first = plant( details('first'), page => $DETAILS );
    plant( details('second'), page => $DETAILS );
    history($DETAILS);
    send_form( form_for( 'put-back', $first ) );
    is said('status'), 'Version 1 is put back as version 3. Nobody can open this page now, because your plan does not include it. Your text is kept.', 'a page that is switched off is not said to be seen';
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});

    # Somebody goes back to the original pages while it is read.
    start_over();
    $old = plant( front('Spring') );
    plant( front('Summer') );
    history();
    reading_child()->then( sub ($) { set_own(0) } );
    send_form( form_for( 'put-back', $old ) );
    like said('status'), qr/\AVersion 1 is put back as version 3, but visitors see the original page: somebody went back to the original pages meanwhile\./, 'which is said';
    nobody_is_told_ok('the original pages');
    is settings()->{is_own}, 0, 'and what they decided stays';
};

subtest 'the page is started again' => sub {
    start_over(0);
    my $before = visit();
    $mine->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT ) => {%HOST} );
    send_form( form_for('save'), source => front('first'), make_own => 1 );
    history();
    is scalar entries()->@*, 1, 'after the first save there is one version';
    ok !form_for('put-back'), 'and nothing to put back';
    my $form = form_for('start-again');
    is $form->{button}, 'Go back to the original page', 'but there is a way back';
    for ( 1 .. 2 ) {
        send_form($form);
        is screen(), 'history', 'the answer is the history';
        is_deeply sources(), [ front('first'), $SHIPPED{$FRONT} ], 'the original text is a new revision, once';
        ok !form_for('start-again'), 'and it is not offered again';
        is said('status'), $_ == 1 ? 'The original page is back. Everyone sees this now. See the page' : 'Visitors already see the original page. See the page', 'it says what was done';
    }
    is visit(), $before, 'a visitor sees the original';
    is scalar entries()->@*, 2, 'the history stays';
    list();
    like words_of( dom()->at(qq{[data-page="$FRONT"]}) ), qr/Back to the original page\. Your versions are in the history/, 'the list says so, and where the versions are';

    # While the original pages are shown.
    start_over();
    plant( front('kept') );
    history();
    $form = form_for('start-again');
    ok $form, 'it is offered while the own pages are shown';
    set_own(0);
    history();
    ok !form_for('start-again'), 'and not while they are not';
    my $stored = stored();
    send_form($form);
    is said('status'), 'Visitors already see the original page. See the page', 'an older tab is told so';
    is_deeply stored(), $stored, 'and stores nothing';
    my $way = q{[data-page-editor] .panel-muted a[href="/page-editor"]};
    history();
    ok dom()->at($way), 'a text of their own can be shown again in the list, which is said';
    plant( $SHIPPED{$FRONT} );
    history();
    ok !dom()->at($way), 'but not when the newest is the original, for the list has nothing to show again';
};

subtest 'the shipped pages are used again and our own return' => sub {
    start_over();
    set_own( 1, 'kilnyard' );
    plant( front('theirs'), slug => 'kilnyard' );
    my $original = do { set_own(0); my $seen = visit(); set_own(1); $seen };
    plant( front('ours') );
    plant( details('ours'), page => $DETAILS );
    list();
    my $shipped = form_for('use-shipped');
    is $shipped->{button}, 'Show the original pages instead of mine', 'the button';
    like $shipped->{words}, qr/\AIf you press this, everyone sees the original pages at once\. Yours are kept, and one button brings them back\./, 'and what it does';
    ok !form_for('use-own'), 'without its opposite';

    # Somebody saves meanwhile, which does not matter.
    plant( front('newer'), saved_by => $second->id );
    my $rows = stored()->{clayhouse}[0];
    my $others = stored()->{kilnyard};
    my @answer;
    for ( 1 .. 2 ) {
        send_form($shipped);
        is screen(), 'list', 'the answer is the list';
        is said('status'), 'Everyone sees the original pages now. Yours are kept.', 'it says who sees what';
        is_deeply stored()->{clayhouse}, [ $rows, { version => 1, is_own => 0 } ], 'one setting has changed, and not the version';
        push @answer, words_of( dom()->at('main') );
    }
    is $answer[1], $answer[0], 'and both answers are the same';
    is visit(), $original, 'visitors see the original at once';
    ok !form_for('use-shipped'), 'the button is gone';

    my $own = form_for('use-own');
    is $own->{button}, 'Show my pages again', 'and its opposite there';
    like $own->{words}, qr/\AIf you press this, everyone sees your versions of: Front page: programs, Adding or changing a location\. Show/, 'with the pages that come back';
    plant( front('newest'), saved_by => $second->id );
    $rows   = stored()->{clayhouse}[0];
    @answer = ();
    for ( 1 .. 2 ) {
        send_form($own);
        is said('status'), 'Everyone sees your versions of: Front page: programs, Adding or changing a location.', 'it says who sees what';
        is_deeply stored()->{clayhouse}, [ $rows, { version => 1, is_own => 1 } ], 'one setting has changed';
        push @answer, words_of( dom()->at('main') );
    }
    is $answer[1], $answer[0], 'and both answers are the same';
    like visit(), qr/$MARK newest/, 'visitors see the own page at once';
    is_deeply stored()->{kilnyard}, $others, 'the other tenant is as it was';
    like visit('kilnyard.localhost'), qr/$MARK theirs/, 'and shows its own';
    for ( [ 'use-shipped' => $shipped ], [ 'use-own' => $own ] ) {
        is_deeply [ sort keys $_->[1]{fields}->%* ], [qw( csrf_token do )], "$_->[0]: the form holds no page and nothing that was opened";
    }

    # Nothing would come back.
    start_over(0);
    plant( $SHIPPED{$FRONT} );
    list();
    ok !form_for('use-own') && !form_for('use-shipped'), 'without a changed page there is nothing to show again';
    like words_of( dom()->at('[data-page-editor]') ), qr/You have no page of your own to show\. Your earlier versions are in the history of each page\./, 'which is said, and where the work is';
    my $stored = stored();
    send_form($own);
    is said('status'), 'You have no pages of your own to show: everyone sees the original pages.', 'an older tab is told so';
    is_deeply stored(), $stored, 'and changes nothing';

    # One page's newest version is the original.
    start_over(0);
    list();
    unlike words_of( dom()->at('[data-page-editor]') ), qr/earlier versions/, 'nothing is said while no page was ever changed';
    plant( front('ours') );
    plant( $SHIPPED{$FRONT} );
    plant( details('ours'), page => $DETAILS );
    list();
    like form_for('use-own')->{words}, qr/\AIf you press this, staff and admins see your versions of: Adding or changing a location\. Show/, 'only the other is promised';
    send_form( form_for('use-own') );
    is said('status'), 'Staff and admins see your versions of: Adding or changing a location. The newest version of "Front page: programs" is the original page.', 'and the answer names both';
    start_over();
    plant( front('ours') );
    plant( $SHIPPED{$FRONT} );
    list();
    like form_for('use-shipped')->{words}, qr/\AIf you press this, everyone still sees the original pages\. Your earlier versions stay in the history of each page\. Show/, 'what the button does when nothing of theirs is shown';
    send_form( form_for('use-shipped') );
    like words_of( dom()->at('[data-page-editor]') ), qr/You have no page of your own to show\. Your earlier versions are in the history of each page\./, 'and where the work is after it';

    # Nothing was ever saved, so no version is promised.
    start_over();
    list();
    like form_for('use-shipped')->{words}, qr/\AIf you press this, everyone still sees the original pages\. Show/, 'without a version none is spoken of';
    send_form( form_for('use-shipped') );
    is said('status'), 'Everyone sees the original pages now.', 'nor after it';
    is settings()->{is_own}, 0, 'and it is done';
    start_over();

    # A version of the theme that this release lacks, as after a deploy that was taken back.
    plant( front('ours') );
    $in{clayhouse}->query('UPDATE theme_settings SET version = 999');
    $stored = stored();
    for my $form ( $shipped, $own ) {
        send_form($form);
        is screen(), 'list', 'the list is the answer';
        is_deeply stored(), $stored, 'and the tenant is not moved to another version';
    }
    ok !form_for('use-own') && !form_for('use-shipped'), 'no button is there that would do nothing';
    start_over();
};

subtest 'putting back asks before pages are shown' => sub {
    start_over(0);
    my $old = plant( front('Spring') );
    plant( front('Summer') );
    plant( details('kept'), page => $DETAILS );
    my $before = visit();
    my $stored = stored();
    history();
    send_form( form_for( 'put-back', $old ) );
    is said(), 'Tick the box to use your own pages. Nothing is put back yet.', 'it asks';
    nobody_is_told_ok('the question');
    is_deeply stored(), $stored, 'and nothing has changed';
    my $form = form_for( 'put-back', $old );
    like $form->{words}, qr/Use my own pages\. Later improvements to the original pages will not change them\..* Staff and admins will also see your versions of: Adding or changing a location\./, 'the question names the other pages';
    ok !exists $form->{fields}{make_own}, 'the box is not ticked';
    for my $no ( '0', '', 'on', 'yes' ) {
        send_form( $form, make_own => $no );
        is_deeply stored(), $stored, "'$no' is no tick";
    }
    is visit(), $before, 'visitors see what they saw';

    # The newest, by a form that nobody is given: its question has a box too.
    my $newest = $in{clayhouse}->query( 'SELECT id FROM theme_pages WHERE source = ?', front('Summer') )->array->[0];
    send_form( $form, revision => $newest );
    like said(), qr/\ATick the box/, 'the newest version is asked about too';
    ok form_for( 'put-back', $newest ), 'and can be answered';

    history( $FRONT, revision => $old );
    is 'Tick the box to use your own pages. Nothing is put back yet. ' . form_for( 'put-back', $old )->{words}, $form->{words}, 'the page of the version asks the same';

    send_form( $form, make_own => 1 );
    is said('status'), 'Version 1 is put back as version 3. Everyone sees this now. See the page', 'with the tick it is put back';
    is_deeply [ sources()->@[ 0, 1, 3 ], settings()->{is_own} ], [ map( { front($_) } qw( Spring Summer Spring ) ), 1 ], 'and the own pages are shown';
    like visit(), qr/$MARK Spring/, 'as a visitor finds';
};

subtest 'somebody saved before it was put back' => sub {
    for my $do (qw( put-back start-again )) {
        start_over();
        my $old = plant( front('Spring') );
        plant( front('Summer') );
        history();
        my $form = form_for( $do, $do eq 'put-back' ? $old : () );
        my $new  = plant( front('Autumn'), saved_by => $second->id );
        my $stored = stored();
        send_form($form);
        like said(), qr/\ASecond <Admin> saved this page on \w+ \d\d, \d{4} at [\d:]+ [AP]M UTC, so nothing was put back\. That is version 3\. Look at the list again\.\z/, "$do: who and when";
        is_deeply stored(), $stored, 'nothing is stored';
        is entries()->[0]{'data-revision'}, $new, 'the list is as it is now';
        nobody_is_told_ok($do);
        for my $opened ( undef, 'no id', '11111111-2222-4333-8444-555555555555' ) {
            send_form( $form, opened => $opened );
            like said(), qr/so nothing was put back/, "a form that knows no version replaces none";
        }
        is_deeply stored(), $stored, 'nothing is stored';
        send_form( form_for( $do, $do eq 'put-back' ? $old : () ) );
        like said('status'), qr/Everyone sees this now\./, 'once the new list was seen, it is done';

        plant( front('Winter') );
        send_form($form);
        like said(), qr/\AYou saved this page on .* UTC, in another tab or before you pressed Back, so nothing was put back\. That is version 5\. Look at the list again\.\z/, 'my own save is told as mine';
    }

    # Somebody goes back to the original pages while the original text of one is read.
    start_over();
    plant( front('Spring') );
    history();
    reading_child()->then( sub ($) { set_own(0) } );
    send_form( form_for('start-again') );
    is said('status'), 'Visitors already see the original page. See the page', 'what visitors see is said';

    # Between the question and the tick.
    start_over(0);
    my $old = plant( front('Spring') );
    plant( front('Summer') );
    history();
    send_form( form_for( 'put-back', $old ) );
    my $asked = form_for( 'put-back', $old );
    plant( front('Autumn'), saved_by => $second->id );
    send_form($asked);
    like said(), qr/\ATick the box/, 'without the tick it still asks';
    send_form( form_for( 'put-back', $old ), make_own => 1 );
    like said(), qr/\ASecond <Admin> saved this page on /, 'and has not forgotten what was seen';
    is settings()->{is_own}, 0, 'nothing is shown';
};

subtest 'putting back works after sixty saves' => sub {
    start_over();
    my @ids = map { plant( front($_) ) } 1 .. 60;
    $mine->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT ) => {%HOST} );
    send_form( form_for('save'), source => front('the 61st') );
    like said(), qr/Your pages were saved 60 times in the last hour\./, 'a new text is refused';
    history();
    send_form( form_for( 'put-back', $ids[20] ) );
    like said('status'), qr/\AVersion \d+ is put back as version \d+\. Everyone sees this now\./, 'an earlier one is put back';
    is sources()->[60], front(21), 'as it was';
    send_form( form_for('start-again') );
    like said('status'), qr/\AThe original page is back\. Everyone sees this now\./, 'and so is the original';

    plant( front($_) ) for 63 .. 120;
    history();
    my $stored = stored();
    send_form( form_for('start-again') );
    like said(), qr/\ANothing was changed\. Your pages were saved 120 times in the last hour\. Try again in \d+ minutes\.\z/, 'there is an end to that too';
    is_deeply stored(), $stored, 'and nothing is stored';
};

subtest 'a version of another page or tenant is not found' => sub {
    start_over();
    plant( front('one') );
    plant( front('two') );
    my %id = (
        'another page'   => plant( details('x'), page => $DETAILS ),
        'another tenant' => plant( front('theirs'), slug => 'kilnyard' ),
        'nothing'        => '11111111-2222-4333-8444-555555555555',
        'no id'          => q{' OR 1=1 --},
        'an empty one'   => '',
    );
    history();
    my $form   = form_for('put-back');
    my $stored = stored();
    for my $what ( sort keys %id ) {
        is history( $FRONT, revision => $id{$what} ), 404, "$what: not found";
        send_form( $form, revision => $id{$what} );
        is said(), 'That version is not in the history of this page, so nothing was changed.', "$what: to put it back changes nothing";
        is screen(), 'history', 'and the history is the answer';
    }
    is history( $FRONT, revision => [ map { $_->{id} } rows()->@[ 0, 1 ] ] ), 404, 'nor two at once';
    send_form( $form, revision => [ map { $_->{id} } rows()->@[ 0, 1 ] ] );
    like said(), qr/\AThat version is not in the history/, 'nor to be put back';
    send_form( $form, revision => undef );
    like said(), qr/\AThat version is not in the history/, 'nor none';
    for my $page ( 'no/such', '', undef, [ $FRONT, $FRONT ], 'x' x 100_000 ) {
        send_form( $form, page => $page );
        is screen(), 'list', 'a page that is not here gets the list';
        is said(), 'That page is not here now, so nothing was changed.', 'which says so';
    }
    is_deeply stored(), $stored, 'nothing is stored';
};

subtest 'no link goes back' => sub {
    my %form;
    my $set = sub ($do) {
        start_over( $do eq 'use-own' ? 0 : 1 );
        my $old = plant( front('Spring') );
        plant( front('Summer') );
        $do =~ /\Ause-/ ? list() : history();
        return form_for( $do, $do eq 'put-back' ? $old : () );
    };
    for my $do (qw( put-back start-again use-shipped use-own )) {
        my $form   = $set->($do);
        my $before = stored();
        my %fields = $form->{fields}->%*;
        delete $fields{csrf_token};    # each session has its own, which the client adds
        for my $verb (qw( get_ok head_ok )) {
            $mine->reset_session;
            authenticate_as( $mine, $me );
            $mine->$verb( Mojo::URL->new('/page-editor')->query(%fields) => {%HOST} )->status_is( 200, "$do, $verb: in a session without a run" );
            $mine->$verb( Mojo::URL->new( $form->{action} )->query(%fields) => {%HOST} )->status_is( 200, 'and at the address of one' );
            settle_all();
            is_deeply stored(), $before, "$do, $verb: nothing has changed";
        }
        send_form( { action => $form->{action}, fields => \%fields } );
        ok said('status'), 'which the same fields do by the form';
        isnt "@{[ sources()->@*, settings()->{is_own} ]}", "@{[ map( { $_->{source} } $before->{clayhouse}[0]->@* ), $before->{clayhouse}[1]{is_own} ]}", 'as the tables show';
    }
};

subtest 'somebody who is no admin any more changes nothing' => sub {
    my $role = sub ($role) { $db->query( 'UPDATE registry.tenant_users SET role = ? WHERE tenant_id = ? AND user_id = ?', $role, $tenant->id, $me->id ); return };
    for my $do (qw( put-back start-again use-shipped use-own )) {
        start_over( $do eq 'use-own' ? 0 : 1 );
        plant( front('Spring') );
        plant( front('Summer') );
        $do =~ /\Ause-/ ? list() : history();
        my $form   = form_for($do);
        my $before = stored();
        $role->('staff');
        $mine->post_ok( $form->{action} => {%HOST} => form => $form->{fields} )->status_is( 403, "$do: refused" )->element_exists( '[data-refusal]', 'as a person' );
        settle_all();
        is_deeply stored(), $before, "$do: and nothing has changed";
        $role->('admin');
        send_form($form);
        isnt settings()->{is_own} . sources()->@*, $before->{clayhouse}[1]{is_own} . $before->{clayhouse}[0]->@*, 'an admin does it with the same form';
    }
};

subtest 'an earlier version that is not right any more is not put back' => sub {
    my $hall   = Registry::DAO::Location->create( $in{clayhouse}, { name => 'Old Hall', slug => 'old-hall', time_zone => 'America/New_York' } );
    my $gone   = front('at the hall') =~ s/(program-list\n)/$1location old-hall\n/r;
    my %why    = (
        'a location that is gone' => [ $FRONT,   $gone . "\n{{no.such}}\n",    [ qr/\ALine 7, "\{\{no\.such\}\}": \S/ ] ],
        'only the location'       => [ $FRONT,   $gone,                        [ qr/\ALine 4, "location old-hall": There is no location called old-hall\./ ] ],
        'what it must have'       => [ $DETAILS, "# $MARK\n\n{{no.such}}\n",   [ qr/\ALine 1/, qr/\ALine 3, "\{\{no\.such\}\}": \S/ ] ],
    );
    $in{clayhouse}->delete( 'locations', { id => $hall->id } );
    for my $what ( sort keys %why ) {
        my ( $page, $source, $errors ) = $why{$what}->@*;
        for my $is_own ( 1, 0 ) {
            start_over($is_own);
            my $old = plant( $source, page => $page );
            plant( $page eq $FRONT ? front('fine') : details('fine'), page => $page );
            my $before = visit();
            my $stored = stored();
            history($page);
            send_form( form_for( 'put-back', $old ), $is_own ? () : ( make_own => 1 ) );
            my $name = "$what, " . ( $is_own ? 'own pages shown' : 'the box ticked' );
            like said(), qr/\ANothing was changed\. Version 1 is not put back\. Line /, "$name: it says so";
            my @said = map { words_of($_) } dom()->find('.page-errors li')->each;
            is scalar @said, scalar @$errors, "$name: every error" or diag explain \@said;
            like $said[$_], $errors->[$_], 'with its line, and how that starts' for keys @$errors;
            nobody_is_told_ok($name);
            is_deeply stored(), $stored, "$name: nothing is stored, and is_own is as it was";
            is visit(), $before, "$name: and visitors see what they saw";
        }
    }
};

subtest 'a reading that fails puts nothing back and says so' => sub {
    start_over();
    my $old = plant( front('slow') . "\n" . ( '*a ' x 20_000 ) );
    plant( front('now') );
    history();
    my $form   = form_for( 'put-back', $old );
    my $stored = stored();
    my $is_as_it_was = sub ($what) {
        is screen(), 'history', "$what: the history is the answer";
        is scalar entries()->@*, 2, 'as it was';
        nobody_is_told_ok($what);
        is_deeply stored(), $stored, "$what: nothing is stored";
    };
    reading_child()->then( sub ($pid) { kill KILL => $pid } );
    send_form($form);
    is said(), 'Something went wrong, and nothing was changed. Try again.', 'the process dies';
    $is_as_it_was->('the process dies');
    my @errors = grep {/\A\[error\]/} @logged;
    is scalar @errors, 1, 'one line in the log';
    like $errors[0], qr/The page \Q$FRONT\E did not go back: .*ended by signal 9/, 'says why';
    unlike "@logged", qr/$MARK/, 'and none holds the text';

    my $held;
    reading_child()->then( sub ($pid) { $held = $pid; kill STOP => $pid } );
    my @line = map { Registry::PageReader->read_p( [ { version => 1, name => $FRONT, source => $LIST } ], { tenant => 'clayhouse' } ) } 1 .. 4;
    send_form($form);
    like said(), qr/\ANothing was changed\. Version 1 is not put back\. We are busy just now\./, 'a full line';
    $is_as_it_was->('a full line');
    kill CONT => $held;
    Mojo::Promise->all(@line)->wait;
};

subtest 'a request that is cut does nothing, as it says' => sub {
    my $part = 'part-of-a-form';
    my $huge = 'x' x ( 17 * 1024 * 1024 );

    # The fields that do something first, whole, and then more than the server takes.
    my $send = sub ( $type, $form ) {
        my %fields = map { $_ => $form->{fields}{$_} // '' } keys $form->{fields}->%*;
        my $body   = $type eq 'multipart'
            ? join '', map {"--$part\r\nContent-Disposition: form-data; name=\"$_\"\r\n\r\n$fields{$_}\r\n"} sort keys %fields
            : join '', map { "$_=" . url_escape( $fields{$_} ) . '&' } sort keys %fields;
        $body .= $type eq 'multipart' ? "--$part\r\nContent-Disposition: form-data; name=\"more\"\r\n\r\n$huge\r\n--$part--\r\n" : "more=$huge";
        my $ua = $mine->ua;
        my %headers = ( %HOST, 'Content-Type' => $type eq 'multipart' ? "multipart/form-data; boundary=$part" : 'application/x-www-form-urlencoded' );
        $mine->tx( $ua->start( $ua->build_tx( POST => $form->{action} => \%headers => $body ) ) );
        return;
    };
    for my $do (qw( save put-back start-again use-shipped use-own )) {
        for my $type (qw( urlencoded multipart )) {
            start_over( $do eq 'use-own' ? 0 : 1 );
            my $old = plant( front('Spring') );
            plant( front('Summer') );
            $do eq 'save' ? $mine->get_ok( Mojo::URL->new('/page-editor')->query( page => $FRONT ) => {%HOST} ) : $do =~ /\Ause-/ ? list() : history();
            my $form = form_for( $do, $do eq 'put-back' ? $old : () );
            $form->{fields}{source} = front('Autumn') if $do eq 'save';
            my $stored = stored();
            $send->( $type, $form );
            is $mine->tx->res->code, 200, "$do, $type: it is answered";
            is said(), 'What you sent is too long to show here, and nothing is saved. Press Back to have your text whole, and make it shorter.', 'and refused';
            settle_all();
            is_deeply stored(), $stored, 'which is true';
            is said('status'), '', 'and nothing else is said';
            send_form($form);
            isnt "@{[ sources()->@*, settings()->{is_own} ]}", "@{[ map( { $_->{source} } $stored->{clayhouse}[0]->@* ), $stored->{clayhouse}[1]{is_own} ]}", 'the same fields alone do it';
        }
    }
};

subtest 'nobody is said to see a page that is switched off' => sub {
    my $off  = 'Nobody can open this page now, because your plan does not include it.';
    my $kept = 'Your text is kept.';
    my $said_ok = sub ($what) {
        my $words = words_of( dom()->at('[data-page-editor]') );
        like $words, qr/\Q$off\E/, "$what: it is said that nobody can open it";
        unlike $words, qr/(?:Visitors|Everyone) (?:already |also )?sees? /, "$what: and nobody is said to see anything" or diag $words;
        unlike $words, qr/visitors see/, "$what: anywhere";
        is scalar( () = $words =~ /\Q$kept\E/g ), 1, "$what: their text is said to be kept, once" if screen() eq 'history';
    };
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    my $edit = sub () { $mine->get_ok( Mojo::URL->new('/page-editor')->query( page => $DETAILS ) => {%HOST} )->status_is(200) };
    for my $is_own ( 1, 0 ) {
        my $how = $is_own ? 'own pages shown' : 'original pages shown';
        start_over($is_own);
        my $old = plant( details('Spring'), page => $DETAILS );
        my $new = plant( details('Summer'), page => $DETAILS );
        history($DETAILS);
        $said_ok->("$how, the history");
        my $back  = form_for( 'put-back', $old );
        my $start = form_for('start-again');
        for my $id ( $old, $new ) {
            history( $DETAILS, revision => $id );
            $said_ok->( "$how, " . ( $id eq $new ? 'the newest version' : 'an earlier version' ) );
        }
        send_form($back);
        $said_ok->("$how, putting back without a tick");
        send_form( $back, make_own => 1 );
        like said('status'), qr/\AVersion \d+ is put back as version \d+\. \Q$off $kept\E\z/, "$how: put back";
        $said_ok->("$how, putting back");
        history($DETAILS);
        $start //= form_for('start-again');
        send_form( form_for('start-again') );
        like said('status'), qr/\AThe original page is back\. \Q$off $kept\E\z/, "$how: started again";
        $said_ok->("$how, starting again");
        send_form($start);
        like said('status'), qr/\AThis page has its original text already\. \Q$off $kept\E\z/, "$how: twice";
        $said_ok->("$how, starting again twice");
        history($DETAILS);
        send_form( form_for( 'put-back', $old ) );
        history($DETAILS);
        send_form( form_for( 'put-back', rows()->[2]{id} ) );
        like said('status'), qr/\ANothing was changed/, "$how: the same text";
        $said_ok->("$how, the same text");

        # The edit screen.
        set_own($is_own);
        $edit->();
        $said_ok->("$how, the edit screen");
        send_form( form_for('save'), source => details("new $is_own"), $is_own ? () : ( make_own => 1 ) );
        $said_ok->("$how, a save");

        # The list says it of this page alone.
        set_own($is_own);
        list();
        my $entry = words_of( dom()->at(qq{[data-page="$DETAILS"]}) );
        like $entry, qr/\Q$off\E/, "$how: the list says so";
        unlike $entry, qr/[Vv]isitors/, 'and not that visitors see it';
        unlike words_of( dom()->at(qq{[data-page="$FRONT"]}) ), qr/your plan/, 'of this page alone';
    }

    # Somebody goes back to the original pages while it is read.
    for my $do (qw( put-back save )) {
        start_over();
        my $old = plant( details('Spring'), page => $DETAILS );
        plant( details('Summer'), page => $DETAILS );
        $do eq 'save' ? $edit->() : history($DETAILS);
        my $form = form_for( $do, $do eq 'save' ? () : $old );
        reading_child()->then( sub ($) { set_own(0) } );
        send_form( $form, $do eq 'save' ? ( source => details('Autumn') ) : () );
        like said('status'), qr/somebody went back to the original pages meanwhile/, "$do: that is said";
        $said_ok->("$do, and the original pages came back");
    }

    # A page with a problem.
    for my $is_own ( 1, 0 ) {
        start_over($is_own);
        plant( "# $MARK\n", page => $DETAILS );
        history($DETAILS);
        $said_ok->('a version with a problem');
        $edit->();
        $said_ok->('which is opened');
        list();
        unlike words_of( dom()->at(qq{[data-page="$DETAILS"]}) ), qr/[Vv]isitors|Nobody can register/, 'and is listed';
    }
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});
};

subtest 'only what visitors will get is promised' => sub {
    my $broken = "# $MARK\n\n{{no.such}}\n\n$LIST";
    my $press  = sub () { list(); my $form = form_for('use-own'); send_form($form); return $form->{words} };

    start_over(0);
    plant($broken);
    plant( details('fine'), page => $DETAILS );
    my $words = $press->();
    like $words, qr/\AIf you press this, staff and admins see your versions of: Adding or changing a location\. Your version of "Front page: programs" has a problem, so visitors will see the original\./, 'the question names what they will get, and what not';
    is said('status'), 'Staff and admins see your versions of: Adding or changing a location. Your version of "Front page: programs" has a problem, so visitors see the original.', 'and so does the answer';
    unlike visit(), qr/$MARK/, 'which a visitor finds';

    # The question of the edit screen and of the history has the same words.
    set_own(0);
    my $asked = qr/ Your version of "Front page: programs" has a problem, so visitors will see the original\.\z/;
    my $older = plant( details('older'), page => $DETAILS, saved_at => '2020-01-01' );
    for my $view ( {}, { view => 'history', revision => $older } ) {
        $mine->get_ok( Mojo::URL->new('/page-editor')->query( page => $DETAILS, %$view ) => {%HOST} )->status_is(200);
        my $question = words_of( dom()->at('label[for=make_own] + p') );
        like $question, $asked, 'the question of the edit screen and of the history says it too';
        unlike $question, qr/see your versions of/, 'and promises nothing';
    }

    start_over(0);
    plant($broken);
    unlike $press->(), qr/see your versions of|everyone/i, 'with that one alone, nothing is promised';
    is said('status'), 'Your own pages are in use now. Your version of "Front page: programs" has a problem, so visitors see the original.', 'nor said';

    # One that is shown without a part, and one that nobody can open.
    start_over(0);
    plant( "# $MARK\n\n$LIST\n``` program-list\nlocation gone-hall\n```\n" );
    plant( details('off'), page => $DETAILS );
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = now() WHERE slug = 'location-management'});
    $words = $press->();
    like $words, qr/\AIf you press this, everyone sees your versions of: Front page: programs\. Show my pages again\z/, 'one without a part is seen, and one that is switched off is not promised';
    is said('status'), 'Everyone sees your versions of: Front page: programs.', 'as the answer says';
    $in{clayhouse}->query(q{UPDATE workflows SET disabled_at = NULL WHERE slug = 'location-management'});
    start_over();
};

done_testing;

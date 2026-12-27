#!/usr/bin/env perl
# ABOUTME: What an admin types in the page editor comes back as text wherever it is shown: no mark of it is HTML, no Perl of it runs.
# ABOUTME: And no field of the form says what the step answers, or what is rendered and how.
BEGIN { @ENV{qw( EMAIL_SENDER_TRANSPORT REGISTRY_RATE_LIMIT_DISABLED )} = ( 'Test', 1 ) }

use 5.42.0;
use utf8;
use warnings;
use lib qw(lib t/lib);

use Mojo::URL;
use Mojolicious::Routes::Route;
use Test::More;
use Test::Registry::Audiences;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);
use Test::Registry::PageEditor qw(give_page_editor);
use Registry::DAO::Location;
use Registry::DAO::ThemeSettings;

my $test_db = Test::Registry::DB->new;
my $dao     = $test_db->db;
my $db      = $dao->db;
$ENV{DB_URL} = $test_db->uri;
import_all_workflows($dao);

my $FRONT     = 'tenant-storefront/program-listing';
my $LIST      = "``` program-list\n```\n";
my $audiences = Test::Registry::Audiences->new( db => $db, slug => 'clayhouse' );
give_page_editor( $dao, $audiences->tenant );
my $in   = $dao->connect_schema('clayhouse')->db;
my %HOST = ( Host => $audiences->tenant_host );
my $t    = $audiences->client('tenant admin');
my ( $me, $someone ) = map { my $who = $_; map { $_->[1]->id } grep { $_->[0] eq $who } $audiences->audiences } 'tenant admin', 'tenant staff';

# What must stay as it is typed. Perl that ran would leave RAN1337, which no token holds, because tokens are hexadecimal.
my @HOSTILE = (
    '</textarea><script>alert(1)</script>',
    '</pre></bdi><img src=x onerror=alert(1)>',
    'RAN<%= 7 * 191 %>',
    '% die "xyzzy";',
    q{%= 'RAN' . 7 * 191},
    '{{tenant.name}}',
    '"><b onclick="alert(1)" autofocus>x</b>',
    "' onmouseover='alert(1)",
    '&lt;i&gt; &amp;amp; &#60;',
);
my $ALL = join "\n", @HOSTILE;

my sub start_again () { $in->query('DELETE FROM theme_pages'); Registry::DAO::ThemeSettings->save( $in, { version => 1, is_own => 1 } ); return }
my sub plant ( $source, $who = $someone ) { $in->insert( 'theme_pages', { page => $FRONT, source => $source, base_version => 1, saved_by => $who } ); return }
my sub dom () { return $t->tx->res->dom }
my sub open_it ( $page = $FRONT ) {
    $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $page ) => {%HOST} );
    my $form = dom()->at('form[data-page-form]') // return undef;
    return { action => $form->{action}, opened => $form->at('[name=opened]')->{value} };
}
my sub send_it ( $form, %fields ) {
    return $t->post_ok( $form->{action} => {%HOST} => form => { do => 'save', page => $FRONT, opened => $form->{opened}, %fields } );
}
my sub words_of ($node) { return $node ? $node->all_text =~ s/\s+/ /gr =~ s/\A | \z//gr : '' }
my sub box ()           { return dom()->at('textarea[name=source]')->text =~ s/\A\n//r }

# The page's own elements: what a text would add or change.
my sub skeleton () {
    return join "\n", sort map { my $node = $_; $node->tag . join '', map {" $_"} sort grep { !/\A(?:value|data-unsaved)\z/ } keys $node->attr->%* }
        dom()->find('[data-page-editor], [data-page-editor] *')->each;
}
my sub is_only_text ( $what, $as_it_is = undef ) {
    $t->status_is( 200, "$what: it is answered" );
    unlike $t->tx->res->text, qr/RAN1337/, "$what: no Perl ran";
    is dom()->find('[data-page-editor] script')->map( attr => 'src' )->join(' '), '/js/pages/page-editor.js', "$what: no script but the page's own";
    is dom()->find('[data-page-editor] img, [data-page-editor] b, [data-page-editor] i')->size, 0, "$what: no mark is HTML";
    is_deeply [ grep {/\Aon/i} map { keys $_->attr->%* } dom()->find('*')->each ], [], "$what: no event attribute";
    is skeleton(), $as_it_is, "$what: the page has the elements it had" if defined $as_it_is;
    return;
}

subtest 'typed text is shown as text' => sub {
    start_again();
    my $form = open_it();
    send_it( $form, source => "harmless\nharmless" );
    for my $typed ( @HOSTILE, $ALL, "$ALL\n\n$LIST" ) {
        my $what = substr $typed, 0, 30;
        send_it( $form, source => $typed );
        is_only_text("in the box, $what");
        is box(), $typed, 'to the letter';
    }

    # In the errors, and in the lines that they quote: as a value, as an option, and as the name of a record.
    for my $typed (@HOSTILE) {
        for my $source ( "{{no$typed}}\n\n$LIST", "``` program-list\nlocation $typed\n```\n", "``` program-list\n$typed\n```\n", "``` $typed\n```\n" ) {
            send_it( $form, source => $source );
            is_only_text( 'in an error, ' . $source =~ s/\n.*//sr );
            is box(), $source, 'and to the letter in the box';
        }
        next if $typed =~ /\{\{|"|\A%|'/;
        send_it( $form, source => "``` program-list\nlocation $typed\n```\n" );
        like words_of( dom()->at('.page-errors') ), qr/Line 2, "location \Q$typed\E": There is no location called `\Q$typed\E`/, 'an error of an option quotes it as text';
    }

    # In both versions of a clash, and in the box of an own page that has a problem.
    plant($ALL);
    send_it( $form, source => "$ALL\n\nxyzzy mine\n\n$LIST" );
    is_only_text('an own text with mistakes');
    start_again();
    $form = open_it();
    plant("saved\n\n$ALL");
    send_it( $form, source => "# Mine \\<b> \\{{tenant.name}} % die RAN<%= 7 * 191 %>\n\n$LIST" );
    my $mine = box();
    is_only_text('a text with a mistake, or a clash');
    is $mine, "# Mine \\<b> \\{{tenant.name}} % die RAN<%= 7 * 191 %>\n\n$LIST", 'to the letter';
    my $passes = "% die 'x';\n\n\\{\\{tenant.name}} {{tenant.name}} & \"quotes\" 7 * 191\n\n$LIST";
    send_it( $form, source => $passes );
    is_only_text('a clash');
    is box(), $passes, 'the version of the one who sent it';
    is dom()->at('pre[data-saved-source]')->text =~ s/\A\n//r, "saved\n\n$ALL", 'and the one that was saved';
    open_it();
    is_only_text('an own page with a problem');
    is box(), "saved\n\n$ALL", 'which opens to the letter';

    # In the names of the tenant's records, and of who saved.
    my $location = Registry::DAO::Location->create( $in, { name => $HOSTILE[0], slug => 'hostile', time_zone => 'America/New_York' } );
    open_it();
    is_only_text('the name of a location');
    like words_of( dom()->at('[data-records]') ), qr/Type hostile for \Q$HOSTILE[0]\E/, 'is text';

    # As the other fields of the form.
    start_again();
    $form = open_it();
    send_it( $form, source => "$LIST\0", page => "$FRONT\0", opened => "\0" );
    is_only_text('a zero byte');
    for my $typed (@HOSTILE) {
        $t->get_ok( Mojo::URL->new('/page-editor')->query( page => $typed ) => {%HOST} )->status_is(404)->content_unlike(qr/RAN1337|<b onclick|<img src=x/);
        send_it( $form, source => $LIST . $typed, page => $typed );
        is_only_text('as page');
        like words_of( dom()->at('[role=alert]') ), qr/There is no page called "\Q@{[ $typed =~ s{\s+}{ }gr ]}\E"/, 'which is shown';
        is box(), $LIST . $typed, 'with the text';
        send_it( $form, source => "$typed\n", opened => $typed );
        is_only_text('as opened');
        is dom()->at('[name=opened]')->{value}, '', 'which is not taken';
        send_it( $form, source => $LIST, do => $typed );
        $t->status_is(200)->element_exists( '[data-page-editor=list]', 'as do: the list' )->content_unlike(qr/RAN1337|<b onclick|<img src=x/);
    }
};

my @RESERVED = grep { Mojolicious::Routes::Route->new->is_reserved($_) } qw(
    action app cb controller data extends format handler inline json layout namespace path status template text variant );
is @RESERVED, 17, 'every name that Mojolicious keeps for itself' or diag "@RESERVED";
my @OURS = qw( screen template_data errors field_errors _validation_errors stay redirect next_step retry user user_id saved_by base_version
    title data_layout enable_background_effects no_container own_main _htmx_fragment is_own is_unsaved name help done failed saved newer
    run step workflow errors_json data_json workflow_progress outcome_definition_id _section _not_found resume_run_ids
    current_user tenant refused self c _S _H mojo.string mojo.content mojo.captures registry.theme registry.pages registry.brand );

subtest 'a text cannot speak for the step' => sub {
    start_again();
    my $PERL  = 'RAN<%= 7 * 191 %>';
    my $form  = open_it();
    my $wrong = "{{no.such}}\n\n$LIST";
    send_it( $form, source => $wrong );
    my ( $as_it_is, $said ) = ( skeleton(), words_of( dom()->at('[data-page-editor]') ) );
    for my $name ( @RESERVED, @OURS ) {
        for my $field ( $name, "${name}[id]", "${name}[name]", "${name}[screen][name]" ) {
            send_it( $form, source => $wrong, $field => $PERL );
            is_only_text( $field, $as_it_is );
            is words_of( dom()->at('[data-page-editor]') ), $said, "$field: and it says what it said";
        }
    }
    is $in->query('SELECT count(*) FROM theme_pages')->array->[0], 0, 'nothing was stored';

    # Who saved is who is signed in, and what is saved is one text of one page.
    send_it( $form, source => "# Fine\n\n$LIST", map { $_ => $someone } qw( user[id] user_id saved_by current_user[id] ) );
    is_deeply $in->query('SELECT saved_by, base_version FROM theme_pages')->hashes->to_array, [ { saved_by => $me, base_version => 1 } ], 'a save is of who is signed in';
    for my $field (qw( source page )) {
        $t->post_ok( $form->{action} => {%HOST} => form => { do => 'save', page => $FRONT, opened => '', source => "# Two\n\n$LIST", $field => [ 'a', 'b' ] } )
            ->status_is(200)->element_exists( '[data-page-editor=list]', "two of $field are none" );
    }
    send_it( $form, source => "# Two\n\n$LIST", opened => [ 'a', 'b' ], make_own => [ 1, 1 ] );
    like words_of( dom()->at('[role=alert]') ), qr/\AYou saved this page on /, 'and two of opened know no revision';
    is $in->query('SELECT count(*) FROM theme_pages')->array->[0], 1, 'so nothing more was stored';
};

done_testing;

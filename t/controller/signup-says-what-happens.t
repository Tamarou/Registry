# ABOUTME: Signup's last two pages say what happens next, and it does: every link opens, nobody is mailed, and the team waits to be invited.
# ABOUTME: Walks signup over HTTP with a team member, then opens each link of the last page as somebody who is not signed in.

BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use lib qw(lib t/lib);
use utf8;
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok like unlike subtest )];
defer { done_testing };

use Email::Sender::Simple;
use Mojo::URL;
use Test::Registry::DB;
use Test::Registry::Mojo;

my $t_db = Test::Registry::DB->new;
my $dao  = $t_db->db;
$ENV{DB_URL} = $t_db->uri;
$dao->import_workflows( [ map { "workflows/$_" } qw( tenant-signup.yml admin-dashboard.yml user-creation.yml program-setup.yaml location-management.yaml offer-publishing.yml ) ] );

my $t = Test::Registry::Mojo->new('Registry');
$t->app->helper( dao => sub { $dao } );

$t->post_ok('/tenant-signup')->status_is(302);
my $profile = $t->tx->res->headers->location;
$t->get_ok($profile)->status_is(200)->text_is( 'textarea[name="description"]' => '', 'nobody is described in our own words' );
$t->post_ok( $profile => form => { name => 'Promise Hall', description => 'Clubs after school', billing_email => 'owner@promise.example' } )->status_is(302);
$t->post_ok( $t->tx->res->headers->location => form => {
    admin_name => 'Ada', admin_email => 'ada@promise.example', admin_username => 'ada_promise', admin_user_type => 'admin',
    'team_members[0][name]' => 'Bea', 'team_members[0][email]' => 'bea@promise.example', 'team_members[0][user_type]' => 'staff',
} )->status_is(302);
my $review = $t->tx->res->headers->location;
$t->get_ok($profile)->text_is( 'textarea[name="description"]' => 'Clubs after school', 'what was typed comes back' );

# What neither page may say, because nothing does it.
my $UNTRUE = qr/credentials|sent automatically|receive email invitations|getting started guide|video|live support|custom reporting/i;
my sub text () { return $t->tx->res->dom->at('main')->all_text =~ s/\s+/ /gr }

subtest 'the review page says what happens next' => sub {
    $t->get_ok($review)->status_is(200);
    unlike text(), $UNTRUE, 'no promise that nothing keeps';
    like text(), qr/type ada\@promise\.example\. We email you a code\. There is no password\./, 'how to sign in';
    like text(), qr/We email nobody until you say so\./,                                       'that the team is not mailed';
};

subtest 'the last page: nobody was mailed, and every link opens' => sub {
    Email::Sender::Simple->default_transport->clear_deliveries;
    $t->post_ok( $review => form => { map { $_->{name} => $_->{value} } $t->tx->res->dom->at('#review-form')->find('input[name]')->each } )->status_is(302);
    $t->get_ok( $t->tx->res->headers->location )->status_is(200);
    unlike text(), $UNTRUE, 'no promise that nothing keeps';
    like text(), qr/We have emailed nobody yet\./, 'it says that the team was not mailed';
    is Email::Sender::Simple->default_transport->delivery_count, 0, 'and nobody was';

    my @links = $t->tx->res->dom->at('main')->find('a[href^="http"]')->map( attr => 'href' )->each;
    ok @links >= 4, 'the page has its links';
    my ($slug) = $dao->db->query(q{SELECT slug FROM registry.tenants WHERE name = 'Promise Hall'})->array->@*;
    my $visitor = Test::Registry::Mojo->new( $t->app );
    for my $link ( map { Mojo::URL->new($_) } @links ) {
        like $link->host, qr/\A\Q$slug\E\./, "$link is on the tenant's own address";
        $visitor->get_ok( $link->path->to_string || '/' => { Host => $link->host } );
        ok +( $visitor->tx->res->code // 599 ) < 400, "$link opens (" . $visitor->tx->res->code . ')';
    }
};

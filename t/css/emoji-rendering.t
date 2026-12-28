use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing ok subtest )];
defer { done_testing };

# ABOUTME: Tests that emoji font-family is specified on icon containers
# ABOUTME: Ensures emojis render correctly rather than as blank squares across platforms

use Test::Mojo;
use Registry;
use Test::Registry::DB;
use Test::Registry::Helpers qw(import_all_workflows);

my $test_db = Test::Registry::DB->new();
$ENV{DB_URL} = $test_db->uri;
import_all_workflows( $test_db->db );

my $t = Test::Mojo->new('Registry');

subtest 'the signup page shows its emoji in the container the font rule names' => sub {
    $t->get_ok('/tenant-signup')
      ->status_is(200)
      ->text_like( 'section[data-component="workflow-content"] .icon', qr/\p{Emoji_Presentation}/, 'an emoji in .icon' );
};

subtest 'workflow icon class has emoji font-family' => sub {
    $t->get_ok('/css/app.css')
      ->status_is(200)
      ->content_like(
          qr/section\[data-component="workflow-content"\] \.icon\s*\{[^}]*font-family[^}]*(?:Apple Color Emoji|Noto Color Emoji|emoji)[^}]*\}/s,
          '.icon class specifies emoji font-family'
      );
};

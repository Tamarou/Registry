# ABOUTME: Unit tests for Registry::Email::Template
# ABOUTME: Booking emails render from entitlement variables (child, session, days, amount) and never name enrollments
use 5.42.0;
use lib qw(lib t/lib);
use experimental qw(defer);
use Test::More import => [qw( done_testing is ok subtest like unlike )];
defer { done_testing };

use Registry::Email::Template;

subtest 'render method exists' => sub {
    ok(Registry::Email::Template->can('render'), 'Template module has render method');
};

subtest 'render returns html and text keys' => sub {
    my $result = Registry::Email::Template->render('enrollment_confirmation',
        name         => 'Jane Doe',
        session_name => 'Summer Camp',
        first_day    => '2026-06-01',
        location     => 'City Park',
    );
    ok($result, 'render returns a value');
    ok(ref($result) eq 'HASH', 'render returns a hashref');
    ok(exists $result->{html}, 'result has html key');
    ok(exists $result->{text}, 'result has text key');
};

subtest 'HTML output contains expected sections' => sub {
    my $result = Registry::Email::Template->render('enrollment_confirmation',
        name         => 'Jane Doe',
        session_name => 'Summer Camp',
        first_day    => '2026-06-01',
        location     => 'City Park',
    );
    my $html = $result->{html};
    like($html, qr/<html/i,     'HTML contains html tag');
    like($html, qr/Registry/,   'HTML contains Registry branding in header');
    like($html, qr/Jane Doe/,   'HTML contains recipient name');
    like($html, qr/Summer Camp/,'HTML contains event name');
    like($html, qr/<\/html>/i,  'HTML contains closing html tag');
};

subtest 'text output is plain text without HTML tags' => sub {
    my $result = Registry::Email::Template->render('enrollment_confirmation',
        name         => 'Jane Doe',
        session_name => 'Summer Camp',
        first_day    => '2026-06-01',
        location     => 'City Park',
    );
    my $text = $result->{text};
    unlike($text, qr/<html/i, 'Text does not contain html tags');
    like($text, qr/Jane Doe/,  'Text contains recipient name');
    like($text, qr/Summer Camp/, 'Text contains event name');
};

subtest 'waitlist_offer template renders' => sub {
    my $result = Registry::Email::Template->render('waitlist_offer',
        name         => 'Bob Smith',
        session_name => 'Fall Program',
        deadline     => '2026-09-01',
    );
    ok($result, 'waitlist_offer renders');
    like($result->{html}, qr/Bob Smith/, 'contains name');
    like($result->{html}, qr/Fall Program/, 'contains event name');
    like($result->{text}, qr/Bob Smith/, 'text contains name');
};

subtest 'attendance_alert template renders' => sub {
    my $result = Registry::Email::Template->render('attendance_alert',
        name       => 'Alice Teacher',
        event      => 'Monday Class',
        start_time => '9:00 AM',
        location   => 'Room 101',
    );
    ok($result, 'attendance_alert renders');
    like($result->{html}, qr/Alice Teacher/, 'contains name');
    like($result->{html}, qr/Monday Class/, 'contains event name');
};

subtest 'message_notification template renders' => sub {
    my $result = Registry::Email::Template->render('message_notification',
        name    => 'Parent User',
        subject => 'Important Update',
        body    => 'Please read this message.',
    );
    ok($result, 'message_notification renders');
    like($result->{html}, qr/Parent User/, 'contains name');
    like($result->{html}, qr/Important Update/, 'contains subject');
};

subtest 'user content is HTML-escaped' => sub {
    my $xss_payload = '<script>alert("xss")</script>';
    my $result = Registry::Email::Template->render('enrollment_confirmation',
        name         => $xss_payload,
        session_name => 'Test Event',
        first_day    => '2026-06-01',
        location     => 'Test Location',
    );
    my $html = $result->{html};
    unlike($html, qr/<script>/,         'script tag is escaped in HTML');
    like($html,   qr/&lt;script&gt;/,  'angle brackets are HTML-escaped');
};

subtest 'missing variables produce graceful fallback (no crash)' => sub {
    my $result;
    eval {
        $result = Registry::Email::Template->render('enrollment_confirmation');
    };
    ok(!$@, 'render does not crash with no variables') or diag("Error: $@");
    ok($result, 'render returns something even with no variables');
    ok(exists $result->{html}, 'result still has html key');
    ok(exists $result->{text}, 'result still has text key');
};

subtest 'missing template produces graceful fallback (no crash)' => sub {
    my $result;
    my @warnings;
    eval {
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        $result = Registry::Email::Template->render('nonexistent_template',
            name => 'Test User',
        );
    };
    ok(!$@, 'render does not crash with unknown template') or diag("Error: $@");
    ok($result, 'render returns something for unknown template');
    like("@warnings", qr/Unknown email template: 'nonexistent_template'/,
        'unknown template is warned about');
};

subtest 'HTML has inline CSS styles (no external stylesheets)' => sub {
    my $result = Registry::Email::Template->render('enrollment_confirmation',
        name         => 'Test User',
        session_name => 'Test Event',
        first_day    => '2026-06-01',
        location     => 'Test Location',
    );
    my $html = $result->{html};
    unlike($html, qr/<link[^>]*rel=["']stylesheet["']/i, 'no external stylesheet links');
    like($html, qr/style=["']/i, 'uses inline CSS styles');
};

# What every booking email is given: the child, the session, its days in the
# location's zone, the price and the two links.
my %V = (
    name => 'Pat Parent', child_name => 'Ada Kid', session_name => 'Robot Club',
    first_day => '2027-06-07', last_day => '2027-06-25', amount => '$300.00',
    pay_link => 'https://studio.example.test/session-checkout/pay-1/pay',
    run_url  => 'https://studio.example.test/session-checkout/run-1/cart',
    location => 'Main Hall', deadline => 'Friday, June 4 at 5:00 PM (America/New_York)',
);

subtest 'each template renders from the entitlement variables' => sub {
    my %expect = (
        enrollment_confirmation => [qw( child_name session_name first_day last_day amount )],
        waitlist_joined         => [qw( child_name session_name )],
        waitlist_offered        => [qw( child_name session_name deadline run_url )],
        waitlist_lapsed         => [qw( child_name session_name )],
        waitlist_offer          => [qw( session_name deadline )],
    );
    for my $template ( sort keys %expect ) {
        my $out = Registry::Email::Template->render( $template, %V );
        for my $var ( $expect{$template}->@* ) {
            like $out->{html}, qr/\Q$V{$var}\E/, "$template html shows $var";
            like $out->{text}, qr/\Q$V{$var}\E/, "$template text shows $var";
        }
    }
    my $note = Registry::Email::Template->render( message_notification => %V, subject => 'Pay up', body => 'An instalment failed.' );
    like $note->{html}, qr/\Q$V{pay_link}\E/, 'a message carries its pay link';
    like $note->{text}, qr/\Q$V{pay_link}\E/, 'in text too';
    like $note->{html}, qr/\Q$V{run_url}\E/, 'and its run link';
};

subtest 'a template naming enrollment fails' => sub {
    for my $template (qw( enrollment_confirmation waitlist_joined waitlist_offered waitlist_lapsed waitlist_offer message_notification )) {
        my $out = Registry::Email::Template->render( $template, %V, subject => 'Hi', body => 'Hello' );
        unlike $out->{html}, qr/enrol/i, "$template html never says enrollment";
        unlike $out->{text}, qr/enrol/i, "$template text never says enrollment";
    }
    eval { Registry::Email::Template->render( enrollment_confirmation => %V, enrollment_id => 'e1' ) };
    like $@, qr/enrollment/i, 'a variable keyed on an enrollment is refused';
};

subtest 'a confirmation leaves out rows it has no value for' => sub {
    my $out = Registry::Email::Template->render( enrollment_confirmation =>
        name => 'Pat', session_name => 'Robot Club', first_day => '2027-06-07' );
    for my $label (qw( Child Amount Location )) {
        unlike $out->{html}, qr/\Q$label:\E/, "html has no empty $label row";
        unlike $out->{text}, qr/\Q$label:\E/, "text has no empty $label row";
    }
    like $out->{html}, qr/Robot Club/, 'but keeps the rows it has';
    like $out->{text}, qr/First day: 2027-06-07/, 'in text too';
    unlike $out->{text}, qr/Last day:/, 'and drops the missing last day';
};

subtest 'an empty or relative pay link shows no button' => sub {
    for my $link ( '', '/session-checkout/r1/pay', 'javascript:alert(1)', 'ftp://x.test/pay' ) {
        my $out = Registry::Email::Template->render( message_notification => name => 'Pat', subject => 'S', body => 'B', pay_link => $link );
        unlike $out->{html}, qr/Pay here/, "no button for '$link'";
        unlike $out->{text}, qr/Pay here/, "no text link for '$link'";
    }
    my $ok = Registry::Email::Template->render( message_notification => name => 'Pat', subject => 'S', body => 'B', pay_link => 'https://x.test/pay' );
    like $ok->{html}, qr/Pay here/, 'an absolute https link gets the button';
};

subtest 'the three signup waitlist templates use signup wording and escape the studio name' => sub {
    my %v = ( name => 'Pat', studio_name => '<b>Robot</b> Studio', deadline => 'Tuesday, December 8 at 3:28 AM (New York time)',
              place_url => 'https://registry.example.test/tenant-signup?place=abc123' );
    for my $type (qw( signup_waitlist_joined signup_place_offered signup_place_lapsed )) {
        my $out = Registry::Email::Template->render( $type, %v );
        like $out->{html}, qr/Pat/, "$type greets the person";
        like $out->{html}, qr/&lt;b&gt;Robot/, "$type escapes the studio name in html";
        like $out->{text}, qr/<b>Robot<\/b> Studio/, "$type keeps it as typed in text";
        unlike $out->{html} . $out->{text}, qr/child|session|payer|No content available/i, "$type has no child, session or payer";
    }
    my $offer = Registry::Email::Template->render( signup_place_offered => %v );
    like $offer->{html}, qr{href="https://registry\.example\.test/tenant-signup\?place=abc123"}, 'the offer links the place';
    like $offer->{text}, qr{tenant-signup\?place=abc123}, 'in text too';
    like $offer->{text}, qr/December 8/, 'and names the deadline';
};

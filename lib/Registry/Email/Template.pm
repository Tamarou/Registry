# ABOUTME: HTML email template renderer for Registry notification emails
# ABOUTME: Provides render() returning { html, text } with inline CSS and HTML escaping
use 5.42.0;

package Registry::Email::Template;

use Carp qw(carp croak);

# HTML-escape a scalar value for safe insertion into HTML
sub _escape_html {
    my ($val) = @_;
    return '' unless defined $val;
    my $s = "$val";
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    $s =~ s/"/&quot;/g;
    $s =~ s/'/&#39;/g;
    return $s;
}

# Wrap content in the base HTML email layout
sub _html_layout {
    my ($content) = @_;
    return <<"END_HTML";
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Registry Notification</title>
</head>
<body style="margin:0;padding:0;background-color:#f4f4f4;font-family:Arial,Helvetica,sans-serif;">
<table width="100%" cellpadding="0" cellspacing="0" style="background-color:#f4f4f4;">
  <tr>
    <td align="center" style="padding:20px 0;">
      <table width="600" cellpadding="0" cellspacing="0" style="width:100%;max-width:600px;background-color:#ffffff;border-radius:8px;overflow:hidden;">
        <tr>
          <td style="background-color:#2c5f8a;padding:24px 32px;">
            <h1 style="margin:0;color:#ffffff;font-size:24px;font-weight:bold;">Registry</h1>
          </td>
        </tr>
        <tr>
          <td style="padding:32px;">
            $content
          </td>
        </tr>
        <tr>
          <td style="background-color:#f0f0f0;padding:16px 32px;border-top:1px solid #e0e0e0;">
            <p style="margin:0;color:#666666;font-size:12px;">
              This email was sent by the Registry system. Please do not reply to this email.
            </p>
          </td>
        </tr>
      </table>
    </td>
  </tr>
</table>
</body>
</html>
END_HTML
}

# Wrap content in a plain-text layout
sub _text_layout {
    my ($content) = @_;
    return <<"END_TEXT";
Registry
--------

$content

--
This email was sent by the Registry system.
END_TEXT
}

# Template definitions: each returns (html_body, text_body)
my %TEMPLATES = (

    enrollment_confirmation => sub {
        my (%v) = @_;
        my $name     = _escape_html($v{name}         // '');
        my $child    = _escape_html($v{child_name}   // '');
        my $session  = _escape_html($v{session_name} // '');
        my $first    = _escape_html($v{first_day}    // '');
        my $last     = _escape_html($v{last_day}     // '');
        my $amount   = _escape_html($v{amount}       // '');
        my $location = _escape_html($v{location}     // '');
        my @lines    = @{ $v{lines} // [] };

        # A session cart lists each child's booking: session, days, price,
        # plan with its due dates, and the policies it was sold under.
        if (@lines) {
            my $items = join '', map { '<li style="color:#333333;line-height:1.6;margin-bottom:8px;">'
                . _escape_html($_) . '</li>' } @lines;
            my $total_html = length $amount ? qq{<p style="color:#333333;line-height:1.6;"><strong>Total:</strong> $amount</p>} : '';
            my $total_text = length $amount ? "Total: $v{amount}\n\n" : '';
            my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Booking Confirmed</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">Your booking is confirmed:</p>
<ul>$items</ul>
$total_html
<p style="color:#333333;line-height:1.6;">We look forward to seeing you!</p>
END
            my $text = "Booking Confirmed\n\nHello " . ( $v{name} // '' ) . ",\n\nYour booking is confirmed:\n\n"
                . join( '', map {"  - $_\n\n"} @lines ) . $total_text . "We look forward to seeing you!\n";
            return ( $html, $text );
        }

        # A row with no value is left out, not printed empty.
        my @rows = grep { length( $_->[1] // '' ) } (
            [ 'Child'     => $v{child_name}   ], [ 'Session'  => $v{session_name} ],
            [ 'First day' => $v{first_day}    ], [ 'Last day' => $v{last_day}     ],
            [ 'Location'  => $v{location}     ], [ 'Amount'   => $v{amount}       ],
        );
        my $rows_html = join '', map {
            my $bold = $_->[0] eq 'Session' ? 'font-weight:bold;' : '';
            '  <tr><td style="color:#666666;width:120px;">' . $_->[0] . ':</td><td style="color:#333333;' . $bold . '">'
                . _escape_html( $_->[1] ) . "</td></tr>\n"
        } @rows;
        my $rows_text = join '', map { sprintf "  %-10s %s\n", "$_->[0]:", $_->[1] } @rows;

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Booking Confirmed</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">Your booking is confirmed:</p>
<table cellpadding="8" cellspacing="0" style="width:100%;background-color:#f8f9fa;border-radius:4px;margin:16px 0;">
$rows_html</table>
<p style="color:#333333;line-height:1.6;">We look forward to seeing you!</p>
END

        my $text = "Booking Confirmed\n\nHello " . ( $v{name} // '' ) . ",\n\nYour booking is confirmed:\n\n"
            . $rows_text . "\nWe look forward to seeing you!\n";
        return ($html, $text);
    },

    waitlist_joined => sub {
        my (%v) = @_;
        my $name     = _escape_html($v{name}       // '');
        my $child    = _escape_html($v{child_name} // '');
        my $event    = _escape_html($v{session_name} // '');
        my $location = _escape_html($v{location}   // '');
        my $who      = $child || 'your child';

        # A position only where the queue is a first-come line (the session
        # waitlist); the old per-class waitlist gives none.
        my $place_html = $v{position}
            ? "<p style=\"color:#333333;line-height:1.6;\">$who is number " . _escape_html($v{position}) . ' in line.</p>'
            : '';
        my $charge_html = $v{nothing_charged}
            ? '<p style="color:#333333;line-height:1.6;">Nothing has been charged. '
            . 'A place is only charged for once it is offered and accepted.</p>'
            : '';

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">On the Waitlist</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">$who is on the waitlist for the following program:</p>
<table cellpadding="8" cellspacing="0" style="width:100%;background-color:#f8f9fa;border-radius:4px;margin:16px 0;">
  <tr><td style="color:#666666;width:120px;">Program:</td><td style="color:#333333;font-weight:bold;">$event</td></tr>
  <tr><td style="color:#666666;">Location:</td><td style="color:#333333;">$location</td></tr>
</table>
$place_html
$charge_html
<p style="color:#333333;line-height:1.6;">We will email you if a place opens up.</p>
END

        my $raw_name  = $v{name}       // '';
        my $raw_child = $v{child_name} // '';
        my $raw_event = $v{session_name} // '';
        my $raw_loc   = $v{location}   // '';
        my $raw_who   = $raw_child || 'your child';
        my $charge_text = $v{nothing_charged}
            ? "\nNothing has been charged. A place is only charged for once it is\noffered and accepted.\n"
            : '';

        my $place_text = $v{position} ? "\n$raw_who is number $v{position} in line.\n" : '';

        my $text = <<"END";
On the Waitlist

Hello $raw_name,

$raw_who is on the waitlist for the following program:

  Program:  $raw_event
  Location: $raw_loc
$place_text$charge_text
We will email you if a place opens up.
END

        return ($html, $text);
    },

    waitlist_offer => sub {
        my (%v) = @_;
        my $name     = _escape_html($v{name}         // '');
        my $event    = _escape_html($v{session_name} // '');
        my $deadline = _escape_html($v{deadline}     // '');

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Waitlist Offer</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">A spot has opened up in <strong>$event</strong>. You have been offered a place from the waitlist.</p>
<p style="color:#333333;line-height:1.6;">Please respond by <strong>$deadline</strong> to confirm your booking.</p>
<p style="color:#333333;line-height:1.6;">If you do not respond by the deadline, your spot will be offered to the next person on the waitlist.</p>
END

        my $raw_name     = $v{name}         // '';
        my $raw_event    = $v{session_name} // '';
        my $raw_deadline = $v{deadline}     // '';
        my $text = <<"END";
Waitlist Offer

Hello $raw_name,

A spot has opened up in $raw_event. You have been offered a place from the waitlist.

Please respond by $raw_deadline to confirm your booking.

If you do not respond by the deadline, your spot will be offered to the next person on the waitlist.
END
        return ($html, $text);
    },

    waitlist_offered => sub {
        my (%v) = @_;
        my $name     = _escape_html($v{name}       // '');
        my $event    = _escape_html($v{session_name} // '');
        my $deadline = _escape_html($v{deadline}   // '');
        my $url      = _escape_html($v{run_url}    // '');
        my $who      = _escape_html($v{child_name} // '') || 'your child';

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">A Place Is Open</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">A place has opened up for $who in <strong>$event</strong>, and we are holding it for you.</p>
<p style="color:#333333;line-height:1.6;">Please check out by <strong>$deadline</strong> to confirm the booking. You choose a price and a payment plan at checkout.</p>
<p style="text-align:center;margin:24px 0;"><a href="$url" style="background-color:#2c5f8a;color:#ffffff;padding:12px 24px;text-decoration:none;border-radius:4px;font-weight:bold;">Book the place</a></p>
<p style="color:#666666;font-size:14px;line-height:1.6;">Or copy and paste this URL into your browser:<br>$url</p>
<p style="color:#333333;line-height:1.6;">If the place is not booked by the deadline, it will be offered to the next child on the waitlist.</p>
END

        my $raw_name     = $v{name}       // '';
        my $raw_event    = $v{session_name} // '';
        my $raw_deadline = $v{deadline}   // '';
        my $raw_url      = $v{run_url}    // '';
        my $raw_who      = $v{child_name} || 'your child';
        my $text = <<"END";
A Place Is Open

Hello $raw_name,

A place has opened up for $raw_who in $raw_event, and we are holding it for you.

Please check out by $raw_deadline to confirm the booking. You choose a price
and a payment plan at checkout:

$raw_url

If the place is not booked by the deadline, it will be offered to the next
child on the waitlist.
END
        return ($html, $text);
    },

    waitlist_lapsed => sub {
        my (%v) = @_;
        my $name  = _escape_html($v{name}       // '');
        my $event = _escape_html($v{session_name} // '');
        my $who   = _escape_html($v{child_name} // '') || 'your child';

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Your Offer Has Lapsed</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">The place held for $who in <strong>$event</strong> was not booked in time, so it has gone to the next child in line.</p>
<p style="color:#333333;line-height:1.6;">You can join the waitlist again if the session is still full.</p>
END

        my $raw_name  = $v{name}       // '';
        my $raw_event = $v{session_name} // '';
        my $raw_who   = $v{child_name} || 'your child';
        my $text = <<"END";
Your Offer Has Lapsed

Hello $raw_name,

The place held for $raw_who in $raw_event was not booked in time, so it has
gone to the next child in line.

You can join the waitlist again if the session is still full.
END
        return ($html, $text);
    },

    # A person with no account yet, waiting to sign a studio up.
    signup_waitlist_joined => sub {
        my (%v) = @_;
        my $name   = _escape_html($v{name}        // '');
        my $studio = _escape_html($v{studio_name} // '');
        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">You Are on the Waitlist</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">We are welcoming a limited number of new tenants each day. We have added <strong>$studio</strong> to the waitlist, and we will email you when a place opens. You will have 48 hours to use it.</p>
END
        my $text = <<"END";
You Are on the Waitlist

Hello $v{name},

We are welcoming a limited number of new tenants each day. We have added
$v{studio_name} to the waitlist, and we will email you when a place opens.
You will have 48 hours to use it.
END
        return ($html, $text);
    },

    signup_place_offered => sub {
        my (%v) = @_;
        my $name     = _escape_html($v{name}        // '');
        my $studio   = _escape_html($v{studio_name} // '');
        my $deadline = _escape_html($v{deadline}    // '');
        my $url      = _escape_html($v{place_url}   // '');
        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">A Place Is Open</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">A place has opened for <strong>$studio</strong>, and we are holding it for you until <strong>$deadline</strong>.</p>
<p style="text-align:center;margin:24px 0;"><a href="$url" style="background-color:#2c5f8a;color:#ffffff;padding:12px 24px;text-decoration:none;border-radius:4px;font-weight:bold;">Sign up your tenant</a></p>
<p style="color:#666666;font-size:14px;line-height:1.6;">Or copy and paste this URL into your browser:<br>$url</p>
<p style="color:#333333;line-height:1.6;">If you do not use it by then, it goes to the next person waiting.</p>
END
        my $text = <<"END";
A Place Is Open

Hello $v{name},

A place has opened for $v{studio_name}, and we are holding it for you until
$v{deadline}:

$v{place_url}

If you do not use it by then, it goes to the next person waiting.
END
        return ($html, $text);
    },

    signup_place_lapsed => sub {
        my (%v) = @_;
        my $name   = _escape_html($v{name}        // '');
        my $studio = _escape_html($v{studio_name} // '');
        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Your Place Has Lapsed</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">The place held for <strong>$studio</strong> was not used in time, so it has gone to the next person waiting. You can join the waitlist again.</p>
END
        my $text = <<"END";
Your Place Has Lapsed

Hello $v{name},

The place held for $v{studio_name} was not used in time, so it has gone to
the next person waiting. You can join the waitlist again.
END
        return ($html, $text);
    },

    attendance_alert => sub {
        my (%v) = @_;
        my $name       = _escape_html($v{name}       // '');
        my $event      = _escape_html($v{event}      // '');
        my $start_time = _escape_html($v{start_time} // '');
        my $location   = _escape_html($v{location}   // '');

        my $html = <<"END";
<h2 style="color:#c0392b;margin-top:0;">Attendance Alert</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">Attendance has not been recorded for the following event:</p>
<table cellpadding="8" cellspacing="0" style="width:100%;background-color:#fff3f3;border-radius:4px;border-left:4px solid #c0392b;margin:16px 0;">
  <tr><td style="color:#666666;width:120px;">Event:</td><td style="color:#333333;font-weight:bold;">$event</td></tr>
  <tr><td style="color:#666666;">Time:</td><td style="color:#333333;">$start_time</td></tr>
  <tr><td style="color:#666666;">Location:</td><td style="color:#333333;">$location</td></tr>
</table>
<p style="color:#333333;line-height:1.6;">Please record attendance as soon as possible.</p>
END

        my $raw_name  = $v{name}       // '';
        my $raw_event = $v{event}      // '';
        my $raw_time  = $v{start_time} // '';
        my $raw_loc   = $v{location}   // '';
        my $text = <<"END";
Attendance Alert

Hello $raw_name,

Attendance has not been recorded for the following event:

  Event:    $raw_event
  Time:     $raw_time
  Location: $raw_loc

Please record attendance as soon as possible.
END
        return ($html, $text);
    },

    message_notification => sub {
        my (%v) = @_;
        my $name    = _escape_html($v{name}    // '');
        my $subject = _escape_html($v{subject} // '');
        my $body    = _escape_html($v{body}    // '');

        # A message about a payment or a booking can carry the link to act on it.
        # Only an absolute http(s) URL becomes a link; anything else is dropped.
        my @links = grep { ( $_->[1] // '' ) =~ m{\Ahttps?://[^\s]+\z}i }
            ( [ 'Pay here', $v{pay_link} ], [ 'Open your booking', $v{run_url} ] );
        my $links_html = join '', map {
            my $url = _escape_html( $_->[1] );
            qq{<p style="text-align:center;margin:24px 0;"><a href="$url" style="background-color:#2c5f8a;color:#ffffff;padding:12px 24px;text-decoration:none;border-radius:4px;font-weight:bold;">$_->[0]</a></p>\n}
              . qq{<p style="color:#666666;font-size:14px;line-height:1.6;">Or copy and paste this URL into your browser:<br>$url</p>\n}
        } @links;
        my $links_text = join '', map {"\n$_->[0]: $_->[1]\n"} @links;

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">New Message</h2>
<p style="color:#333333;line-height:1.6;">Hello $name,</p>
<p style="color:#333333;line-height:1.6;">You have received a new message:</p>
<div style="background-color:#f8f9fa;border-radius:4px;padding:16px;margin:16px 0;">
  <p style="color:#2c5f8a;font-weight:bold;margin-top:0;">$subject</p>
  <p style="color:#333333;line-height:1.6;margin-bottom:0;">$body</p>
</div>
$links_html
END

        my $raw_name    = $v{name}    // '';
        my $raw_subject = $v{subject} // '';
        my $raw_body    = $v{body}    // '';
        my $text = <<"END";
New Message

Hello $raw_name,

You have received a new message:

Subject: $raw_subject

$raw_body
$links_text
END
        return ($html, $text);
    },

    magic_link_login => sub {
        my (%v) = @_;
        my $tenant_name    = _escape_html($v{tenant_name}    // '');
        my $magic_link_url = _escape_html($v{magic_link_url} // '');
        my $raw_hours      = $v{expires_in_hours} // '';
        my $valid_for      = $raw_hours eq '1' ? '1 hour' : "$raw_hours hours";
        my $html_valid_for = _escape_html($valid_for);

        # After the button, so that the lines a lock screen shows do not reach it.
        # A mail nobody can type a code for (see AccountCheck) has none.
        my $code = _escape_html($v{sign_in_code} // '');
        my $html_code = length $code ? <<"END" : '';
<p style="color:#333333;line-height:1.6;">Or type this code on the page where you asked for this mail. It signs in the device that shows that page.</p>
<p style="margin:16px 0;color:#333333;font-size:32px;font-weight:bold;letter-spacing:6px;">$code</p>
<p style="color:#333333;line-height:1.6;"><strong>Never give this code to anyone. We will never ask you for it by phone or message.</strong></p>
END
        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Sign In to $tenant_name</h2>
<p style="color:#333333;line-height:1.6;">Press the button to sign in on the device where you read this mail. It works once, within $html_valid_for.</p>
<p style="margin:24px 0;">
  <a href="$magic_link_url" style="background-color:#2c5f8a;color:#ffffff;padding:12px 24px;text-decoration:none;border-radius:4px;font-weight:bold;">Sign In</a>
</p>
$html_code
<p style="color:#666666;font-size:14px;line-height:1.6;">If you did not ask to sign in, you can safely ignore this email.</p>
<p style="color:#666666;font-size:14px;line-height:1.6;word-break:break-all;">Or copy and paste this URL into your browser:<br>$magic_link_url</p>
END

        my $raw_tenant_name    = $v{tenant_name}    // '';
        my $raw_magic_link_url = $v{magic_link_url} // '';
        my $text_code = length $code ? <<"END" : '';

Or type this code on the page where you asked for this mail. It signs in the device that shows that page.

    $v{sign_in_code}

Never give this code to anyone. We will never ask you for it by phone or message.
END
        my $text = <<"END";
Sign In to $raw_tenant_name

Open this link to sign in on the device where you read this mail. It works once, within $valid_for.

$raw_magic_link_url
$text_code
If you did not ask to sign in, you can safely ignore this email.
END
        return ($html, $text);
    },

    magic_link_invite => sub {
        my (%v) = @_;
        my $tenant_name    = _escape_html($v{tenant_name}    // '');
        my $inviter_name   = _escape_html($v{inviter_name}   // '');
        my $role           = _escape_html($v{role}           // '');
        my $magic_link_url = _escape_html($v{magic_link_url} // '');

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">You've Been Invited to $tenant_name</h2>
<p style="color:#333333;line-height:1.6;"><strong>$inviter_name</strong> has invited you to join <strong>$tenant_name</strong> as a <strong>$role</strong>.</p>
<p style="color:#333333;line-height:1.6;">Click the link below to accept the invitation and set up your account.</p>
<p style="margin:24px 0;">
  <a href="$magic_link_url" style="background-color:#2c5f8a;color:#ffffff;padding:12px 24px;text-decoration:none;border-radius:4px;font-weight:bold;">Accept Invitation</a>
</p>
<p style="color:#666666;font-size:14px;line-height:1.6;">If you were not expecting this invitation, you can safely ignore this email.</p>
<p style="color:#666666;font-size:14px;line-height:1.6;">Or copy and paste this URL into your browser:<br>$magic_link_url</p>
END

        my $raw_tenant_name    = $v{tenant_name}    // '';
        my $raw_inviter_name   = $v{inviter_name}   // '';
        my $raw_role           = $v{role}           // '';
        my $raw_magic_link_url = $v{magic_link_url} // '';
        my $text = <<"END";
You've Been Invited to $raw_tenant_name

$raw_inviter_name has invited you to join $raw_tenant_name as a $raw_role.

Click the link below to accept the invitation and set up your account.

$raw_magic_link_url

If you were not expecting this invitation, you can safely ignore this email.
END
        return ($html, $text);
    },

    email_verification => sub {
        my (%v) = @_;
        my $tenant_name      = _escape_html($v{tenant_name}      // '');
        my $verification_url = _escape_html($v{verification_url} // '');

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Verify Your Email Address</h2>
<p style="color:#333333;line-height:1.6;">Thank you for registering with $tenant_name. Please verify your email address by clicking the link below.</p>
<p style="margin:24px 0;">
  <a href="$verification_url" style="background-color:#2c5f8a;color:#ffffff;padding:12px 24px;text-decoration:none;border-radius:4px;font-weight:bold;">Verify Email</a>
</p>
<p style="color:#666666;font-size:14px;line-height:1.6;">If you did not create an account with $tenant_name, you can safely ignore this email.</p>
<p style="color:#666666;font-size:14px;line-height:1.6;">Or copy and paste this URL into your browser:<br>$verification_url</p>
END

        my $raw_tenant_name      = $v{tenant_name}      // '';
        my $raw_verification_url = $v{verification_url} // '';
        my $text = <<"END";
Verify Your Email Address

Thank you for registering with $raw_tenant_name. Please verify your email address by clicking the link below.

$raw_verification_url

If you did not create an account with $raw_tenant_name, you can safely ignore this email.
END
        return ($html, $text);
    },

    passkey_registered => sub {
        my (%v) = @_;
        my $tenant_name = _escape_html($v{tenant_name} // '');
        my $device_name = _escape_html($v{device_name} // '');

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">New Passkey Added</h2>
<p style="color:#333333;line-height:1.6;">A new passkey has been added to your $tenant_name account.</p>
<table cellpadding="8" cellspacing="0" style="width:100%;background-color:#f8f9fa;border-radius:4px;margin:16px 0;">
  <tr><td style="color:#666666;width:120px;">Device:</td><td style="color:#333333;font-weight:bold;">$device_name</td></tr>
</table>
<p style="color:#333333;line-height:1.6;">If you did not add this passkey, please contact support immediately and secure your account.</p>
END

        my $raw_tenant_name = $v{tenant_name} // '';
        my $raw_device_name = $v{device_name} // '';
        my $text = <<"END";
New Passkey Added

A new passkey has been added to your $raw_tenant_name account.

  Device: $raw_device_name

If you did not add this passkey, please contact support immediately and secure your account.
END
        return ($html, $text);
    },

    passkey_removed => sub {
        my (%v) = @_;
        my $tenant_name = _escape_html($v{tenant_name} // '');
        my $device_name = _escape_html($v{device_name} // '');

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Passkey Removed</h2>
<p style="color:#333333;line-height:1.6;">A passkey has been removed from your $tenant_name account.</p>
<table cellpadding="8" cellspacing="0" style="width:100%;background-color:#f8f9fa;border-radius:4px;margin:16px 0;">
  <tr><td style="color:#666666;width:120px;">Device:</td><td style="color:#333333;font-weight:bold;">$device_name</td></tr>
</table>
<p style="color:#333333;line-height:1.6;">If you did not remove this passkey, please contact support immediately and secure your account.</p>
END

        my $raw_tenant_name = $v{tenant_name} // '';
        my $raw_device_name = $v{device_name} // '';
        my $text = <<"END";
Passkey Removed

A passkey has been removed from your $raw_tenant_name account.

  Device: $raw_device_name

If you did not remove this passkey, please contact support immediately and secure your account.
END
        return ($html, $text);
    },

    domain_verified => sub {
        my (%v) = @_;
        my $tenant_name = _escape_html($v{tenant_name} // '');
        my $domain      = _escape_html($v{domain}      // '');

        my $html = <<"END";
<h2 style="color:#2c5f8a;margin-top:0;">Your Custom Domain Is Active</h2>
<p style="color:#333333;line-height:1.6;">Great news! Your custom domain has been verified and is now active for <strong>$tenant_name</strong>.</p>
<table cellpadding="8" cellspacing="0" style="width:100%;background-color:#f8f9fa;border-radius:4px;margin:16px 0;">
  <tr><td style="color:#666666;width:120px;">Domain:</td><td style="color:#333333;font-weight:bold;">$domain</td></tr>
</table>
<p style="color:#333333;line-height:1.6;">Your site is now accessible at <strong>$domain</strong>.</p>
<div style="background-color:#fff8e1;border-left:4px solid #f59e0b;padding:12px 16px;margin:16px 0;border-radius:0 4px 4px 0;">
  <p style="color:#333333;line-height:1.6;margin:0;"><strong>Important:</strong> Because your domain has changed, any existing passkeys registered under the previous domain will no longer work. Please re-register your passkey on the new domain to continue using passwordless sign-in.</p>
</div>
END

        my $raw_tenant_name = $v{tenant_name} // '';
        my $raw_domain      = $v{domain}      // '';
        my $text = <<"END";
Your Custom Domain Is Active

Great news! Your custom domain has been verified and is now active for $raw_tenant_name.

  Domain: $raw_domain

Your site is now accessible at $raw_domain.

Important: Because your domain has changed, any existing passkeys registered under the previous domain will no longer work. Please re-register your passkey on the new domain to continue using passwordless sign-in.
END
        return ($html, $text);
    },

    domain_verification_failed => sub {
        my (%v) = @_;
        my $tenant_name = _escape_html($v{tenant_name} // '');
        my $domain      = _escape_html($v{domain}      // '');
        my $error       = _escape_html($v{error}       // '');
        my $retry_url   = _escape_html($v{retry_url}   // '');

        my $html = <<"END";
<h2 style="color:#c0392b;margin-top:0;">Domain Verification Failed</h2>
<p style="color:#333333;line-height:1.6;">We were unable to verify your custom domain for <strong>$tenant_name</strong>.</p>
<table cellpadding="8" cellspacing="0" style="width:100%;background-color:#fff3f3;border-radius:4px;border-left:4px solid #c0392b;margin:16px 0;">
  <tr><td style="color:#666666;width:120px;">Domain:</td><td style="color:#333333;font-weight:bold;">$domain</td></tr>
  <tr><td style="color:#666666;">Reason:</td><td style="color:#333333;">$error</td></tr>
</table>
<p style="color:#333333;line-height:1.6;">Please check your DNS settings and try again. Verification can be retried from your domain management page.</p>
<p style="margin:24px 0;">
  <a href="$retry_url" style="background-color:#2c5f8a;color:#ffffff;padding:12px 24px;text-decoration:none;border-radius:4px;font-weight:bold;">Manage Domains</a>
</p>
<p style="color:#666666;font-size:14px;line-height:1.6;">Or copy and paste this URL into your browser:<br>$retry_url</p>
END

        my $raw_tenant_name = $v{tenant_name} // '';
        my $raw_domain      = $v{domain}      // '';
        my $raw_error       = $v{error}       // '';
        my $raw_retry_url   = $v{retry_url}   // '';
        my $text = <<"END";
Domain Verification Failed

We were unable to verify your custom domain for $raw_tenant_name.

  Domain: $raw_domain
  Reason: $raw_error

Please check your DNS settings and try again. Verification can be retried from your domain management page.

$raw_retry_url
END
        return ($html, $text);
    },
);

# Render a named template with the given variables.
# Returns a hashref with keys 'html' and 'text'.
# Unknown templates return a generic fallback. Missing variables default to ''.
sub render {
    my ($class, $template_name, %vars) = @_;

    $template_name //= '';

    # Emails speak of children, sessions and entitlements: no variable may be
    # keyed on an enrollment.
    if ( my ($bad) = grep {/enrol/i} keys %vars ) {
        croak "Email template variable '$bad' names an enrollment; use the child, session and entitlement variables";
    }

    my $builder = $TEMPLATES{$template_name};

    unless ($builder) {
        carp "Unknown email template: '$template_name'" if $template_name ne '';
        # Generic fallback
        my $fallback_html = _html_layout('<p style="color:#333333;">No content available.</p>');
        my $fallback_text = _text_layout('No content available.');
        return { html => $fallback_html, text => $fallback_text };
    }

    my ($html_body, $text_body) = $builder->(%vars);

    return {
        html => _html_layout($html_body),
        text => _text_layout($text_body),
    };
}

1;

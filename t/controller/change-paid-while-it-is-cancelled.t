#!/usr/bin/env perl
# ABOUTME: A change that is paid while its charge is cancelled, or when that failed, is made, refunded or put before the admins, once.
# ABOUTME: Real pages, runs and webhooks over HTTP; only Stripe is a fake one, on a port of this machine.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::ChangePages;

paid_after_its_seats_lapsed($_) for 'the cancel fails and the old form is paid',
    'the form is paid while the cancel runs';

done_testing;

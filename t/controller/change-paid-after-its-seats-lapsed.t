#!/usr/bin/env perl
# ABOUTME: A change that is paid after its seats were let go, or their hold is gone, is made, refunded or put before the admins, once.
# ABOUTME: Real pages, runs and webhooks over HTTP; only Stripe is a fake one, on a port of this machine.
BEGIN { $ENV{EMAIL_SENDER_TRANSPORT} = 'Test' }

use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Test::Registry::ChangePages;

paid_after_its_seats_lapsed($_) for 'the hold was released before',
    'the hold is gone';

done_testing;

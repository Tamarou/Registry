#!/usr/bin/env perl
# ABOUTME: The Minion that cpanfile.snapshot installs must know every migration production's minion schema has run.
# ABOUTME: Minion refuses to start when the database is ahead of its code, which takes the worker down.

use 5.42.0;
use warnings;
use Test::More;

# Production's minion schema is at migration 26, which Minion 13.0 added. An
# older Minion dies with "Active version 26 is greater than the latest version".
require_ok 'Minion';
cmp_ok Minion->VERSION, '>=', 13.0, 'Minion is 13.0 or later, the first release with migration 26';

# Minion::Backend::Pg 13 needs Mojo::Pg 5, which Minion's metadata does not declare.
require_ok 'Minion::Backend::Pg';

done_testing;

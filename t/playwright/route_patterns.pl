#!/usr/bin/env perl
# ABOUTME: Prints the app's GET routes as JSON, in dispatch order, for the coverage fixture to match visits against.
# ABOUTME: global-setup.js runs it once per Playwright run and writes t/playwright/.route-patterns.json.
use 5.42.0;
use lib qw(lib t/lib);

use Mojo::JSON qw(encode_json);
use Test::Registry::Mojo;
use Test::Registry::RouteTable qw(get_routes);

say encode_json( [ get_routes( Test::Registry::Mojo->new('Registry')->app ) ] );

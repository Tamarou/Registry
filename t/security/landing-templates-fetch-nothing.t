#!/usr/bin/env perl
# ABOUTME: Landing, step, layout and partial templates render only what they are given: none calls the
# ABOUTME: dao helper, a database handle or a DAO class; a fetch belongs in the step's landing_data/prepare.
use 5.42.0;
use warnings;
use experimental qw(signatures);
use lib qw(lib t/lib);

use Mojo::File qw( path tempdir );
use Test::More;
use Test::Registry::TemplateFetch qw( fetch_lines scanned_templates fetch_problems workflow_slugs );

subtest 'scanner flags every fetch form' => sub {
    my %fetches = (
        'dao helper on a % line'       => q{% my $wf = dao->find('Registry::DAO::Workflow', { slug => 'x' });},
        'dao helper in <%= %>'         => q{<p><%= dao->find('Registry::DAO::Workflow', {})->name %></p>},
        '$c->dao'                      => q{% my $rows = $c->dao->db;},
        '$c->dao in <%= %>'            => q{<%= $c->dao('registry')->x %>},
        'app->dao'                     => q{% my $d = app->dao;},
        'app->dao in <%= %>'           => q{<%= scalar app->dao->x %>},
        '$db->'                        => q{% my $n = $db->query('SELECT 1')->array->[0];},
        '$db-> in <%= %>'              => q{<%= $db->select('users')->rows %>},
        '$self->app->db'               => q{% my $h = $self->app->db;},
        '$self->app->db in <%= %>'     => q{<%= $self->app->db->query('SELECT 1')->rows %>},
        'DAO class method'             => q{% my $u = Registry::DAO::Foo->find($x, { id => 1 });},
        'DAO class method in <%= %>'   => q{<%= Registry::DAO::Foo->find($x, {})->name %>},
        'tag spanning lines'           => qq{<div>\n<%= join ',',\n  map { \$_->name } Registry::DAO::Foo->list(\$x) %>\n</div>},
        'plain <% %> tag'              => q{<% my $u = dao->find('Registry::DAO::User', {}); %>},
    );
    for my $name ( sort keys %fetches ) {
        ok scalar( fetch_lines( $fetches{$name} ) ), "flags $name";
    }
    is_deeply [ fetch_lines(qq{<p>a</p>\n% my \$wf = dao->find('W', {});}) ],
        [q{line 2: my $wf = dao->find('W', {});}], 'names the line it found';

    my %clean = (
        '%# comment mentioning dao'      => q{%# The step calls dao->find for us, never this template.},
        '<%# %> comment mentioning dao'  => q{<%# $db->query and dao->find live in the step %>},
        'HTML text naming a DAO class'   => q{<option value="Registry::DAO::WorkflowStep">Registry::DAO::WorkflowStep</option>},
        'HTML comment naming a DAO call' => q{<!-- derives it with Registry::DAO::Tenant->slug_for_name -->},
        'escaped %% line'                => q{%% dao->find},
        'stash and helpers'              => q{% my $role = tenant_role() // ''; <%= brand->{name} %>},
        'a word containing dao'          => q{% my $daointment = $item->{dao_count};},
    );
    for my $name ( sort keys %clean ) {
        is_deeply [ fetch_lines( $clean{$name} ) ], [], "does not flag $name";
    }
};

subtest 'nested partials and layouts are scanned' => sub {
    my $root = tempdir;
    my %files = (
        'a/b/_x.html.ep'             => 1,    # a partial, nested
        'layouts/plain.html.ep'      => 1,    # any layout, partial or not
        'layouts/deep/inner.html.ep' => 1,
        'some-flow/index.html.ep'    => 1,    # a landing page
        'other/index.html.ep'        => 1,
        'some-flow/step.html.ep'     => 1,    # a step of a shipped workflow
        'some-flow/step/part.html.ep'=> 1,    # a step's section sub-template
        'admin/route-page.html.ep'   => 0,    # rendered by a route, not a step
        'top.html.ep'                => 0,
    );
    for my $rel ( keys %files ) {
        $root->child( split m{/}, $rel )->tap( sub { $_->dirname->make_path } )
            ->spew(qq{% my \$x = dao->find('W', {});\n});
    }
    my @scanned = map { path($_)->to_rel($root)->to_string } scanned_templates( $root, 'some-flow' );
    is_deeply \@scanned, [ sort grep { $files{$_} } keys %files ], 'globbed: every partial, layout, landing and step page';
    is scalar( fetch_problems( map {"$root/$_"} @scanned ) ), scalar(@scanned), 'each one flagged';

    my @real   = scanned_templates( 'templates', workflow_slugs() );
    my %real   = map { $_ => 1 } @real;
    my @layout = map {"$_"} path('templates/layouts')->list_tree->grep(qr/\.html\.ep\z/)->each;
    ok @layout, 'the shipped layouts exist';
    ok $real{$_}, "scans $_" for @layout;
    ok $real{'templates/program-setup/overview.html.ep'}, 'scans a step page';
    ok $real{'templates/tenant-signup/index.html.ep'},    'scans a landing page';
};

subtest 'empty file list fails' => sub {
    is_deeply [ fetch_problems() ], ['no templates to scan'], 'an empty list is a problem, not a pass';
    is_deeply [ scanned_templates( tempdir, 'some-flow' ) ], [], 'an empty templates directory yields no files';
};

subtest 'no landing, step, layout or partial template fetches data' => sub {
    my @files = scanned_templates( 'templates', workflow_slugs() );
    cmp_ok scalar(@files), '>', 50, 'scanned the shipped templates';
    is_deeply [ fetch_problems(@files) ], [], 'none fetches: each takes its data from its step or a helper'
        or diag explain [ fetch_problems(@files) ];
};

done_testing;

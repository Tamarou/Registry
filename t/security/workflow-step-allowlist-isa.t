#!/usr/bin/env perl
# ABOUTME: Every class the workflow step allowlist admits is a Registry::DAO::WorkflowStep, so the isa check behind it
# ABOUTME: in WorkflowStep->find has nothing to refuse; if a non-step module lands in WorkflowSteps/, this fails.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);
use Test::More;
use Mojo::File qw( path );
use Module::Runtime qw( require_module );
use Registry::WorkflowStepClasses;
use Registry::DAO::WorkflowStep;

my $dir     = path('lib/Registry/DAO/WorkflowSteps');
my @classes = sort map { 'Registry::DAO::WorkflowSteps::' . ( $_->to_rel($dir) =~ s/\.pm\z//r =~ s{/}{::}gr ) }
    grep { /\.pm\z/ } $dir->list_tree->each;
cmp_ok scalar @classes, '>', 10, 'the shipped step classes are found';

for my $class (@classes) {
    ok Registry::WorkflowStepClasses::is_allowed($class), "$class is on the allowlist";
    require_module($class);
    isa_ok $class, 'Registry::DAO::WorkflowStep', $class;
}

done_testing;

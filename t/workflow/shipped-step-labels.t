#!/usr/bin/env perl
# ABOUTME: Every step of a workflow that Registry ships has a name short enough for the progress bar, in plain words.
# ABOUTME: The bar shows a step's label, or its description when it has none, so one of the two is at most 30 characters.
use 5.42.0;
use utf8;
use Test::More;
use Mojo::File qw(path);
use YAML::XS ();

# Words of whoever builds Registry. The admin of the platform reads "tenant" in the platform-* workflows, and a
# tenant's own signup says "Your tenant", as its pages do.
my $OURS = qr/\b(?:tenants?|callcc|immutable|resources?|entitlements?|occurrences?|configure|per-|generate|landing|workflows?|runs?)\b/i;

my $steps = 0;
for my $file ( path('workflows')->list_tree->grep(qr/\.ya?ml\z/)->each ) {
    my $workflow = YAML::XS::Load( $file->slurp );
    for my $step ( $workflow->{steps}->@* ) {
        my $where = "$workflow->{slug}/$step->{slug}";
        my $shown = ( $step->{label} // '' ) =~ /\S/ ? $step->{label} : $step->{description} // '';
        $steps++;
        ok length $shown && length $shown <= 30, "$where is short" or diag "it shows: $shown";
        unlike $shown, $OURS, "$where is in plain words" unless "$where $shown" =~ m{\A(?:platform-|tenant-signup/profile Your tenant\z|workflow-creation/|offer-publishing/resource )};
    }
}
cmp_ok $steps, '>', 100, 'all the files were read';

done_testing;

# ABOUTME: Recurring Minion sweep that offers freed seats to the next child in each session's queue and lapses offers whose hold has gone.
# ABOUTME: Covers every tenant schema, registry included; lapses first, so a seat a lapse frees is offered in the same run.
use 5.42.0;
use Object::Pad;

class Registry::Job::WaitlistOffers {
    use Registry::Job::Recurring;
    use Registry::DAO::Tenant;
    use Registry::DAO::WaitlistEntry;
    use List::Util qw( uniq );

    sub register ($class, $app) {
        Registry::Job::Recurring->add_task( $app, waitlist_offers => sub ($job, @args) {
            $class->new->run($job);
        } );
    }

    method run ($job) {
        my $app     = $job->app;
        my $tenants = [ map { $_->{slug} } Registry::DAO::Tenant->get_all_tenant_schemas( $app->dao('registry')->db )->@* ];
        # One broken tenant must not hold up the rest; it is reported by slug, as the other sweeps do.
        my ( @covered, @skipped, %lapsed, %offered, %signup_lapsed, %signup_offered, %signup_failed );
        for my $slug (@$tenants) {
            try {
                my $db    = $app->dao($slug)->db;
                my $ids   = Registry::DAO::WaitlistEntry->lapse_expired( $db, sub ($run_id) {
                    # A payment found settled here is not left for a webhook that already came: its run goes on to book.
                    $app->minion->enqueue( continue_workflow_run => [ { tenant => $slug, run_id => $run_id } ], { attempts => 3 } );
                } );
                my @offers;
                for my $resource ( Registry::DAO::WaitlistEntry->resources_waiting($db) ) {
                    # One offer per free seat: each call holds a seat, so the loop ends when none is free.
                    while ( my $entry = Registry::DAO::WaitlistEntry->offer_next( $db, $resource ) ) {
                        push @offers, $entry->id;
                    }
                }
                $lapsed{$slug}  = $ids    if @$ids;
                $offered{$slug} = \@offers if @offers;
                push @covered, $slug;
                # Its own failure: what registry's child sweep did above stays reported, not skipped.
                try {
                    my $wait = 'Registry::DAO::WaitlistEntry';
                    # People waiting for a studio place are the platform's: only registry has them.
                    my ( @gone, @placed );
                    my @resources = $slug eq 'registry'
                        ? uniq( sort( $wait->limited_resources_waiting($db)->@*, $wait->limited_resources_offered($db)->@* ) ) : ();
                    for my $resource (@resources) {
                        push @gone,   $wait->lapse_signup_offers( $db, $resource )->@*;
                        push @placed, $wait->offer_signup_places( $db, $resource )->@*;
                    }
                    $signup_lapsed{$slug}  = \@gone   if @gone;
                    $signup_offered{$slug} = \@placed if @placed;
                }
                catch ($e) {
                    ( my $reason = "$e" ) =~ s/\s+/ /g;
                    $app->log->error("waitlist_offers: signup places in $slug failed: $reason");
                    $signup_failed{$slug} = $reason;
                }
            }
            catch ($e) {
                ( my $reason = "$e" ) =~ s/\s+/ /g;
                $app->log->error("waitlist_offers: tenant $slug failed: $reason");
                push @skipped, { slug => $slug, error => $reason };
            }
        }
        return $job->finish( { tenants_covered => \@covered, tenants_skipped => \@skipped,
            lapsed => \%lapsed, offered => \%offered,
            signup_lapsed => \%signup_lapsed, signup_offered => \%signup_offered, signup_failed => \%signup_failed } );
    }
}

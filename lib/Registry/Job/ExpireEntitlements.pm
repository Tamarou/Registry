# ABOUTME: Recurring Minion sweep that expires occurrence-bound entitlements once their occurrence has ended.
# ABOUTME: Covers every tenant schema, registry included, and reports per tenant what it expired.
use 5.42.0;
use Object::Pad;

class Registry::Job::ExpireEntitlements {
    use Registry::Job::Recurring;
    use Registry::DAO::Entitlement;
    use Registry::DAO::Tenant;

    sub register ($class, $app) {
        Registry::Job::Recurring->add_task( $app, expire_entitlements => sub ($job, @args) {
            $class->new->run($job);
        } );
    }

    method run ($job) {
        my $app     = $job->app;
        my $tenants = [ map { $_->{slug} } Registry::DAO::Tenant->get_all_tenant_schemas( $app->dao('registry')->db )->@* ];
        # One broken tenant must not hold up the rest; it is reported by slug, as the other sweeps do.
        my ( @covered, @skipped, %expired, %no_expiry );
        for my $slug (@$tenants) {
            try {
                my $ids = Registry::DAO::Entitlement->expire_ended_occurrences( $app->dao($slug)->db );
                $expired{$slug} = $ids if @$ids;
                my $bare = Registry::DAO::Entitlement->versions_without_expiry( $app->dao($slug)->db );
                if (@$bare) {
                    $no_expiry{$slug} = $bare;
                    $app->log->error("expire_entitlements: tenant $slug has offer versions with no expiry policy: @$bare");
                }
                push @covered, $slug;
            }
            catch ($e) {
                ( my $reason = "$e" ) =~ s/\s+/ /g;
                $app->log->error("expire_entitlements: tenant $slug failed: $reason");
                push @skipped, { slug => $slug, error => $reason };
            }
        }
        # Rights that just ended (registry's among them) disable the copies they granted; one pass covers every tenant.
        my $reconciled;
        try { $reconciled = Registry::DAO::Tenant->reconcile_granted_workflows( $app->dao('registry')->db ) }
        catch ($e) {
            ( my $reason = "$e" ) =~ s/\s+/ /g;
            $app->log->error("expire_entitlements: reconciling granted workflows failed: $reason");
        }
        $app->log->error("expire_entitlements: reconcile failed for tenants @{ $reconciled->{failed} }") if $reconciled && @{ $reconciled->{failed} };
        return $job->finish( { tenants_covered => \@covered, tenants_skipped => \@skipped, expired => \%expired, no_expiry => \%no_expiry,
                               reconciled => $reconciled } );
    }
}

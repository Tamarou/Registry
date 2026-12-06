# ABOUTME: The metering ledger: one append-only row per use, recorded once per source against the entitlement that grants it.
# ABOUTME: record joins the caller's transaction and never throws for a missing grant or resource; the use is kept with a reason.
use 5.42.0;
use utf8;

use Object::Pad;

class Registry::DAO::MeteringEvent :isa(Registry::DAO::Object) {
    use Registry::DAO::Entitlement;
    use Carp qw( croak );

    field $id :param :reader;
    field $entitlement_id :param :reader = undef;
    field $holder_tenant_id :param :reader;
    field $resource_id :param :reader = undef;
    field $reason :param :reader = undef;              # no_entitlement or no_resource, set exactly when entitlement_id is not
    field $meter_key :param :reader;
    field $quantity :param :reader;
    field $labels :param :reader;
    field $occurred_at :param :reader;
    field $source_kind :param :reader;
    field $source_id :param :reader;
    field $backfilled :param :reader;
    field $stripe_reported_at :param :reader = undef;
    field $stripe_report_error :param :reader = undef;
    field $stripe_first_attempt_at :param :reader = undef;
    field $stripe_ambiguous :param :reader;
    field $stripe_alerted_at :param :reader = undef;
    field $created_at :param :reader;

    # The ledger is the provider's: registry's, whichever schema $db is in.
    sub table { 'registry.metering_events' }

    # Records one use of registry resource $args->{resource}, by the tenant
    # whose slug is the current schema (registry's own uses are the platform
    # tenant's), once per ($args->{source_kind}, $args->{source_id}): a repeat
    # returns the stored row and writes nothing. It joins the caller's
    # transaction. A use nothing grants, or of a resource that does not exist,
    # is still recorded, with the reason, so recording never stops a send or a run.
    sub record ( $class, $db, $args ) {
        $db = $db->db if $db isa Registry::DAO;
        my %a = ( labels => {}, quantity => 1, %$args );
        defined $a{$_} && length $a{$_} or croak "record needs $_" for qw( meter_key resource source_kind source_id );
        my $tx = $db->dbh->{AutoCommit} ? $db->begin : undef;

        my $holder = $db->query('SELECT id FROM registry.tenants WHERE slug = current_schema()')->array
            // croak 'no tenant has the current schema as its slug';
        my $resource = $db->query( 'SELECT id FROM registry.resources WHERE name = ?', $a{resource} )->array;
        my $granted  = $resource && $class->entitlement_for( $db, $holder->[0], $a{resource}, $a{meter_key} );

        my $row = $db->insert( $class->table, {
            holder_tenant_id => $holder->[0],
            resource_id      => $resource ? $resource->[0] : undef,
            entitlement_id   => $granted  ? $granted->id   : undef,
            reason           => $granted ? undef : $resource ? 'no_entitlement' : 'no_resource',
            labels           => { -json => $a{labels} },
            ( map { $_ => $a{$_} } qw( meter_key quantity source_kind source_id ) ),
            ( defined $a{occurred_at} ? ( occurred_at => $a{occurred_at} ) : () ),
        }, { on_conflict => \'(source_kind, source_id) do nothing', returning => '*' } )->expand->hash;

        # A concurrent record of this source waits on the unique key, then does nothing.
        $row //= $db->select( $class->table, '*',
            { source_kind => $a{source_kind}, source_id => $a{source_id} } )->expand->hash
            // croak "metering event $a{source_kind}/$a{source_id} was neither inserted nor found";
        $tx->commit if $tx;
        return $class->new( $row->%* );
    }

    # The in-effect registry entitlement of tenant $holder_tenant_id whose
    # version grants resource $resource_name, or undef. With several, those
    # whose version carries $meter_key first, then the earliest in effect, then
    # by id.
    sub entitlement_for ( $class, $db, $holder_tenant_id, $resource_name, $meter_key = undef ) {
        $db = $db->db if $db isa Registry::DAO;
        my $in_effect = Registry::DAO::Entitlement->in_effect_sql( 'e', q{tstzrange(now(), now(), '[]')} );
        my $row = $db->query( <<~"SQL", $holder_tenant_id, $resource_name, $meter_key )->expand->hash;
            SELECT e.* FROM registry.entitlements e
              JOIN registry.offer_versions v ON v.id = e.offer_version_id
              JOIN registry.resources r      ON r.id = v.resource_id
                  OR r.id IN (SELECT s.resource_id FROM registry.offer_version_resources s
                               WHERE s.offer_version_id = v.id)
             WHERE e.holder_tenant_id = ? AND r.name = ? AND $in_effect
             ORDER BY EXISTS (SELECT 1 FROM registry.offer_version_meters m
                               WHERE m.offer_version_id = v.id AND m.meter_key = ?) DESC,
                      lower(e.in_effect), e.id
             LIMIT 1
            SQL
        return $row ? Registry::DAO::Entitlement->new( $row->%* ) : undef;
    }
}

1;

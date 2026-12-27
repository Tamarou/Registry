#!/usr/bin/env perl
# ABOUTME: What is a tenant's own is kept in its own schema, so that it can move to an install of its own (ADR 009).
# ABOUTME: Lists the places in registry that name a tenant, and the columns of registry.tenants. The lists may only get shorter.
use 5.42.0;
use warnings;
use lib qw(lib t/lib);

use Mojo::File qw(path);
use Test::More;
use Test::Registry::DB;

my $ADR = 'docs/decisions/009-a-tenant-can-leave.md';

# Every one of these is in the table of the ADR, by its name.
my @NAMING_A_TENANT = qw(
    entitlements.holder_tenant_id
    metering_events.holder_tenant_id
    oauth_authorization_codes.tenant_id
    oauth_tokens.tenant_id
    subscription_events.tenant_id
    tenant_brands.tenant_id
    tenant_domains.tenant_id
    tenant_profiles.tenant_id
    tenant_users.tenant_id
    waitlist_entries.tenant_id
    webhook_events.tenant_id
);
my @OF_TENANTS = qw(
    canonical_domain
    created_at
    created_from_ip
    id
    magic_link_expiry_hours
    message_reach
    name
    slug
    stripe_charges_enabled
    stripe_connect_account_id
    stripe_customer_id
    stripe_details_submitted
);

my $test_db = Test::Registry::DB->new;
my $db      = $test_db->db->db;

my sub naming_a_tenant () {
    return $db->query( <<~'SQL' )->arrays->flatten->to_array;
        SELECT c.relname || '.' || a.attname
          FROM pg_class c
          JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
         WHERE c.relnamespace = 'registry'::regnamespace AND c.relkind IN ('r', 'p')
           AND ( a.attname IN ('tenant_id', 'holder_tenant_id')
                 OR EXISTS (SELECT 1 FROM pg_constraint k
                             WHERE k.conrelid = c.oid AND k.contype = 'f' AND k.confrelid = 'registry.tenants'::regclass AND a.attnum = ANY (k.conkey)) )
        SQL
}
my sub of_tenants () {
    return $db->query(q{SELECT attname FROM pg_attribute WHERE attrelid = 'registry.tenants'::regclass AND attnum > 0 AND NOT attisdropped})->arrays->flatten->to_array;
}

# What is wrong with what there is, against its list.
my sub faults ( $where, $there, $listed ) {
    my ( %is_there, %is_listed );
    @is_there{@$there}   = ();
    @is_listed{@$listed} = ();
    return (
        ( map {"$where$_ is new and shared: what is a tenant's own goes into its own schema, see ADR 009 ($ADR)"} sort grep { !exists $is_listed{$_} } @$there ),
        ( map {"$where$_ is gone: take it off the list here, and out of the table in ADR 009 ($ADR)"} sort grep { !exists $is_there{$_} } @$listed ),
    );
}
my sub all_faults () {
    return [ faults( 'registry.', naming_a_tenant(), \@NAMING_A_TENANT ), faults( 'registry.tenants.', of_tenants(), \@OF_TENANTS ) ];
}

subtest 'no new shared place names a tenant' => sub {
    is_deeply all_faults(), [], 'the places are those of the lists';

    my %change = (
        'CREATE TABLE registry.made (tenant_id uuid)'                              => qr/\Aregistry\.made\.tenant_id is new and shared: .*ADR 009/,
        'CREATE TABLE registry.made (holder_tenant_id uuid)'                       => qr/\Aregistry\.made\.holder_tenant_id is new/,
        'CREATE TABLE registry.made (whose uuid REFERENCES registry.tenants (id))' => qr/\Aregistry\.made\.whose is new/,
        'ALTER TABLE registry.tenants ADD COLUMN made text'                        => qr/\Aregistry\.tenants\.made is new and shared: .*ADR 009/,
        'ALTER TABLE registry.tenants DROP COLUMN message_reach'                   => qr/\Aregistry\.tenants\.message_reach is gone: .*ADR 009/,
        'DROP TABLE registry.tenant_brands'                                        => qr/\Aregistry\.tenant_brands\.tenant_id is gone/,
    );
    for my $sql ( sort keys %change ) {
        my $tx = $db->begin;
        $db->query($sql);
        my $faults = all_faults();
        undef $tx;
        is scalar @$faults, 1, "$sql: one fault";
        like $faults->[0], $change{$sql}, 'which says where and why';
    }
};

subtest 'the table in the ADR names each' => sub {
    my ($table) = path($ADR)->slurp('UTF-8') =~ /^## What is in the wrong place today\n(.*?)^## /ms;
    ok $table =~ /`registry\.\Q$_\E`/, "the table $_" for map {s/\..*//r} @NAMING_A_TENANT;
    ok $table =~ /`\Q$_\E`/, "the column $_ of registry.tenants" for @OF_TENANTS;

    my %is_known = map { $_ => 1 } 'tenants', map {s/\..*//r} @NAMING_A_TENANT;
    is_deeply [ grep { !$is_known{$_} } $table =~ /`registry\.(\w+)`/g ], [], 'and no table that is not on the list';
};

done_testing;

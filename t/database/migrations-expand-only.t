#!/usr/bin/env perl
# ABOUTME: A migration new on this branch only expands the schema, so the release still serving keeps working while it deploys.
# ABOUTME: A contracting one names, in a "-- contract: <change>" line, the expand change it follows, which must already be on main.
use 5.42.0;
use lib qw(lib t/lib);
use Test::More;

# Render boots the new release and runs `sqitch deploy` while the old one still serves, and a refused boot
# leaves the old one serving against the new schema for good. So a release may only add (expand); removing
# or reshaping what old code uses (contract) ships in a later PR, once main already holds the expand change
# and no released code reads the old shape. See "Expand, then contract" in CONTRIBUTING.md.

# The statements old code can trip over: what it reads disappears, changes name or type, or its inserts
# start failing. Dropping a constraint, index or trigger, or replacing a function body, is not among them
# (review owns a function whose meaning changes under the same signature).
sub contractions ($sql) {
    $sql =~ s/--[^\n]*//g;
    $sql =~ s{/\*.*?\*/}{}gs;
    # A temporary table the migration makes for itself is its own to drop.
    my %temp = map { lc $_ => 1 } $sql =~ /\bCREATE\s+TEMP(?:ORARY)?\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)/gi;
    my @found;
    while ( $sql =~ /\b(DROP\s+(TABLE|COLUMN|FUNCTION|VIEW|TYPE|SCHEMA|SEQUENCE))\s+(?:IF\s+EXISTS\s+)?([\w.]+)/gi ) {
        push @found, uc $1 unless uc $2 eq 'TABLE' && $temp{ lc $3 };
    }
    # The statement, not the word: a RAISE telling an operator to rename a row is no rename.
    push @found, 'RENAME' if $sql =~ /\bRENAME\s+(?:TO\b|(?:COLUMN\s+)?\S+\s+TO\b)/i;
    push @found, 'ALTER COLUMN TYPE' if $sql =~ /\bALTER\s+COLUMN\s+\S+\s+(?:SET\s+DATA\s+)?TYPE\b/i;
    while ( $sql =~ /\bALTER\s+COLUMN\s+(\S+)\s+SET\s+NOT\s+NULL\b/gi ) {
        my $col = quotemeta $1;
        push @found, "SET NOT NULL on $1 with no default"
          unless $sql =~ /\bALTER\s+COLUMN\s+$col\s+SET\s+DEFAULT\b/i;
    }
    for my $add ( $sql =~ /\bADD\s+COLUMN\b([^,;]*)/gi ) {
        push @found, 'ADD COLUMN NOT NULL with no default' if $add =~ /\bNOT\s+NULL\b/i && $add !~ /\bDEFAULT\b/i;
    }
    return @found;
}

subtest 'the scanner' => sub {
    is_deeply [ contractions('ALTER TABLE t ADD COLUMN c text; CREATE INDEX i ON t (c);') ], [], 'adding is expanding';
    is_deeply [ contractions(q{ALTER TABLE t ADD COLUMN c text NOT NULL DEFAULT 'x'}) ], [], 'a NOT NULL column with a default';
    is_deeply [ contractions(q{ALTER TABLE t ALTER COLUMN c SET DEFAULT 'x'; ALTER TABLE t ALTER COLUMN c SET NOT NULL}) ], [],
      'NOT NULL on a column given a default';
    is_deeply [ contractions('ALTER TABLE t DROP CONSTRAINT k; DROP TRIGGER g ON t; DROP INDEX i') ], [],
      'dropping a constraint, trigger or index';
    is_deeply [ contractions("-- we used to DROP TABLE here\nSELECT 1") ], [], 'a comment is not a statement';
    is_deeply [ contractions('CREATE TEMP TABLE scratch (id int); DROP TABLE scratch') ], [], 'a temporary table of its own';
    is_deeply [ contractions(q{RAISE EXCEPTION 'two rows named %; rename all but one and deploy again'}) ], [],
      'the word rename in a message';
    is_deeply [ contractions('ALTER TABLE t RENAME TO u') ], ['RENAME'], 'renaming a table';
    is_deeply [ contractions('DROP TABLE t') ],                       ['DROP TABLE'],        'DROP TABLE';
    is_deeply [ contractions('ALTER TABLE t DROP COLUMN c') ],        ['DROP COLUMN'],       'DROP COLUMN';
    is_deeply [ contractions('DROP FUNCTION f(int)') ],               ['DROP FUNCTION'],     'DROP FUNCTION';
    is_deeply [ contractions('ALTER TABLE t RENAME COLUMN a TO b') ], ['RENAME'],            'RENAME';
    is_deeply [ contractions('ALTER TABLE t ALTER COLUMN c TYPE int') ], ['ALTER COLUMN TYPE'], 'a type change';
    is_deeply [ contractions('ALTER TABLE t ALTER COLUMN c SET NOT NULL') ], ['SET NOT NULL on c with no default'],
      'NOT NULL with no default';
    is_deeply [ contractions('ALTER TABLE t ADD COLUMN c text NOT NULL') ], ['ADD COLUMN NOT NULL with no default'],
      'a NOT NULL column with no default';
};

# Main's migrations, from its tree: CI fetches main for this (the checkout is shallow).
my @on_main = `git ls-tree --name-only origin/main sql/deploy/ 2>&1`;
is $?, 0, 'origin/main is there to compare with (git fetch origin main)' or BAIL_OUT "@on_main";
my %on_main = map { chomp; s{^sql/deploy/}{}r => 1 } @on_main;

for my $file ( sort glob 'sql/deploy/*.sql' ) {
    my $name = $file =~ s{^sql/deploy/}{}r;
    next if $on_main{$name};
    my $sql   = do { local ( @ARGV, $/ ) = $file; <> };
    my @found = contractions($sql);
    my ($expand) = $sql =~ /^--\s*contract:\s*(\S+)/m;
    if ( !@found ) {
        ok !defined $expand, "$name expands" or diag 'it says "-- contract:" but contracts nothing';
    }
    elsif ( !defined $expand ) {
        fail "$name contracts (@found) in the PR that may also expand";
        diag 'ship it in a later PR with a "-- contract: <expand change>" line naming the change it follows';
    }
    else {
        ok $on_main{"$expand.sql"}, "$name contracts after $expand, which main already holds"
          or diag "$expand is not on main yet: the release still serving may need the old shape";
    }
}

done_testing;

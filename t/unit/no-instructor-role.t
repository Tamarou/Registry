#!/usr/bin/env perl
# ABOUTME: Guards that no role check in lib/ or templates/ names the phantom instructor role: a teacher is staff (ADR 008).
# ABOUTME: And that every regex tested against a role is anchored at both ends, so superstaff or staffing is not staff.
use 5.42.0;
use warnings;
use Test::More;
use Mojo::File qw( path );

my @files = map { path($_)->list_tree->grep(qr/\.(?:pm|ep)\z/)->each } qw( lib templates );

# A role check: a regex matched against a role ($user->{role}, $role, ...{role}), or a role list
# handed to has_role, require_role or a guard. Captures the regex literal where there is one.
my $ROLE_REGEX = qr{\brole\b\}?\s*\)?\s*[=!]~\s*m?(/(?:[^/\\\n]|\\.)*/[a-z]*)};
my $ROLE_LIST  = qr{\b(?:has_role|require_role)\b[^\n]*};

my ( @named, %regex );
for my $file (@files) {
    my $rel = $file->to_rel('.')->to_string;
    my $n   = 0;
    for my $line ( split /\n/, $file->slurp ) {
        $n++;
        $regex{"$rel:$n"} = $1 if $line =~ $ROLE_REGEX;
        # The role as a value: a quoted literal or one branch of an alternation. Prose such as
        # "Add instructors" names people, not a role, and is left alone.
        push @named, "$rel:$n"
            if $line =~ /(?:['"]instructor['"]|\|\s*instructor\b|\binstructor\s*\|)/
            || ( $line =~ $ROLE_LIST && $line =~ /\binstructor\b/ );
    }
}

subtest 'no role check names instructor' => sub {
    is_deeply \@named, [], 'no role literal or role alternation names instructor'
        or diag explain \@named;
};

subtest 'role checks are anchored' => sub {
    ok scalar keys %regex, 'the scan finds role regexes, so this subtest is not vacuous';
    for my $where ( sort keys %regex ) {
        my $re = eval "qr$regex{$where}" or do { fail "$where: $regex{$where} compiles"; next };
        unlike $_, $re, "$where does not admit '$_'"
            for 'superstaff', 'staffing', 'administrator', "staff\n", 'instructor';
    }
};

done_testing;

# ABOUTME: What an app may be allowed to do through the Claude connector: the names of the scopes, who may be given them,
# ABOUTME: and the sentences with which the consent page tells a person of them.
use 5.42.0;
use warnings;

package Registry::MCP::Scopes;

use List::Util qw(any uniq);

my $FIGURES = 'registry:read';     # the ten tools of counts and figures
my $PAGES   = 'registry:pages';    # list_workflows and read_page
my $WRITE   = 'registry:write';    # making changes, which an admin chooses

# Every scope there is, in order.
sub all ($class) { return $PAGES, $FIGURES, $WRITE }

# The scopes that an app asks for with the OAuth parameter scope, names with spaces between, as a list. It is undef when
# one is unknown, and that of figures when there is none.
sub asked ( $class, $parameter ) {
    my @names = uniq grep { length } split / /, $parameter // '';
    my %known = map { $_ => 1 } $class->all;
    return undef if any { !$known{$_} } @names;
    return @names ? \@names : [$FIGURES];
}

# Those of @$asked that $who, { role, write }, may be given: the two of reading for an admin or a member of the staff, and
# that of making changes for an admin who chose it, which is what write says. Making changes brings pages with it, also when
# it is not given, and pages bring figures. An app that was refused a page or a change may ask for that scope alone, and would
# lose its other tools.
sub granted ( $class, $asked, $who ) {
    return [] unless ( $who->{role} // '' ) =~ /\A(?:admin|staff)\z/;
    my %is_given = map { $_ => 1 } @$asked;
    $is_given{$PAGES}   ||= $is_given{$WRITE};
    $is_given{$FIGURES} ||= $is_given{$PAGES};
    delete $is_given{$WRITE} unless $who->{write} && $who->{role} eq 'admin';
    return [ grep { $is_given{$_} } $class->all ];
}

# What each of @$scopes lets an app read, in sentences, for a person who may see the tenant's finances or may not.
sub words ( $class, $scopes, $finances ) {
    my %has = map { $_ => 1 } @$scopes;
    return (
        $has{$FIGURES} ? (
            'Read your programs, classes, sessions and schedule',
            'Read enrolment and booking counts, capacity and waitlists',
            $finances ? 'Read your revenue, refunds, money owed and prices' : (),
        ) : (),
        $has{$PAGES}
            ? "Read the pages you can open here, with the names and email addresses of the staff and admins listed there. Children's and families' details are left out."
            : (),
    );
}

# Whether a connection with @$scopes reads pages.
sub has_pages ( $class, $scopes ) { return any { $_ eq $PAGES } @$scopes }

# Whether one makes changes.
sub has_write ( $class, $scopes ) { return any { $_ eq $WRITE } @$scopes }

1;

# ABOUTME: Reads the text of a page in a process of its own, which is stopped when it takes too long, so that the server never waits.
# ABOUTME: Two texts are read at a time, one for each tenant, and the line behind them is short.
use 5.42.0;

package Registry::PageReader;

use Carp       qw(croak);
use List::Util qw(any first);
use Mojo::IOLoop;
use Mojo::IOLoop::Subprocess;
use Mojo::Promise;
use POSIX       qw(SIGVTALRM nice);
use Time::HiRes qw(ITIMER_VIRTUAL setitimer);
use Registry::PageFormat;
use Registry::PageFormat::Hints;
use Registry::Theme;

# How many seconds one text may take: of the processor, and by the clock.
my $PROCESSOR_TIME = 0.5;
my $CLOCK_TIME     = 5;

# How far behind the server its reading processes stand when both want the processor.
my $BEHIND = 5;

# How many calls are read at one time, and how many may wait: of one tenant, and of all.
my $MOST_READ      = 2;
my $MOST_OF_TENANT = 3;
my $MOST_WAITING   = 20;

# These are about the whole page, so they have no line.
my %TOO_SLOW = ( code => 'too_slow', message => 'This page takes too long to read. Make it shorter, or take out some `*` and `>` marks.' );
my %BUSY     = ( code => 'busy',     message => 'We are busy just now. Nothing is saved. Try again in a moment.' );

my %is_read;    # the tenants whose calls are being read
my @waiting;    # the calls in line, first come first: { tenant, texts, wants_tree, promise }

my sub is_text ($given) { return defined $given && !ref $given }

# What the caller gave as { theme, name, source }, or death for a fault of the caller. The version is loaded here, before
# there is a process, so that no process has to.
my sub texts_of ( $texts, %where ) {
    croak 'read_p takes a list of texts' if ref $texts ne 'ARRAY';
    my @takes = qw(name source version);
    return map {
        my $text = $_;
        croak 'A text must be a hash' if ref $text ne 'HASH';
        for my $key (@takes) { croak "A text needs its $key" if !is_text( $text->{$key} ) }
        for my $key ( sort keys %$text ) {
            croak "A text cannot hold $key: it takes @takes" if !any { $_ eq $key } @takes;
        }
        my $theme = Registry::Theme->version( $text->{version}, %where );
        croak "Version $text->{version} of the theme has no page called $text->{name}" if !$theme->contract( $text->{name} );
        my $too_long = Registry::PageFormat->too_long( $text->{source} );
        { theme => $theme, name => $text->{name}, too_long => $too_long, source => $too_long ? undef : __PACKAGE__->with_lf( $text->{source} ) };
    } @$texts;
}

# A promise of the answer to one text, read in a process of its own. One that is too long needs none.
my sub answer_p ( $text, $wants_tree ) {
    return Mojo::Promise->resolve( { errors => [ $text->{too_long} ] } ) if $text->{too_long};
    my ( $theme, $name, $source ) = @$text{qw(theme name source)};
    my $promise = Mojo::Promise->new;
    my $process = Mojo::IOLoop::Subprocess->new;
    my ( $clock, $is_late );
    $process->on( spawn => sub ($spawned) {
        $clock = Mojo::IOLoop->timer( $CLOCK_TIME => sub { $is_late = 1; kill KILL => $spawned->pid } );
    } );

    # Not run_p, because $? tells how the process ended only while the second of these runs.
    $process->run(
        sub ($) {

            # The signal's own action stops the process in the middle of CommonMark too, where a handler would wait.
            local $SIG{VTALRM} = 'DEFAULT';
            setitimer( ITIMER_VIRTUAL, $PROCESSOR_TIME );

            # The clock is the server's. Should the server end first, the process still does not outlive it for long,
            # because it holds the server's port and the connections of its visitors.
            local $SIG{ALRM} = 'DEFAULT';
            alarm( $CLOCK_TIME + 1 );
            # Whoever sends one text after another keeps two processes busy, and the server goes before them.
            nice($BEHIND);
            my ( $errors, $page ) = $theme->read_source( $name, $source );
            my $records = $page && Registry::Theme->records_named($page);

            # The text is read. What it takes to send a tree back must not refuse a page that can be saved.
            setitimer( ITIMER_VIRTUAL, 0 );
            my $hints = $page && Registry::PageFormat::Hints->of( $page->{document}, $source );
            return { errors => $errors, $records && @$records ? ( records => $records ) : (), $hints && @$hints ? ( hints => $hints ) : (), $page && $wants_tree ? ( tree => $page->{document}->tree ) : () };
        },
        sub ( $, $failure, $answer = undef ) {
            my $signal = $? & 127;
            return $promise->reject("The page $name was not read: no process could start. $failure") if !defined $clock;
            Mojo::IOLoop->remove($clock);

            # An answer that came just before the process was stopped still counts.
            return $promise->resolve($answer) if !$failure && $answer;
            return $promise->resolve( { errors => [ {%TOO_SLOW} ] } ) if $is_late || $signal == SIGVTALRM;

            # What it died of may quote the page, so it is not told.
            return $promise->reject( "The page $name was not read: its process " . ( $signal ? "was ended by signal $signal" : 'died of an error' ) );
        },
    );
    return $promise;
}

# A promise of the answers to these texts, read one after another. The first that fails is the last.
my sub answers_p ( $texts, $wants_tree ) {
    my @answers;
    my $reading = Mojo::Promise->resolve;
    for my $text (@$texts) {
        $reading = $reading->then( sub { return answer_p( $text, $wants_tree ) } )->then( sub ($answer) { push @answers, $answer } );
    }
    return $reading->then( sub { return \@answers } );
}

# Starts the calls in line that have a place: the first whose tenant is not being read, until there is none or no place.
my sub start_waiting () {
    my $start_more = __SUB__;
    while ( keys %is_read < $MOST_READ ) {
        my $next = first { !$is_read{ $waiting[$_]{tenant} } } keys @waiting;
        return if !defined $next;
        my ($call) = splice @waiting, $next, 1;
        my ( $tenant, $promise ) = @$call{qw(tenant promise)};
        $is_read{$tenant} = 1;

        # However it ends, the place is free before the caller hears of it.
        my $ends = sub ($how) {
            return sub ($result) {
                delete $is_read{$tenant};
                $start_more->();
                $promise->$how($result);
                return;
            };
        };
        answers_p( @$call{qw(texts wants_tree)} )->then( $ends->('resolve'), $ends->('reject') );
    }
    return;
}

# with_lf($text) -> the text with one kind of line end. A browser sends another than the one a page is stored with.
sub with_lf ( $class, $text ) { return $text =~ s/\r\n?/\n/gr }

# read_p( [ { version, name, source }, ... ], { tenant => $slug, tree => $wants_tree, %where } ) -> a promise of [ { errors => \@errors }, ... ],
# in the order of the texts, which are characters. An answer without errors has records too, what records_named of
# Registry::Theme gives, when the page names any: so nobody has to read the text again. It has hints when
# there are any (Registry::PageFormat::Hints). With tree it has the page's tree
# too, of which page_of of Registry::Theme makes the page. The errors are what read_source of Registry::Theme gives, or the one
# that a text takes too long, or for every text the one that too many wait. %where is what Registry::Theme->version takes.
# The promise is rejected for a fault of the caller, and when a process dies; that never tells what is in a text.
sub read_p ( $class, $texts, $for ) {
    my ( $tenant, $wants_tree, @texts );
    my $is_right = eval {
        my %where = %{ $for // {} };
        ( $tenant, $wants_tree ) = delete @where{qw(tenant tree)};
        croak 'read_p needs the tenant whose texts these are' if !is_text($tenant) || $tenant eq '';
        @texts = texts_of( $texts, %where );
        1;
    };
    return Mojo::Promise->reject($@) if !$is_right;
    return Mojo::Promise->resolve( [] ) if !@texts;

    my $must_wait = $is_read{$tenant} || keys %is_read >= $MOST_READ;
    return Mojo::Promise->resolve( [ map { { errors => [ {%BUSY} ] } } @texts ] )
        if $must_wait && ( @waiting >= $MOST_WAITING || $MOST_OF_TENANT <= grep { $_->{tenant} eq $tenant } @waiting );

    push @waiting, { tenant => $tenant, texts => \@texts, wants_tree => $wants_tree, promise => my $promise = Mojo::Promise->new };
    start_waiting();
    return $promise;
}

1;

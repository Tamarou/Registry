#!/usr/bin/env perl
# ABOUTME: Registry::PageReader reads a text in a process of its own, stops one that takes too long, and keeps a short line.
# ABOUTME: Also Registry::Theme->source, the text of a shipped page. The slow texts are slow because of a theme made here.
use 5.42.0;
use utf8;
use lib qw(lib t/lib);

use CommonMark;
use Fcntl      qw(O_APPEND O_CREAT O_WRONLY);
use List::Util qw(max);
use Mojo::File qw(path tempdir);
use Mojo::IOLoop;
use Mojo::Promise;
use Mojo::Util qw(encode steady_time);
use Mojolicious::Lite ();
use POSIX      qw(WNOHANG);
use Test::Mojo;
use Test::More;
use Test::Registry::CpuTime qw(cpu_time least_cpu_time);
use Test::Registry::DB;
use Test::Registry::MadeTheme qw(make_theme);
use Test::Registry::ReadingChild qw(children reading_child);
use Mojo::ByteStream;
use Mojo::JSON;
use Registry::PageHtml;
use Registry::PageReader;
use Registry::Theme;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw( output failure_output todo_output );

my $LIMIT      = 0.5;        # seconds of processor time that a reading may use
my $MOST_CHARS = 102_400;    # characters that a page may hold

# A theme with a page that takes any text, and one whose contract has so many values that a page is slow which names a
# hundred it does not have: for each, the nearest of them all is looked for. That takes six times the limit.
my %THEME = make_theme(
    { 'pages/made/page.md' => "# Made\n", 'pages/made/slow.md' => "# Slow\n" },
    contracts => q[{
        'made/page' => { title => 'Made', layout => 'app' },
        'made/slow' => { title => 'Slow', layout => 'app', values => [ map {"some.name$_"} 1 .. 20_000 ] },
    }],
);
my $theme = Registry::Theme->version( 1, %THEME );
my $SLOW  = "Secret words\n" . join '', map {"{{some.nbme$_}}\n"} 1 .. 110;
my $GOOD  = "# Classes\n\nCome and see.\n";
my $WRONG = "# Classes\n\n{{no.such}}\n\n<b>bold</b>\n";

my sub text ( $source, $name = 'made/page' ) { return { version => 1, name => $name, source => $source } }
my sub slow () { return text( $SLOW, 'made/slow' ) }
my sub read_p ( $texts, $tenant = 'clayhouse' ) { return Registry::PageReader->read_p( $texts, { tenant => $tenant, %THEME } ) }
my sub errors_here ($text) { return ( $theme->read_source( @$text{qw(name source)} ) )[0] }

# What a promise gives, or { death }. A reading that never ends fails the test, and does not hang it.
my sub outcome ($promise) {
    my $result;
    my $clock = Mojo::IOLoop->timer( 60 => sub { $result //= { death => 'nothing came of it' }; Mojo::IOLoop->stop } );
    $promise->then( sub ($given) { $result //= $given }, sub ($death) { $result //= { death => $death } } )->finally( sub { Mojo::IOLoop->stop } );
    Mojo::IOLoop->start if !$result;
    Mojo::IOLoop->remove($clock);
    return $result;
}
my sub codes ($answers) { return ref $answers eq 'ARRAY' ? [ map { [ map { $_->{code} } @{ $_->{errors} } ] } @$answers ] : $answers }

# Runs $code while each process notes when it starts and ends to parse its text, and is at least $seconds between them.
# Returns those notes in their order: [ start or end, the process, the text's first line ].
my $notes = tempdir;
my $noted = 0;
my sub noting ( $code, $seconds = 0.15 ) {
    my $file  = $notes->child( ++$noted );
    my $parse = CommonMark->can('parse_document');
    my $note  = sub ( $what, $source ) {
        my ($first) = split /\n/, $source;
        sysopen my $handle, "$file", O_WRONLY | O_APPEND | O_CREAT or die "$file: $!";
        syswrite $handle, encode( 'UTF-8', "$what $$ $first\n" );
        return;
    };
    no warnings 'redefine';
    local *CommonMark::parse_document = sub ( $class, $source, @more ) {
        $note->( start => $source );
        my $document = $class->$parse( $source, @more );
        select undef, undef, undef, $seconds;
        $note->( end => $source );
        return $document;
    };
    $code->();
    return map { [ split / /, $_, 3 ] } split /\n/, -f $file ? $file->slurp('UTF-8') : '';
}

# The most processes that were reading at one time, by these notes.
my sub most_at_once (@notes) {
    my ( $now, $most ) = ( 0, 0 );
    for my $note (@notes) { $now += $note->[0] eq 'start' ? 1 : -1; $most = max $most, $now }
    return $most;
}
my sub started (@notes) { return map { $_->[2] } grep { $_->[0] eq 'start' } @notes }
my sub pids (@notes)    { return map { $_->[1] } grep { $_->[0] eq 'start' } @notes }

# After a case: its processes, and what is left. The test's database is started later, so there is no other child.
my @ended;
my sub note_end ( $what, @pids ) { push @ended, [ $what, scalar @pids, waitpid( -1, WNOHANG ), scalar grep { $_ && kill 0, $_ } @pids ]; return }

subtest 'a good page and one with errors' => sub {
    my @texts = map { text($_) } $GOOD, $WRONG;
    my $answers;
    my @notes = noting( sub { $answers = outcome( read_p( \@texts ) ) } );
    is_deeply $answers, [ map { { errors => errors_here($_) } } @texts ], 'the answers are those of read_source, in order';
    is_deeply codes($answers), [ [], [qw(unknown_value html)] ], 'which are none, and two';
    my @pids = pids(@notes);
    is scalar( grep { $_ != $$ } @pids ), 2, 'neither was read in this process';
    isnt $pids[0], $pids[1], 'and each in one of its own';
    is most_at_once(@notes), 1, 'one after the other';
    note_end( 'a good end', @pids );

    my $from = steady_time();
    Mojo::IOLoop->start;    # until it has nothing to wait for
    cmp_ok steady_time() - $from, '<', 3, 'the timer that would kill is gone with the process';

    is_deeply outcome( read_p( [] ) ), [], 'no text, no answer';
};

subtest 'the tree of a page comes back when it is asked for' => sub {
    my $shipped = Registry::Theme->version( Registry::Theme->newest );
    my ($guide) = path('docs/guides/editing-pages.md')->slurp('UTF-8') =~ /^````markdown\n(.*?)^````$/ms;
    my %source  = ( ( map { $_ => $shipped->source($_) } $shipped->page_names->@* ), 'tenant-storefront/program-listing' => <<~"PAGE" );
        # {{tenant.name}} *&* `co` ☕

        3. a [link](/x "T"), **bold** <mailto:a\@b.test>
        4. two\\
           lines

        - tight
        - > quoted

        ---

        ~~~
        \x{1f600} </script>
        ~~~

        $guide
        PAGE
    my %seen = ( values => { 'tenant.name' => 'Ann & Co', 'location.heading' => 'New', 'offer.outcome' => 'Done' }, lists => { time_zones => [ { value => 'x', label => 'X' } ] },
        form => sub ($) { return { action => '/sent' } }, component => sub ( $node, @more ) { return Mojo::ByteStream->new( Mojo::Util::xml_escape( Mojo::JSON::encode_json( [ $node, map { $_ // 'undef' } @more ] ) ) ) } );
    for my $name ( sort keys %source ) {
        my $text = { version => $shipped->number, name => $name, source => $source{$name} };
        my ( $errors, $here ) = $shipped->read_source( $name, $source{$name} );
        is_deeply $errors, [], "$name has no mistake";
        my $answer = outcome( Registry::PageReader->read_p( [$text], { tenant => 'clayhouse', tree => 1 } ) )->[0];
        my $page   = $shipped->page_of( $name, $answer->{tree} );
        is_deeply [ sort keys %$page ], [ sort keys %$here ], '... and what comes back is a page';
        is $page->{contract}, $here->{contract}, '... with the contract of the theme';
        is_deeply [ map { Registry::PageHtml->render( $_->{document}, \%seen ) } $page ], [ map { Registry::PageHtml->render( $_->{document}, \%seen ) } $here ],
            '... which is written as one that was read here';
        is_deeply [ $page->{document}->errors->@* ], [], '... and has no mistake';
    }
    is_deeply outcome( Registry::PageReader->read_p( [ text($WRONG) ], { tenant => 'clayhouse', tree => 1, %THEME } ) ), [ { errors => errors_here( text($WRONG) ) } ], 'a page with mistakes has no tree';
    is_deeply outcome( read_p( [ text($GOOD) ] ) ), [ { errors => [] } ], 'and nobody gets one who did not ask';
    like( ( eval { $theme->page_of( 'no/page', {} ); 1 } ? '' : $@ ), qr/no page called no\/page/, 'a page that the theme does not have is a fault' );
};

subtest 'sending the tree back takes nothing from the time to read' => sub {
    # Longer than the limit of the processor, and no more than that: the clock runs on meanwhile, and a busy machine is slow.
    no warnings 'redefine';
    my $encode = Mojo::JSON->can('encode_json');
    local *Mojo::JSON::encode_json = sub ($given) { my $until = ( times )[0] + 1.2 * $LIMIT; 1 while ( times )[0] < $until; return $encode->($given) };
    is_deeply codes( outcome( Registry::PageReader->read_p( [ text($GOOD) ], { tenant => 'clayhouse', tree => 1, %THEME } ) ) ), [ [] ], 'a page that can be saved can be sent';
};

subtest 'a fault of the caller' => sub {
    my $good = text($GOOD);
    my %is   = ( tenant => 'clayhouse', %THEME );
    my @case = (
        [ 'no such page',      [ { %$good, name => 'no/page' } ], \%is, qr/no\/page/ ],
        [ 'no such version',   [ { %$good, version => 7 } ],      \%is, qr/no version 7/ ],
        [ 'a key too many',    [ { %$good, nmae => 'x' } ],       \%is, qr/nmae/ ],
        ( map { my $key = $_; [ "no $key", [ { %$good{ grep { $_ ne $key } keys %$good } } ], \%is, qr/$key/ ] } sort keys %$good ),
        [ 'an undefined text', [ { %$good, source => undef } ],   \%is, qr/source/ ],
        [ 'a second text',     [ $good, { %$good, name => 'no/page' } ], \%is, qr/no\/page/ ],
        [ 'a text by itself',  $good,   \%is,   qr/list/ ],
        [ 'no hash',           [$GOOD], \%is,   qr/hash/ ],
        [ 'no tenant',         [$good], {%THEME}, qr/tenant/ ],
        [ 'an empty tenant',   [$good], { %is, tenant => '' }, qr/tenant/ ],
        [ 'a word unknown',    [$good], { %is, rot => 'x' }, qr/rot/ ],
        [ 'no words',          [$good], undef, qr/tenant/ ],
    );
    my @notes = noting( sub {
        for my $case (@case) {
            my ( $what, $texts, $for, $says ) = @$case;
            my $result = outcome( Registry::PageReader->read_p( $texts, $for ) );
            like ref $result eq 'HASH' ? $result->{death} : 'no death', $says, "$what: the promise is rejected";
            unlike ref $result eq 'HASH' ? $result->{death} : '', qr/Come and see/, "$what: without the text";
        }
    } );
    is_deeply \@notes, [], 'and nothing was forked';
};

subtest 'a page that is too slow is stopped' => sub {
    cmp_ok cpu_time( sub { errors_here( slow() ) } ), '>', $LIMIT, 'here, where nothing stops it, the text takes longer than the limit';

    my ( $answers, $used );
    my @notes = noting( sub {
        my $before = ( times )[2];
        cmp_ok least_cpu_time( 0.25, sub { $answers = outcome( read_p( [ slow() ] ) ) } ), '<', 0.25, 'the server itself hardly works';
        $used = ( times )[2] - $before;
    }, 0 );
    is_deeply $answers,
        [ { errors => [ { code => 'too_slow', message => 'This page takes too long to read. Make it shorter, or take out some `*` and `>` marks.' } ] } ],
        'the one error is that it is too slow';
    my @pids = pids(@notes);
    cmp_ok $used / @pids, '<', 2 * $LIMIT, 'its process was stopped near the limit';
    cmp_ok $used / @pids, '>', $LIMIT / 2, 'and not long before';
    note_end( 'one too slow', @pids );
};

subtest 'a page after a slow one is still read' => sub {
    my $answers;
    my @notes = noting( sub { $answers = outcome( read_p( [ slow(), text($WRONG), text($GOOD) ] ) ) }, 0 );
    is_deeply codes($answers), [ ['too_slow'], [qw(unknown_value html)], [] ], 'each has its own answer';
    note_end( 'one after it', pids(@notes) );
};

# Reads a slow text, and sends its process this signal.
my sub read_and_send ($signal) {
    my $child   = reading_child();
    my $reading = read_p( [ slow() ] );
    my $pid;
    my $sent = $child->then( sub ($found) { $pid = $found; kill $signal => $pid } );
    my $result = outcome( Mojo::Promise->all_settled( $reading, $sent )->then( sub ( $read, $sent ) {
        return $read->{status} eq 'fulfilled' ? $read->{value}[0] : { death => $read->{reason}[0] };
    } ) );
    ok $pid, "SIG$signal was sent to the process that reads" or diag explain $result;
    kill KILL => $pid if $pid && grep { $_ == $pid } children();    # so a failing reader cannot leave a stopped one behind
    return ( $result, $pid );
}

subtest 'a process that hangs is stopped by the clock' => sub {
    my $from = steady_time();
    my ( $answers, $pid ) = read_and_send('STOP');
    my $took = steady_time() - $from;
    is_deeply codes($answers), [ ['too_slow'] ], 'it is too slow';
    cmp_ok $took, '>', 4,  'not before 4 seconds';
    cmp_ok $took, '<', 15, 'but after about 5';
    note_end( 'one that hung', $pid );
};

subtest 'a process that dies says so' => sub {
    my ( $result, $pid ) = read_and_send('KILL');
    is ref $result, 'HASH', 'the promise is rejected';
    like $result->{death}, qr/made\/slow.*signal 9/, 'and says which page, and how the process ended';
    unlike $result->{death}, qr/Secret|nbme/, 'with nothing of its text';
    note_end( 'one that died', $pid );

    no warnings 'redefine';
    local *CommonMark::parse_document = sub (@) { die "cannot read Secret words\n" };
    $result = outcome( read_p( [ text("Secret words\n") ] ) );
    is ref $result, 'HASH', 'one that dies of an error is rejected too';
    like $result->{death}, qr/made\/page.*error/, 'and says so';
    unlike $result->{death}, qr/Secret/, 'with nothing of its text';
};

subtest 'no process is left' => sub {
    is_deeply \@ended, [
        [ 'a good end',    2, -1, 0 ],
        [ 'one too slow',  $ended[1][1], -1, 0 ],    # read again when the machine is slow
        [ 'one after it',  3, -1, 0 ],
        [ 'one that hung', 1, -1, 0 ],
        [ 'one that died', 1, -1, 0 ],
    ], 'after each case: how many it had, no child to wait for, and none that is alive';
};

subtest 'an answer that is there in time counts, also when the server looks late' => sub {
    my $answers;
    noting( sub {
        my $child = reading_child();
        my $both   = Mojo::Promise->all( read_p( [ text($WRONG) ] ), $child->then( sub ($) { select undef, undef, undef, 5.5 } ) );
        $answers = outcome( $both->then( sub ( $read, $ ) { return $read->[0] } ) );
    } );
    is_deeply codes($answers), [ [qw(unknown_value html)] ], 'though the time by the clock is over';
};

subtest 'the server answers others meanwhile' => sub {
    my $app = Mojolicious::Lite->new;
    $app->log->level('fatal');
    $app->routes->get('/hello')->to( cb => sub ($c) { $c->render( text => 'hello' ) } );
    my $ua = Test::Mojo->new($app)->ua;

    my $is_read;
    my $reading = read_p( [ slow() ] )->finally( sub { $is_read = 1 } );
    my $asked   = reading_child()->then( sub ($) {
        my @answered;
        my $asking = Mojo::Promise->resolve;
        for ( 1 .. 10 ) {
            $asking = $asking->then( sub { $ua->get_p('/hello') } )->then( sub ($tx) { push @answered, $tx->res->body if !$is_read } );
        }
        return $asking->then( sub { return \@answered } );
    } );
    is_deeply outcome($asked), [ ('hello') x 10 ], 'ten requests, one after another, are answered while it is read';
    is_deeply codes( outcome($reading) ), [ ['too_slow'] ], 'and then the text has its answer';
};

subtest 'two at a time and one for each tenant' => sub {
    my @tenants = map {"tenant$_"} 1 .. 10;
    my @answers;
    my @notes = noting( sub { @answers = map { outcome($_) } map { read_p( [ text("$_\n") ], $_ ) } @tenants } );
    is_deeply [ map { codes($_) } @answers ], [ ( [ [] ] ) x 10 ], 'ten calls of ten tenants are all read';
    is_deeply [ sort( started(@notes) ) ], [ sort @tenants ], 'once each';
    is most_at_once(@notes), 2, 'two at a time and never more';

    @notes = noting( sub {
        my @calls = map { read_p( [ text("one $_\n"), text("one $_ more\n") ], 'one' ) } 1 .. 3;
        outcome($_) for @calls, read_p( [ text("other\n") ], 'other' );
    } );
    my @of_one = grep { $_->[2] =~ /\Aone/ } @notes;
    is most_at_once(@of_one), 1, 'three calls of one tenant run one at a time';
    is_deeply [ started(@of_one) ], [ map { ( "one $_", "one $_ more" ) } 1 .. 3 ], 'in their order, each with all its texts';
    is most_at_once(@notes), 2, 'and another tenant is read beside them';
};

subtest 'the line is short' => sub {
    my $BUSY = { errors => [ { code => 'busy', message => 'We are busy just now. Nothing is saved. Try again in a moment.' } ] };
    my $done = 0;
    my sub call ( $tenant, $many = 1 ) {
        return read_p( [ ( text($GOOD) ) x $many ], $tenant )->then( sub ($answers) { $done++ if !$answers->[0]{errors}->@*; return $answers } );
    }

    my @calls = map { call('one') } 1 .. 4;
    is_deeply outcome( call( 'one', 2 ) ), [ $BUSY, $BUSY ], 'the fifth call of a tenant is told so, once for each text';
    is $done, 0, 'at once';
    my $other = call('other');
    is_deeply [ map { codes( outcome($_) ) } @calls, $other ], [ ( [ [] ] ) x 5 ], 'the four are read, and so is that of another tenant';
    is_deeply codes( outcome( call('one') ) ), [ [] ], 'and the next, once the line is empty';

    $done  = 0;
    @calls = map { call("tenant$_") } 1 .. 22;
    is_deeply outcome( call('late') ), [$BUSY], 'so is the call after 20 waiting ones';
    is $done, 0, 'at once';
    is_deeply [ map { codes( outcome($_) ) } @calls ], [ ( [ [] ] ) x 22 ], 'the 22 are read';
    is_deeply codes( outcome( call('late') ) ), [ [] ], 'and the next, once the line is empty';
};

subtest 'a reading that dies gives its place back' => sub {
    my sub kill_each ($many) {
        my $before = [ children() ];
        my $killing = Mojo::Promise->resolve;
        for ( 1 .. $many ) {
            $killing = $killing->then( sub { reading_child($before) } )->then( sub ($pid) { push @$before, $pid; kill KILL => $pid } );
        }
        return $killing->then( sub { return 'all killed' } );
    }
    my sub is_dead ($result) { return ref $result eq 'HASH' && $result->{death} =~ /signal 9/ ? 1 : 0 }

    my $killed = kill_each(3);
    my @slow   = map { read_p( [ slow() ], 'one' ) } 1 .. 3;
    my $waits  = read_p( [ text($GOOD) ], 'one' );
    is outcome($killed), 'all killed', 'three of one tenant';
    is_deeply [ map { is_dead( outcome($_) ) } @slow ], [ 1, 1, 1 ], 'each says that it died';
    is_deeply codes( outcome($waits) ), [ [] ], 'the one that waited is read';
    is_deeply codes( outcome( read_p( [ text($GOOD) ], 'one' ) ) ), [ [] ], 'and a later one';

    my @tenants = map {"tenant$_"} 1 .. 5;
    $killed = kill_each(5);
    @slow   = map { read_p( [ slow() ], $_ ) } @tenants;
    my @waits = map { read_p( [ text($GOOD) ], $_ ) } @tenants;
    is outcome($killed), 'all killed', 'one of each of five tenants';
    is_deeply [ map { is_dead( outcome($_) ) } @slow ], [ (1) x 5 ], 'each says that it died';
    is_deeply [ map { codes( outcome($_) ) } @waits ], [ ( [ [] ] ) x 5 ], 'those that waited are read';
    is_deeply [ map { codes( outcome( read_p( [ text($GOOD) ], $_ ) ) ) } @tenants ], [ ( [ [] ] ) x 5 ], 'and a later one of each';
};

subtest 'a process that cannot start' => sub {
    is_deeply codes( outcome( read_p( [ slow() ] ) ) ), [ ['too_slow'] ], 'after one that was stopped';

    # With no file left to open there is no pipe to a process.
    my ($soft) = path('/proc/self/limits')->slurp =~ /^Max open files\s+(\S+)/m;
    system( 'prlimit', '--pid', $$, '--nofile=64:' ) == 0 or die 'prlimit failed';
    my ( @open, @results );
    while ( open my $handle, '<', '/dev/null' ) { push @open, $handle }
    push @results, outcome( read_p( [ text($GOOD) ] ) ) for 1 .. 3;
    @open = ();
    system( 'prlimit', '--pid', $$, "--nofile=$soft:" ) == 0 or die 'prlimit failed';
    is scalar( grep { ref eq 'HASH' && $_->{death} =~ /made\/page.*start/ } @results ), 3, 'the promise is rejected each time, and the end of the last is not taken for its own';
    is_deeply codes( outcome( read_p( [ text($GOOD) ] ) ) ), [ [] ], 'and the place is given back';
};

subtest 'an honest page at the limit is read' => sub {
    my $part = "## Our **wheel** classes\n\nCome and [see us](/classes) on *Monday* for a **first** try, and bring a friend.\n\n"
        . "- clay and **glaze**\n- a [kiln](/kiln) to use\n\n1. Choose a day\n2. Bring old clothes\n\n";
    my $page = substr( $part x ( 1 + $MOST_CHARS / length $part ), 0, $MOST_CHARS );
    is length $page, $MOST_CHARS, 'it is as long as a page may be';
    is_deeply outcome( read_p( [ text($page) ] ) ), [ { errors => [] } ], 'and has no mistake, and is not too slow';
};

subtest 'errors in any writing come back to the letter' => sub {
    my $words = 'www.café-مرحبا-🏺.test';
    my $text  = text("# Größe\n\n[Visit]($words)\n\n``` café-مرحبا-🏺\n```\n");
    my $here  = errors_here($text);
    like $here->[0]{message}, qr/\Q$words\E/, 'the message quotes it';
    is_deeply outcome( read_p( [$text] ) ), [ { errors => $here } ], 'and is the same from the process';
};

subtest 'one text has one length whatever its line ends' => sub {
    my sub with_ends ( $end, $text ) { return $text =~ s/\n/$end/gr }
    my @ends = ( "\r\n", "\r", "\n" );
    is( Registry::PageReader->with_lf( with_ends( $_, $WRONG ) ), $WRONG, 'with_lf gives the same characters' ) for @ends;
    is( Registry::PageReader->with_lf("a\r\r\n\n\rb"), "a\n\n\n\nb", 'an empty line stays one' );

    my $here    = errors_here( text($WRONG) );
    my $answers = outcome( read_p( [ map { text( with_ends( $_, $WRONG ) ) } @ends ] ) );
    is_deeply $answers, [ ( { errors => $here } ) x 3 ], 'read_p gives the same errors on the same lines';
    is_deeply [ map { $_->{line} } @$here ], [ 3, 5 ], 'which are these';

    # In long lines, which take little time to read: this is about the length.
    my $long = ( 'x' x 99 . "\n" ) x ( $MOST_CHARS / 100 );
    is length $long, $MOST_CHARS, 'a page as long as it may be';
    is_deeply codes( outcome( read_p( [ map { text( with_ends( "\r\n", $_ ) ) } $long, "$long." ] ) ) ), [ [], ['too_long'] ], 'is not too long with CRLF, and one longer is';
};

subtest 'the text of a shipped page' => sub {
    my $text  = "# Größe\r\n\n🏺 مرحبا\n";
    my $made  = Registry::Theme->version( 1, make_theme(
        { 'pages/made/page.md' => encode( 'UTF-8', $text ), 'pages/made/broken.md' => encode( 'UTF-16LE', "# Made\n" ) },
        contracts => q[{ map { $_ => { title => 'Made', layout => 'app' } } 'made/page', 'made/broken' }],
    ) );
    is $made->source('made/page'), $text, 'is what its file holds, as characters';
    is $made->source($_), undef, 'there is none called ' . ( $_ // 'nothing' ) for 'made/other', '../1/pages/made/page', undef;
    ok !eval { $made->source('made/broken'); 1 }, 'a file in another encoding has none';
    like $@, qr{\Apage made/broken: .*UTF-8}, 'and dies as the page does';

    my $shipped = Registry::Theme->version(1);
    for my $name ( @{ $shipped->page_names } ) {
        is $shipped->source($name), path("themes/1/pages/$name.md")->slurp('UTF-8'), "$name: its file's";
        is_deeply [ $shipped->read_source( $name, $shipped->source($name) ) ]->[0], [], "$name: and it is right";
    }
};

subtest 'the database handles still work' => sub {
    my $test_db = Test::Registry::DB->new;
    my $db      = $test_db->db->db;
    my sub backend () { return $db->query('SELECT pg_backend_pid()')->array->[0] }
    my $backend = backend();
    is_deeply codes( outcome( read_p( [ text($GOOD) ] ) ) ), [ [] ], 'a good end';
    is backend(), $backend, 'the connection is the same';
    my ($result) = read_and_send('KILL');
    like $result->{death}, qr/signal 9/, 'a killed one';
    is backend(), $backend, 'the connection is the same';
    is $db->query('SELECT count(*) FROM generate_series( 1, 1000 )')->array->[0], 1000, 'and answers queries';
};

done_testing;

# ABOUTME: The guide for the people who edit pages (docs/guides/editing-pages.md), held to the code: its examples can be saved,
# ABOUTME: its mistakes are told as it says, its bold words stand on the editor's screens, and its limits are the real ones.
use 5.42.0;
use utf8;
use CommonMark qw(:event);
use List::Util qw(any uniq);
use Mojo::File qw(curfile path);
use Mojo::Util qw(html_unescape trim);
use Test::More;
use YAML::XS;
use Registry::PageFormat;
use Registry::PageFormat::Mistakes;
use Registry::PageReader;
use Registry::Theme;

binmode $_, ':encoding(UTF-8)'
    for Test::More->builder->output, Test::More->builder->failure_output;

my $HOME  = curfile->dirname->dirname->dirname;
my $GUIDE = $HOME->child('docs/guides/editing-pages.md');
my $TEXT  = -f $GUIDE ? $GUIDE->slurp('UTF-8') =~ s/\A---\n.*?^---\n//msr : '';
my $THEME = Registry::Theme->version( Registry::Theme->newest );
my $FRONT = 'tenant-storefront/program-listing';
my $PLACE = 'location-management/location-details';

# The words of a block, with its code between backticks, as the screens show it.
sub words_of ($block) {
    my $words = '';
    my $walk  = $block->iterator;
    while ( my ( $event, $part ) = $walk->next ) {
        my $type = $part->get_type_string;
        $words .= $type eq 'text' ? $part->get_literal : $type eq 'code' ? '`' . $part->get_literal . '`' : $type eq 'softbreak' ? ' ' : '';
    }
    return $words;
}

# Every block of the guide that is shown as it was typed, { info, line, source }, with what the mark above it says, { page, code },
# and the words quoted above the mark; and every text in bold.
my ( @blocks, @bold );
{
    my $walk = CommonMark->parse_document($TEXT)->iterator;
    my $mark;
    while ( my ( $event, $node ) = $walk->next ) {
        next if $event != EVENT_ENTER;
        my $type = $node->get_type_string;
        push @bold, words_of($node) if $type eq 'strong';
        $mark = $node if $type eq 'html_block';
        next if $type ne 'code_block';
        my %block = ( info => $node->get_fence_info, line => $node->get_start_line, source => $node->get_literal );
        if ( $mark && $mark->get_start_line == $block{line} - 1 ) {
            @block{qw(page code)} = $mark->get_literal =~ /\A<!-- page: (\S+)(?: error: (\w+))? -->\n?\z/;
            my $quote = $mark->previous;
            $block{quoted} = words_of($quote) if $quote && $quote->get_type_string eq 'block_quote';
        }
        push @blocks, \%block;
    }
}

sub errors_of ($block) { return ( $THEME->read_source( $block->{page}, $block->{source} ) )[0] }

subtest 'every example is a page that can be saved' => sub {
    for my $block (@blocks) {
        is $block->{info}, 'markdown', "the block on line $block->{line} of the text is marked as an example";
        ok $block->{page} && $THEME->contract( $block->{page} ), '... and the mark right above it names a page';
    }
    my $marks = () = $TEXT =~ /<!--/g;
    is $marks, scalar @blocks, 'every mark stands above a block';

    my @right = grep { $_->{page} && !$_->{code} } @blocks;
    is_deeply errors_of($_), [], "the page on line $_->{line} has no mistake" for @right;
    is_deeply [ sort( uniq( map { $_->{page} } @right ) ) ], [ $PLACE, $FRONT ], 'there are examples of both pages';

    my $first = $right[0] // { page => '', source => '' };
    is $first->{page}, $FRONT, 'the first is of the front page';
    is $first->{source} =~ s/^\w[^\n]*\n\n(?=``` program-list\n)//mr, $THEME->source($FRONT), '... the original one, with one sentence more above the programs';
    isnt $first->{source}, $THEME->source($FRONT), '... which is there';
};

subtest 'a mistake is told as the guide says' => sub {
    my @wrong = grep { $_->{code} } @blocks;
    ok scalar @wrong, 'the guide shows a mistake';
    for my $block (@wrong) {
        my $errors = Registry::PageFormat::Mistakes->with_quotes( errors_of($block), $block->{source} );
        is_deeply [ map { $_->{code} } @$errors ], [ $block->{code} ], "the page on line $block->{line} has one mistake, $block->{code}";
        my $error = $errors->[0] // {};
        is $block->{quoted}, qq{Line $error->{line}, "$error->{quote}": $error->{message}}, '... and it is quoted as the screen shows it';
    }
};

# The texts in this Perl, with a gap for each thing put into them. Words in small letters are names in the code.
sub literals ($perl) {
    my @found;
    while ( $perl =~ /'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)"|\bqq?\{([^}]*)\}/gs ) { push @found, $1 // $2 // $3 }
    return grep {/\A[A-Z(]/} map { trim($_) } map { split /[\$\@][\w{(\[][^ .,:]*/ } @found;
}

# What a template can show: its texts, and those in its Perl. Tags part them.
sub shown_by ($template) {
    $template =~ s/^\s*%#.*$//gm;
    my @perl;
    $template =~ s/^\s*%=?([^\n]*)$/push @perl, $1; "\0"/gem;
    $template =~ s/<%=*(.*?)%>/push @perl, $1; "\0"/gse;
    $template =~ s/<[^>]*>/\0/g;
    return ( map { literals($_) } @perl ), split /\0+/, $template;
}

subtest 'the words of the screens are right' => sub {
    my @screens = map { shown_by( $_->slurp('UTF-8') ) } $HOME->child('templates/page-editor')->list->each;
    for my $file (qw(DAO/WorkflowSteps/PageEditor PageReader DAO/ThemePage Plugin/Pages)) {
        push @screens, literals( $HOME->child("lib/Registry/$file.pm")->slurp('UTF-8') =~ s/(?:^|\s)#.*$//gmr );
    }
    push @screens, map { $_->{title}, $_->{describe}{page} } map { $THEME->contract($_) } $THEME->page_names->@*;
    my $platform = YAML::XS::Load( $HOME->child('workflows/platform-dashboard.yml')->slurp );
    push @screens, map { @$_{qw(group label)} } $platform->{steps}[0]{metadata}{menu}->@*;
    @screens = map { trim( html_unescape($_) =~ s/\s+/ /gr ) } @screens;

    # A whole text, or whole sentences or parts of one.
    my $stands = sub ($bold) { any {/(?:\A|[.:,]\s)\Q$bold\E(?:\z|[.:,](?:\s|\z)|(?<=[.:])\s)/} @screens };
    ok !$stands->($_), qq{"$_" does not stand there} for 'Save the page', 'Everyone sees', 'saved';
    cmp_ok scalar @bold, '>=', 20, 'the guide names many words of the screens';
    ok $stands->($_), qq{"$_" stands on a screen} for uniq @bold;
};

subtest 'the limits are right' => sub {
    my ($part) = $TEXT =~ /^## [^\n]*Limits\n(.*)/ms;
    my %limit = ( $part // '' ) =~ /^\| ([^|]+?) \| ([\d,]+) \|$/gm;
    tr/,//d for values %limit;
    is_deeply [ sort keys %limit ], [ 'Characters in one page', 'Ready-made parts in one page', 'Saves in one hour, all pages together' ],
        'the table has the three limits';

    my $characters = $limit{'Characters in one page'} // 0;
    ok !Registry::PageFormat->too_long( 'a' x $characters ),     'so many characters are not too long';
    ok Registry::PageFormat->too_long( 'a' x ( $characters + 1 ) ), '... and one more is';

    my $parts = $limit{'Ready-made parts in one page'} // 0;
    my $codes = sub ($count) { [ map { $_->{code} } errors_of( { page => $FRONT, source => "``` program-list\n```\n\n" x $count } )->@* ] };
    is_deeply $codes->($parts), [], 'so many ready-made parts are not too many';
    is_deeply $codes->( $parts + 1 ), ['too_many_components'], '... and one more is';

    my ($saves) = $HOME->child('lib/Registry/DAO/ThemePage.pm')->slurp =~ /^\s*my \$MOST_SAVED\s*= (\d+);$/m;
    is $limit{'Saves in one hour, all pages together'}, $saves, 'the saves in an hour are those of the code';
};

done_testing;

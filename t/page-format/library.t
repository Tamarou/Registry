# ABOUTME: The CommonMark library, which the page format reads Markdown with, is installed and usable.
# ABOUTME: It gives each block its line in the page, and its text as characters rather than bytes.
use 5.42.0;
use Test::More;
use CommonMark qw(:node :event);

my $doc  = CommonMark->parse_document("one\n\n> - two\n>\n>   ``` form x\n>   a \x{e9}\n>   ```\n");
my @seen;
my $i = $doc->iterator;
while ( my ( $event, $node ) = $i->next ) {
    push @seen, [ $node->get_start_line, $node->get_literal ] if $event == EVENT_ENTER && $node->get_type == NODE_CODE_BLOCK;
}
is_deeply \@seen, [ [ 5, "a \x{e9}\n" ] ], 'a block inside a list inside a quote: its line, and its text as characters';

done_testing;

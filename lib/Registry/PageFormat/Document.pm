# ABOUTME: What reading a page gives: its tree, and the first mistakes found in it, in line order.
# ABOUTME: Holds plain data only, so whatever checks or shows a page needs nothing of how it was read.
use 5.42.0;
use Object::Pad;

class Registry::PageFormat::Document {
    field $tree     :param :reader;
    field $mistakes :param :reader;                    # a Registry::PageFormat::Mistakes
    field $errors   :reader = [ $mistakes->told ];

    # The nodes in this one. A component keeps those of its heading and options
    # apart, and the heading may follow an option.
    my sub nodes_in ($node) {
        return @{ $node->{children} // [] } if $node->{type} ne 'component';
        return sort { $a->{line} <=> $b->{line} } @{ $node->{heading} // [] }, map { @{ $_->{parts} } } @{ $node->{options} };
    }

    # Every node of this type, in page order.
    method nodes ($type) {
        my @todo = $tree;
        my @found;
        while ( my $node = shift @todo ) {
            push @found, $node if $node->{type} eq $type;
            unshift @todo, nodes_in($node);
        }
        return @found;
    }
}

1;

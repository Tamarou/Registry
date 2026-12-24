# ABOUTME: What reading a page gives: its tree, and every mistake found in it, in line order.
# ABOUTME: Holds plain data only, so whatever checks or shows a page needs nothing of how it was read.
use 5.42.0;
use Object::Pad;

class Registry::PageFormat::Document {
    field $tree   :param :reader;
    field $errors :param :reader;

    ADJUST {
        $errors = [ sort { $a->{line} <=> $b->{line} } @$errors ];
    }

    # Every node of this type, in page order.
    method nodes ($type) {
        my @todo = $tree;
        my @found;
        while ( my $node = shift @todo ) {
            push @found, $node if $node->{type} eq $type;
            unshift @todo, @{ $node->{children} // [] };
        }
        return @found;
    }
}

1;

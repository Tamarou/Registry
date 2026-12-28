# ABOUTME: Collects the mistakes of a page: keeps the first of them in line order, and counts all.
# ABOUTME: Also remembers what every mistake says of the page, so that nothing is lost with those left out, and quotes their lines.
use 5.42.0;
use Object::Pad;

class Registry::PageFormat::Mistakes {
    use Registry::PageFormat::Kinds qw($SEEN cut);

    # How many errors are told at once.
    my $MOST = 100;

    field $count :reader = 0;
    field @first;        # those kept: the first $MOST and one more, and some that may be after them
    field $last_line;    # the line of the last that is told or left out first, once there are so many

    # What the errors say of the page: which lines have one, which forms lost a
    # field, on which lines a component has a mistake inside it, on which lines a
    # block starts that was read only up to the next one, whether part of the page
    # was not read at all, and whether a block may be missing only because it
    # is lost. One that was never closed may have others in it, of either kind.
    field %known = ( on_line => {}, lost_field => {}, in_component => [], cut_short => {}, is_partial => 0, may_lack_block => 0 );

    method known () { return \%known }

    # Whether an error on this line, if it is added now, may be one of the first.
    method has_room ($line) { return !defined $last_line || $line < $last_line }

    method add (@errors) {
        for my $error (@errors) {
            my ( $line, $code, $lost ) = @$error{qw(line code lost)};
            $count++;
            $known{on_line}{$line} = 1;
            $known{is_partial} = 1 if $code eq 'too_long' || $code eq 'too_deep';
            $known{may_lack_block} = 1 if $known{is_partial} || ( $lost // '' ) =~ /\A(?:form|component)\z/;
            $known{lost_field}{ $error->{form} } = 1 if ( $lost // '' ) eq 'field' && defined $error->{form};
            $known{cut_short}{ $error->{opened} } = 1 if defined $error->{opened};
            push @{ $known{in_component} }, $line if $code eq 'component' && !defined $lost;

            push @first, $error if $self->has_room($line);
            next if @first <= 2 * $MOST;
            @first     = $self->first;
            $last_line = $first[-1]{line};
        }
        return;
    }

    # Counts errors that need not be made, because there is no room for them.
    method count_more ($many) { $count += $many; return }

    # The first errors in line order, and of one line in the order they were
    # added: those to tell, and the first of those left out.
    method first () {
        my @sorted = sort { $a->{line} <=> $b->{line} } @first;
        splice @sorted, $MOST + 1 if @sorted > $MOST;
        return @sorted;
    }

    # The errors to tell. When some are left out, one more says how many, on the
    # line of the first of them.
    method told () {
        my @told = $self->first;
        return @told if $count <= $MOST;
        my $left = pop @told;
        my $more = $count - $MOST;
        return @told, {
            ( map { $_ => $left->{$_} } grep { exists $left->{$_} } qw(line to) ),
            code    => 'too_many',
            message => "This page has $more more mistake" . ( $more == 1 ? '' : 's' ) . " than the $MOST told here: correct these, then check it again.",
        };
    }

    # with_quotes( \@errors, $text ) -> copies of the errors of this text, each with quote: its line, cut, for a
    # reader who sees no line numbers. One with to gets its first line that has words, and one without such a line
    # none. It is what was typed, so whoever shows it escapes it.
    sub with_quotes ( $class, $errors, $text ) {
        my @lines = ( undef, split /\r\n?|\n/, $text );

        # For each line, the first from it on that has words: errors may span the same thousands of blank lines.
        my ( $next, @worded );
        for my $line ( reverse 1 .. $#lines ) {
            $next = $line if $lines[$line] =~ $SEEN;
            $worded[$line] = $next;
        }
        return [ map {
            my ( $line, $to ) = @$_{qw(line to)};
            my $from = defined $line ? $worded[$line] : undef;
            +{ %$_, defined $from && $from <= ( $to // $line ) ? ( quote => cut( trim( $lines[$from] ) ) ) : () };
        } @$errors ];
    }
}

1;

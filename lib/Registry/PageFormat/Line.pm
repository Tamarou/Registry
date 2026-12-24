# ABOUTME: Reads one line of a form block, such as: select zone @zones label="Time zone", into its parts:
# ABOUTME: words, strings, lists, names of lists, and key=value pairs. It knows nothing about forms.
use 5.42.0;
use Object::Pad;

class Registry::PageFormat::Line {
    my $SPACE = qr/[ \t\x{a0}]/;
    my $CURLY = qr/[\x{2018}-\x{201f}]/;

    # A run of characters that needs no quotes. In a list a comma ends it too.
    my $WORD  = qr/[^\s"\[\]=\x{2018}-\x{201f}]++/;
    my $VALUE = qr/[^\s"\[\]=\x{2018}-\x{201f},]++/;

    my %MESSAGE = (
        curly     => 'Use straight quotes, as in "Name", in place of curly quotes.',
        equals    => 'Write = with a name straight before it and a value straight after it, as in label="Name", and put any other text that holds = in quotes.',
        open_text => 'Text in quotes needs a closing straight quote, and \" does not close it.',
        open_list => 'A list that starts with [ needs a ] at its end.',
        no_list   => 'There is a ] with no [ before it.',
        nested    => 'A list cannot hold another list.',
        name      => 'After @ write the name of a list in small letters, digits and underscores, starting with a letter, as in @time_zones.',
        space     => 'Put a space between the parts of a line, and put text that holds quotes or brackets in quotes.',
    );

    # Each reader below takes a reference to the line and starts at its pos. It
    # returns what it read, or undef and a message.

    # Why nothing could be read here.
    my sub problem ($line) {
        my $why =
              $$line =~ /\G$CURLY/     ? 'curly'
            : $$line =~ /\G=|\G(?<==)/ ? 'equals'
            : $$line =~ /\G\]/         ? 'no_list'
            :                            'space';
        return ( undef, $MESSAGE{$why} );
    }

    # A string, or a run of the characters allowed here.
    my sub text ( $line, $run ) {
        return { is => 'word', text => $1 } if $$line =~ /\G($run)/gc;
        return problem($line) unless $$line =~ /\G"/gc;
        return ( undef, $MESSAGE{open_text} )
            unless $$line =~ /\G([^"\\]*+(?:\\.[^"\\]*+)*+)"/gcs;
        return { is => 'string', text => $1 =~ s/\\(["\\])/$1/gr };
    }

    # The rest of a list, after its [.
    my sub list ($line) {
        my @items;
        while (1) {
            my $apart = $$line =~ /\G(?:$SPACE|,)+/gc;
            return { is => 'list', items => \@items } if $$line =~ /\G\]/gc;
            return ( undef, $MESSAGE{open_list} ) if pos $$line == length $$line;
            return ( undef, $MESSAGE{nested} )   if $$line =~ /\G\[/;
            return problem($line) if @items && !$apart;

            my ( $value, $message ) = text( $line, $VALUE );
            return ( undef, $message ) unless $value;
            my $label = $value;
            if ( $value->{is} eq 'word' && $$line =~ /\G=/gc ) {
                ( $label, $message ) = text( $line, $VALUE );
                return ( undef, $message ) unless $label;
            }
            push @items, { value => $value->{text}, label => $label->{text} };
        }
    }

    # The name of a list, after its @.
    my sub ref_name ($line) {
        return { is => 'ref', name => $1 }
            if $$line =~ /\G([a-z][a-z0-9_]*+)(?=$SPACE|\z)/gc;
        return ( undef, $MESSAGE{ $$line =~ /\G[a-z0-9_]*+$CURLY/ ? 'curly' : 'name' } );
    }

    # Any part but a pair.
    my sub single ($line) {
        return list($line)     if $$line =~ /\G\[/gc;
        return ref_name($line) if $$line =~ /\G\@/gc;
        return text( $line, $WORD );
    }

    my sub part ($line) {
        return single($line) unless $$line =~ /\G([A-Za-z][A-Za-z0-9_-]*+)=/gc;
        my $key = $1;
        my ( $part, $message ) = single($line);
        return $part ? { is => 'pair', key => $key, part => $part } : ( undef, $message );
    }

    # Returns ( \@parts, undef ), or ( undef, $message ) when the line cannot be read.
    method read :common ($text) {
        my @parts;
        $text =~ /\G$SPACE+/gc;

        # Not \G\z, which can fail after an empty match.
        while ( ( pos $text // 0 ) < length $text ) {
            my ( $part, $message ) = part( \$text );
            return ( undef, $message ) unless $part;
            push @parts, $part;
            return problem( \$text )
                unless $text =~ /\G$SPACE+/gc || pos $text == length $text;
        }
        return ( \@parts, undef );
    }
}

1;

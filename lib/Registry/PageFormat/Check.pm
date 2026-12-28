# ABOUTME: Compares a page with its contract, which says what the page may use and must have for its step to work.
# ABOUTME: Gives every mistake in line order, the page's own included, and changes neither the page nor the contract.
use 5.42.0;

package Registry::PageFormat::Check;

use Carp         qw(croak);
use List::Util   qw(any min);
use Scalar::Util qw(blessed);
use Registry::PageFormat::Kinds qw(%KINDS %NAMES %TYPES $FORM $NO_PHOTOS $SEEN cut wrong_word);
use Registry::PageFormat::Mistakes;
use Registry::PageFormat::Nearest;

# How many of the names missing in one place get an error, and how many of those
# not known there are asked which name they are nearest to.
my $MOST_NAMES = 101;

# How many choices of an option a message names.
my $MOST_CHOICES = 10;

# How many platform web components a page may hold: each costs time at every visit.
my $MOST_COMPONENTS = 20;

# What a message calls one, for an admin who may not know our name for it.
my $PART = 'ready-made part (platform web component)';

# The types an option of a platform web component may have: what each must be,
# an example, and which text is one. Those a form has too are the same there. An
# option that is one_of has its own choices. Registry::Theme::Help shows the examples.
our %OPTION_TYPES = (
    ( map { $_ => $TYPES{$_} } qw(number yes_no) ),
    text   => { such_as => 'Welcome' },
    one_of => {},
    record => {
        must_be => 'the short name of a record, of no more than 200 characters, as in main-hall',
        such_as => 'main-hall',

        # A short name is made from a name, so any text of one line that can be seen may be one.
        is => sub ($text) { return length $text <= 200 && $text =~ $SEEN && $text !~ /\v/ },
    },
);

# What a contract is told of a name besides what it holds.
my %BESIDES = ( list => ' and with no @', component => ', and is not form or markdown-ui-widget' );

# Dies when one of these names cannot be used in a page: nothing an author wrote
# would then be right.
my sub check_names ( $where, $what, @names ) {
    my $may_be  = $NAMES{$what}{is};
    my ($wrong) = sort( ( grep { $_ !~ $may_be } @names ), $what eq 'component' ? grep { $_ =~ $FORM } @names : () );
    return if !defined $wrong;
    my $shown = $what eq 'component' ? 'platform web component' : $what;
    croak qq($where cannot hold the $shown "$wrong", which no page can use: such a name holds only $NAMES{$what}{holds}@{[ $BESIDES{$what} // '' ]});
}

# A hash in the contract, copied. It may be left out, and holds only the keys
# it takes, if they are given: a key misspelt there would go unseen for long.
my sub hash_in ( $given, $where, @takes ) {
    croak "$where must be a hash" if ref( $given // {} ) ne 'HASH';
    my %of = %{ $given // {} };
    for my $key ( @takes ? sort keys %of : () ) {
        croak "$where cannot hold $key: it takes @takes" if !any { $_ eq $key } @takes;
    }
    return %of;
}

# What may be used, by name, with the names in order and those that are required.
my sub listing (%about) {
    my @names = sort keys %about;
    return { about => \%about, names => \@names, required => [ grep { $about{$_}{required} } @names ] };
}

my sub list_in ( $given, $where ) {
    croak "$where must be a list" if ref( $given // [] ) ne 'ARRAY';
    return listing( map { $_ => {} } @{ $given // [] } );
}

my sub field_listing ( $given, $where ) {
    my %fields = hash_in( $given, "The fields of $where" );
    check_names( $where, 'field', keys %fields );
    $fields{$_} = { hash_in( $fields{$_}, "The field $_ of $where", 'required' ) } for sort keys %fields;
    return listing(%fields);
}

my sub option_listing ( $given, $where ) {
    my %options = hash_in( $given, "The options of $where" );
    check_names( $where, 'option', keys %options );
    for my $name ( sort keys %options ) {
        my $which = "The option $name of $where";
        my %of    = hash_in( $options{$name}, $which, qw(type choices required) );
        my $type = $of{type} // 'text';
        croak "$which has the type $type: it can be @{[ sort keys %OPTION_TYPES ]}" if !$OPTION_TYPES{$type};
        croak "$which has choices, so its type must be one_of" if exists $of{choices} && $type ne 'one_of';
        my $option = $options{$name} = { %{ $OPTION_TYPES{$type} }, required => $of{required} };
        next if $type ne 'one_of';

        my $choices = $of{choices} // [];
        my $listing = list_in( $choices, "The choices of the option $name of $where" );
        croak "$which is one_of, so it needs choices" if !@$choices;
        my $shown = join ', ', map {"`$_`"} @$choices > $MOST_CHOICES ? @$choices[ 0 .. $MOST_CHOICES - 1 ] : @$choices;
        $option->{must_be} = @$choices > $MOST_CHOICES ? "one of its choices, such as $shown" : @$choices > 1 ? "one of $shown" : $shown;
        $option->{such_as} = $choices->[0];
        $option->{is}      = sub ($text) { return $listing->{about}{$text} };
        $option->{choices} = $listing->{names};
    }
    return listing(%options);
}

# The contract as listings, copied so that nothing here can change it.
my sub read_contract ($contract) {
    my %of = hash_in( $contract, 'The contract', qw(values lists photos forms components) );
    my %may_use = map { $_ => list_in( $of{$_}, "The $_ of the contract" ) } qw(values lists photos);
    check_names( 'The contract', $_ =~ s/s\z//r, @{ $may_use{$_}{names} } ) for sort keys %may_use;
    for my $case ( [ forms => fields => \&field_listing ], [ components => options => \&option_listing ] ) {
        my ( $kind, $parts, $read ) = @$case;
        my %things = hash_in( $of{$kind}, "The $kind of the contract" );
        check_names( 'The contract', $kind =~ s/s\z//r, keys %things );
        for my $name ( sort keys %things ) {
            my $where = "$name in the $kind of the contract";
            my %thing = hash_in( $things{$name}, $where, 'required', $parts );
            $things{$name} = { %thing, $parts => $read->( $thing{$parts}, $where ) };
        }
        $may_use{$kind} = listing(%things);
    }
    return %may_use;
}

# An error found here is { line, code, say }, with to when only a range of lines
# is known. say gives its message, and near, for a name that is not known, the
# name to suggest. Looking for that takes time, so they are called only for an
# error that is told, or where a name is missing that may be the one meant. Each
# sub below adds its errors to $mistakes.
my sub error_at ( $node, $code, $say ) {
    return { ( map { $_ => $node->{$_} } grep { exists $node->{$_} } qw(line to) ), code => $code, say => $say };
}

# The error for a name that the listing does not hold. $problem and $instead are
# a sentence and how it ends when no name is near. $shown says how the name is
# written. Of the names as near as each other, one that is required and not in
# %$is_there is the one meant. A name that is there would be there twice, so it
# is not suggested, unless it $may_repeat.
my sub unknown ( $node, $code, $name, $listing, $problem, $instead, $shown = '%s', $is_there = {}, $may_repeat = 0 ) {
    my @near;    # the name to suggest, once looked for
    my $near = sub {
        return $near[0] if @near;
        my @needed = grep { !$is_there->{$_} } @{ $listing->{required} };
        my @others = grep { $may_repeat || !$is_there->{$_} } @{ $listing->{names} };
        @near = scalar Registry::PageFormat::Nearest::nearest( $name, @needed, @others );
        return $near[0];
    };
    my $say = sub {
        my $told = sprintf $problem, sprintf $shown, cut($name);
        return $told . ( defined $near->() ? '. Did you mean `' . sprintf( $shown, $near->() ) . '`?' : ": $instead." );
    };
    return { %{ error_at( $node, $code, $say ) }, near => $near };
}

# Adds an error for each name that is required and not in %$is_there. A name that
# one of @$unknown suggests, the errors for names not known in the same place,
# gets none: putting that right puts this right. A contract may ask for thousands
# of names in thousands of blocks, so those that will not be told are only counted.
my sub missing ( $mistakes, $node, $code, $listing, $is_there, $unknown, $say ) {
    my $is_required = sub ($name) { return exists $listing->{about}{$name} && $listing->{about}{$name}{required} };
    my $many        = @{ $listing->{required} } - grep { $is_required->($_) } keys %$is_there;
    return if !$many;

    my @asked    = @$unknown[ 0 .. min( $MOST_NAMES, scalar @$unknown ) - 1 ];
    my %is_meant = map { $_ => 1 } grep { defined && $is_required->($_) && !$is_there->{$_} } map { $_->{near}->() } @asked;
    $many -= keys %is_meant;

    my @names = $mistakes->has_room( $node->{line} ) ? grep { !$is_there->{$_} && !$is_meant{$_} } @{ $listing->{required} } : ();
    splice @names, $MOST_NAMES if @names > $MOST_NAMES;
    for my $name (@names) {
        $mistakes->add( error_at( $node, $code, sub { return $say->($name) } ) );
    }
    $mistakes->count_more( $many - @names );
    return;
}

# The name of a component as the contract lists it. When its opening line holds
# more than a name, the first word alone may be it: "agreement main" is kept as
# agreement-main, in case that is one name.
my sub listed_name ( $component, $components, $known ) {
    my $name = $component->{name};
    return $name if $components->{about}{$name} || !$known->{on_line}{ $component->{line} };
    my ($word) = $name =~ /\A([^-]*)/;
    return $components->{about}{$word} ? $word : $name;
}

# Whether the value of an option is not what it must be, and the message for it.
# Only text may hold a {{value}}.
my sub holds_value ($option) { return any { $_->{type} eq 'value' } @{ $option->{parts} } }
my sub is_wrong ( $option, $about ) { return $about->{is} && ( holds_value($option) || !$about->{is}->( $option->{text} ) ) }
my sub wrong_option ( $option, $about ) {
    my $must = 'The option `' . cut( $option->{name} ) . "` must be $about->{must_be}";
    return "$must, and cannot hold a {{value}}: write it out." if holds_value($option);

    my $text = $option->{text};
    my $near = Registry::PageFormat::Nearest::nearest( $text, @{ $about->{choices} // [] } );
    return wrong_word( $text, $must . ( defined $near ? ". Did you mean `$near`?" : '.' ) );
}

my sub check_value_names ( $mistakes, $values, @nodes ) {
    for my $node ( grep { !$values->{about}{ $_->{name} } } @nodes ) {
        $mistakes->add( unknown( $node, 'unknown_value', $node->{name}, $values,
            'This page has no value called `%s`', 'take it out, or write the words themselves', '{{%s}}' ) );
    }
    return;
}

my sub check_photos ( $mistakes, $photos, @nodes ) {
    for my $node ( grep { !$photos->{about}{ $_->{photo} } } @nodes ) {
        $mistakes->add( @{ $photos->{names} }
            ? unknown( $node, 'unknown_photo', $node->{photo}, $photos, 'There is no photo called `%s`', 'use the name of one of your photos, or take it out' )
            : error_at( $node, 'unknown_photo', sub { return $NO_PHOTOS } ) );
    }
    return;
}

# Gives the errors for forms not known.
my sub check_forms ( $mistakes, $forms, $lists, $is_there, $known, @nodes ) {
    my @unknown;
    for my $form (@nodes) {
        my $about = $forms->{about}{ $form->{id} };
        if ( !$about ) {
            push @unknown, unknown( $form, 'unknown_form', $form->{id}, $forms,
                'This page does not read a form called `%s`, so its answers would be lost', 'take it out', '%s', $is_there );
            $mistakes->add( $unknown[-1] );
            next;
        }

        # Where the kind of a field is not known, its id is a guess: "text input name"
        # has the id input. The document has an error for it.
        my $fields   = $about->{fields};
        my @known    = grep { $KINDS{ $_->{kind} } } @{ $form->{fields} };
        my %has      = map { $_->{id} => 1 } @{ $form->{fields} };
        my $is_known = !$known->{is_partial} && !$known->{cut_short}{ $form->{line} } && !$known->{lost_field}{ $form->{id} } && @known == @{ $form->{fields} };
        my @found;
        for my $field (@known) {
            push @found, unknown( $field, 'unknown_field', $field->{id}, $fields,
                'This step does not read `%s`, so the answer would be lost', 'take this field out', '%s', \%has )
                if !$fields->{about}{ $field->{id} };
            push @found, unknown( $field, 'unknown_list', $field->{list}, $lists,
                'There is no list called `%s`', 'write the choices themselves in brackets', '@%s' )
                if defined $field->{list} && !$lists->{about}{ $field->{list} };
        }
        my @unread = grep { $_->{code} eq 'unknown_field' } @found;
        missing( $mistakes, $form, 'missing_field', $fields, \%has, \@unread, sub ($id) {
            return 'The form `' . cut( $form->{id} ) . "` needs a field with the id `$id`: add one to it, because its step reads the answer.";
        } ) if $is_known;
        $mistakes->add(@found);
    }
    return @unknown;
}

# Gives the errors for components not known.
my sub check_components ( $mistakes, $components, $is_there, $known, @nodes ) {
    my %blocks = ( %$components, names => [ sort 'form', @{ $components->{names} } ] );    # a form is a block too, so it may be the one meant
    my @inside = @{ $known->{in_component} };                                              # the lines with a mistake that are not passed yet
    my @unknown;
    for my $number ( keys @nodes ) {
        my $component = $nodes[$number];
        my $name      = listed_name( $component, $components, $known );
        my %has       = map { $_->{name} => 1 } @{ $component->{options} };

        # A mistake on a line that gave no option may be in any of them.
        my %is_option   = map { $_->{line} => 1 } @{ $component->{options} };
        my $next        = $nodes[ $number + 1 ];
        my $is_all_read = !$known->{is_partial} && !$known->{cut_short}{ $component->{line} };
        while ( @inside && ( !$next || $inside[0] < $next->{line} ) ) {
            $is_all_read = 0 if !$is_option{ shift @inside };
        }

        my $about = $components->{about}{$name};
        if ( !$about ) {
            push @unknown, unknown( $component, 'unknown_component', $name, \%blocks,
                "This page cannot hold a $PART called `%s`", 'take the block out, or only its name to show it as it is typed', '%s', $is_there, 1 );
            $mistakes->add( $unknown[-1] );
            next;
        }

        my $options = $about->{options};
        my ( @found, @unread );
        for my $option ( @{ $component->{options} } ) {
            my $takes = $options->{about}{ $option->{name} };

            # The document has an error for this line, so one here would be the second.
            my $is_told = $known->{on_line}{ $option->{line} };
            if ( !$takes ) {
                push @unread, unknown( $option, 'option', $option->{name}, $options,
                    "The $PART `$name` does not have the option `%s`", 'take it out', '%s', \%has );
                push @found, $unread[-1] if !$is_told;
                next;
            }
            push @found, error_at( $option, 'option', sub { return wrong_option( $option, $takes ) } )
                if !$is_told && is_wrong( $option, $takes );
        }
        missing( $mistakes, $component, 'option', $options, \%has, \@unread, sub ($option) {
            return "The $PART `$name` needs the option `$option`: add a line such as `$option $options->{about}{$option}{such_as}`.";
        } ) if $is_all_read;
        $mistakes->add(@found);
    }
    return @unknown;
}

# check( $document, \%contract ) -> \@errors, those of the document too, each a
# copy. For one line, the document's own come first, and the same words are there once.
sub check ( $class, $document, $contract ) {
    croak 'check needs a document, as parse returns it' if !blessed $document || !$document->isa('Registry::PageFormat::Document');
    croak 'check needs a contract'                      if !defined $contract;
    my %may_use = read_contract($contract);

    my @forms      = $document->nodes('form');
    my @components = $document->nodes('component');
    my $known      = $document->mistakes->known;

    # The names on the page.
    my %forms_there      = map { $_->{id} => 1 } @forms;
    my %components_there = map { listed_name( $_, $may_use{components}, $known ) => 1 } @components;

    # The document keeps the first of its errors, and only counted the others.
    my $mistakes = Registry::PageFormat::Mistakes->new;
    my @own      = map { {%$_} } $document->mistakes->first;
    $mistakes->add(@own);
    $mistakes->count_more( $document->mistakes->count - @own );

    check_value_names( $mistakes, $may_use{values}, $document->nodes('value') );
    check_photos( $mistakes, $may_use{photos}, $document->nodes('image') );
    my @unknown_forms      = check_forms( $mistakes, @may_use{qw(forms lists)}, \%forms_there, $known, @forms );
    $mistakes->add( error_at( $components[$MOST_COMPONENTS], 'too_many_components', sub {
        return "A page may hold $MOST_COMPONENTS ready-made parts (platform web components), and this one has @{[ scalar @components ]}: take some out.";
    } ) ) if @components > $MOST_COMPONENTS;
    my @unknown_components = check_components( $mistakes, $may_use{components}, \%components_there, $known, @components );

    if ( !$known->{may_lack_block} ) {
        my $page = { line => 1 };
        missing( $mistakes, $page, 'missing_form', $may_use{forms}, \%forms_there, \@unknown_forms, sub ($id) {
            return "This page needs the form `$id`: add a block that starts with ` ``` form $id`.";
        } );
        missing( $mistakes, $page, 'missing_component', $may_use{components}, \%components_there, \@unknown_components, sub ($name) {
            return "This page needs the $PART `$name`: add a block that starts with ` ``` $name`.";
        } );
    }

    my @errors = $mistakes->told;
    for my $error (@errors) {
        my $tag = $error->{tag};
        $error->{message} .= " Write it as a block that starts with ` ``` $tag`." if defined $tag && $may_use{components}{about}{$tag};
        my $without = delete $error->{no_photos};
        $error->{message} = $without if defined $without && !@{ $may_use{photos}{names} };
        delete $error->{near};
        my $say = delete $error->{say} // next;
        $error->{message} = $say->();
    }

    # Two tags or photos on one line are told once. Not when some are left out: the last error counts from those told.
    return \@errors if any { $_->{code} eq 'too_many' } @errors;
    my %is_told;
    return [ grep { !$is_told{ join ' ', $_->{line}, $_->{to} // '', $_->{message} }++ } @errors ];
}

1;

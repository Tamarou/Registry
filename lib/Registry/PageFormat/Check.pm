# ABOUTME: Compares a page with its contract, which says what the page may use and must have for its step to work.
# ABOUTME: Gives every mistake in line order, the page's own included, and changes neither the page nor the contract.
use 5.42.0;

package Registry::PageFormat::Check;

use Carp         qw(croak);
use List::Util   qw(any);
use Scalar::Util qw(blessed);
use Registry::PageFormat::Kinds qw(%KINDS cut wrong_word);
use Registry::PageFormat::Nearest;

# How many errors are told at once.
my $MOST = 100;

# How many choices of an option a message names.
my $MOST_CHOICES = 10;

# The types an option of a platform web component may have: what each must be,
# an example, and which text is one. An option that is one_of has its own choices.
my %TYPES = (
    text   => { such_as => 'Welcome' },
    number => {
        must_be => 'a number written in digits, such as 5 or -1.5',
        such_as => '5',
        is      => sub ($text) { return $text =~ /\A-?[0-9]+(?:\.[0-9]+)?\z/ },
    },
    yes_no => {
        must_be => 'yes or no, in small letters',
        such_as => 'yes',
        is      => sub ($text) { return $text =~ /\A(?:yes|no)\z/ },
    },
    one_of => {},
    record => {
        must_be => 'the short name of a record, in small letters, digits, hyphens and underscores, starting with a letter or a digit, as in main-hall',
        such_as => 'main-hall',
        is      => sub ($text) { return $text =~ /\A[a-z0-9][a-z0-9_-]*\z/ },
    },
);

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

my sub fields_in ( $given, $where ) {
    my %fields = hash_in( $given, "The fields of $where" );
    $_ = { hash_in( $_, "A field of $where", 'required' ) } for values %fields;
    return listing(%fields);
}

my sub options_in ( $given, $where ) {
    my %options = hash_in( $given, "The options of $where" );
    for my $option ( values %options ) {
        my %of = hash_in( $option, "An option of $where", qw(type choices required) );
        my $type = $of{type} // 'text';
        croak "An option of $where has the type $type: it can be @{[ sort keys %TYPES ]}" if !$TYPES{$type};
        croak "An option of $where has choices, so its type must be one_of" if exists $of{choices} && $type ne 'one_of';
        $option = { %{ $TYPES{$type} }, required => $of{required} };
        next if $type ne 'one_of';

        my $choices = $of{choices} // [];
        my $listing = list_in( $choices, "The choices of an option of $where" );
        croak "An option of $where is one_of, so it needs choices" if !@$choices;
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
    for my $case ( [ forms => fields => \&fields_in ], [ components => options => \&options_in ] ) {
        my ( $kind, $parts, $read ) = @$case;
        my %things = hash_in( $of{$kind}, "The $kind of the contract" );
        for my $name ( keys %things ) {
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
# error that is told, or where a name is missing that may be the one meant. Each sub below gives its errors in
# line order, and may stop when it has more than $MOST.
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

# An error for each name that is required and not in %$is_there, or none when
# $is_there is undef, because something could not be read that may be it. Nor
# for a name that one of @$found suggests, the errors for names not known in the
# same place: putting that right puts this right.
my sub missing ( $node, $code, $listing, $is_there, $found, $say ) {
    return if !$is_there;
    my @names = grep { !$is_there->{$_} } @{ $listing->{required} } or return;
    my %is_meant = map { $_ => 1 } grep { defined } map { $_->{near}->() } grep { $_->{near} } @$found;
    @names = grep { !$is_meant{$_} } @names;
    splice @names, $MOST + 1 if @names > $MOST;
    return map {
        my $name = $_;
        error_at( $node, $code, sub { return $say->($name) } )
    } @names;
}

# What the document's own errors say of the page: which lines have one, which
# forms lost a field, on which lines a component has a mistake inside it, whether
# part of the page was not read at all, and whether a block may be missing only
# because it is lost. One that was never closed may have others in it, of either kind.
my sub known_from (@errors) {
    my %known = ( on_line => {}, lost_field => {}, in_component => [], is_partial => 0, may_lack_block => 0 );
    for my $error (@errors) {
        my ( $line, $code, $lost ) = @$error{qw(line code lost)};
        $known{on_line}{$line} = 1;
        $known{is_partial} = 1 if $code eq 'too_long' || $code eq 'too_deep';
        $known{may_lack_block} = 1 if $known{is_partial} || ( $lost // '' ) =~ /\A(?:form|component)\z/;
        $known{lost_field}{ $error->{form} } = 1 if ( $lost // '' ) eq 'field' && defined $error->{form};
        push @{ $known{in_component} }, $line if $code eq 'component' && !defined $lost;
    }
    return \%known;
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

my sub check_values ( $values, @nodes ) {
    return map {
        unknown( $_, 'unknown_value', $_->{name}, $values, 'This page has no value called `%s`', 'take it out, or write the words themselves', '{{%s}}' )
    } grep { !$values->{about}{ $_->{name} } } @nodes;
}

my sub check_photos ( $photos, @nodes ) {
    return map {
        unknown( $_, 'unknown_photo', $_->{photo}, $photos, 'There is no photo called `%s`', 'use the name of one of your photos, or take it out' )
    } grep { !$photos->{about}{ $_->{photo} } } @nodes;
}

my sub check_forms ( $forms, $lists, $known, @nodes ) {
    my %is_there = map { $_->{id} => 1 } @nodes;
    my @errors;
    for my $form (@nodes) {
        last if @errors > $MOST;
        my $about = $forms->{about}{ $form->{id} };
        if ( !$about ) {
            push @errors, unknown( $form, 'unknown_form', $form->{id}, $forms,
                'This page does not read a form called `%s`, so its answers would be lost', 'take it out', '%s', \%is_there );
            next;
        }

        # Where the kind of a field is not known, its id is a guess: "text input name"
        # has the id input. The document has an error for it.
        my $fields   = $about->{fields};
        my @known    = grep { $KINDS{ $_->{kind} } } @{ $form->{fields} };
        my %has      = map { $_->{id} => 1 } @{ $form->{fields} };
        my $is_known = !$known->{is_partial} && !$known->{lost_field}{ $form->{id} } && @known == @{ $form->{fields} };
        my @found;
        for my $field (@known) {
            last if @found > $MOST;
            push @found, unknown( $field, 'unknown_field', $field->{id}, $fields,
                'This step does not read `%s`, so the answer would be lost', 'take this field out', '%s', \%has )
                if !$fields->{about}{ $field->{id} };
            push @found, unknown( $field, 'unknown_list', $field->{list}, $lists,
                'There is no list called `%s`', 'write the choices themselves in brackets', '@%s' )
                if defined $field->{list} && !$lists->{about}{ $field->{list} };
        }
        my @unread = grep { $_->{code} eq 'unknown_field' } @found;
        push @errors, missing( $form, 'missing_field', $fields, $is_known ? \%has : undef, \@unread, sub ($id) {
            return 'The form `' . cut( $form->{id} ) . "` needs a field with the id `$id`: add one to it, because its step reads the answer.";
        } ), @found;
    }
    return @errors;
}

my sub check_components ( $components, $is_there, $known, @nodes ) {
    my %blocks   = ( %$components, names => [ sort 'form', @{ $components->{names} } ] );    # a form is a block too, so it may be the one meant
    my @mistakes = @{ $known->{in_component} };                                              # the lines of those not passed yet
    my @errors;
    for my $number ( keys @nodes ) {
        last if @errors > $MOST;
        my $component = $nodes[$number];
        my $name      = listed_name( $component, $components, $known );
        my %has       = map { $_->{name} => 1 } @{ $component->{options} };

        # A mistake on a line that gave no option may be in any of them.
        my %is_option   = map { $_->{line} => 1 } @{ $component->{options} };
        my $next        = $nodes[ $number + 1 ];
        my $is_all_read = !$known->{is_partial};
        while ( @mistakes && ( !$next || $mistakes[0] < $next->{line} ) ) {
            $is_all_read = 0 if !$is_option{ shift @mistakes };
        }

        my $about = $components->{about}{$name};
        if ( !$about ) {
            push @errors, unknown( $component, 'unknown_component', $name, \%blocks,
                'This page cannot hold a platform web component called `%s`', 'take the block out, or only its name to show it as it is typed', '%s', $is_there, 1 );
            next;
        }

        my $options = $about->{options};
        my ( @found, @unread );
        for my $option ( @{ $component->{options} } ) {
            last if @found > $MOST;
            my $takes = $options->{about}{ $option->{name} };

            # The document has an error for this line, so one here would be the second.
            my $is_told = $known->{on_line}{ $option->{line} };
            if ( !$takes ) {
                push @unread, unknown( $option, 'option', $option->{name}, $options,
                    "The platform web component `$name` does not have the option `%s`", 'take it out', '%s', \%has );
                push @found, $unread[-1] if !$is_told;
                next;
            }
            push @found, error_at( $option, 'option', sub { return wrong_option( $option, $takes ) } )
                if !$is_told && is_wrong( $option, $takes );
        }
        push @errors, missing( $component, 'option', $options, $is_all_read ? \%has : undef, \@unread, sub ($option) {
            return "The platform web component `$name` needs the option `$option`: add a line such as `$option $options->{about}{$option}{such_as}`.";
        } ), @found;
    }
    return @errors;
}

# The first errors of those in line order, and one that says there are more.
my sub first_of (@errors) {
    return @errors if @errors <= $MOST;
    return @errors[ 0 .. $MOST - 1 ], {
        line    => $errors[$MOST]{line},
        code    => 'too_many',
        message => "This page has more mistakes than the $MOST told here: correct these, then check it again.",
    };
}

# check( $document, \%contract ) -> \@errors, those of the document too, each a
# copy. For one line, the document's own come first.
sub check ( $class, $document, $contract ) {
    croak 'check needs a document, as parse returns it' if !blessed $document || !$document->isa('Registry::PageFormat::Document');
    croak 'check needs a contract'                      if !defined $contract;
    my %may_use = read_contract($contract);

    my @forms      = $document->nodes('form');
    my @components = $document->nodes('component');
    my $known      = known_from( @{ $document->errors } );

    # The names on the page.
    my %forms_there      = map { $_->{id} => 1 } @forms;
    my %components_there = map { listed_name( $_, $may_use{components}, $known ) => 1 } @components;

    my @wrong_forms        = check_forms( @may_use{qw(forms lists)}, $known, @forms );
    my @wrong_components   = check_components( $may_use{components}, \%components_there, $known, @components );
    my @unknown_forms      = grep { $_->{code} eq 'unknown_form' } @wrong_forms;
    my @unknown_components = grep { $_->{code} eq 'unknown_component' } @wrong_components;

    my $page   = { line => 1 };
    my @errors = sort { $a->{line} <=> $b->{line} } (
        ( map { {%$_} } @{ $document->errors } ),
        check_values( $may_use{values}, $document->nodes('value') ),
        check_photos( $may_use{photos}, $document->nodes('image') ),
        @wrong_forms,
        @wrong_components,
        missing( $page, 'missing_form', $may_use{forms}, $known->{may_lack_block} ? undef : \%forms_there, \@unknown_forms, sub ($id) {
            return "This page needs the form `$id`: add a block that starts with ` ``` form $id`.";
        } ),
        missing( $page, 'missing_component', $may_use{components}, $known->{may_lack_block} ? undef : \%components_there, \@unknown_components, sub ($name) {
            return "This page needs the platform web component `$name`: add a block that starts with ` ``` $name`.";
        } ),
    );
    @errors = first_of(@errors);
    for my $error (@errors) {
        my $tag = $error->{tag};
        $error->{message} .= " Write it as a block that starts with ` ``` $tag`." if defined $tag && $may_use{components}{about}{$tag};
        delete $error->{near};
        my $say = delete $error->{say} // next;
        $error->{message} = $say->();
    }
    return \@errors;
}

1;

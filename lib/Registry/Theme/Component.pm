# ABOUTME: What every platform web component does: it names itself, says who may see it, and gives its template its data.
# ABOUTME: Its HTML is themes/<version>/components/<name>.html.ep. Registry::Theme checks each one when it loads a version.
use 5.42.0;
use Object::Pad;

class Registry::Theme::Component {
    use Carp qw(croak);

    # Its name in a page, and a sentence that the page editor shows an admin beside the text box: what people see here.
    method name     { croak ref($self) . ' has no name' }
    method describe { croak ref($self) . ' does not describe itself' }

    # Its options, as a contract takes them (docs/architecture/pages.md), each with
    # describe, a sentence for an admin on what it does. One of the type record also
    # has of, what it is a record of: location or program-type.
    method options { return {} }

    # Who may see it: 'everyone', or an arrayref of roles from
    # @Registry::DAO::User::USER_TYPES. A component that does not say is refused.
    method roles { return undef }

    # Whether all that it shows is a detail of a child, a family or a payer. The Claude connector is then given an empty
    # element in its place, and data is not asked for. One that shows some of it holds that in the helper
    # private_details, in its template.
    method is_private { return 0 }

    # What its template gets in the stash, beside heading, heading_level, number
    # and options. That stash is its own: a title or layout it sets, or what it
    # gives content_for, does not reach the page. \%options is the text of each option
    # that the page gives. \%request holds:
    #   tenant         the tenant's slug
    #   person         the signed-in user's hash, or undef
    #   roles          an arrayref of that person's roles
    #   run            the workflow run
    #   step_data      what the step's prepare_template_data returned
    #   action         the address that a form on this page posts to, for one visitor's run
    #   path           the path of the page's own address, without its query, for a form that filters
    #   query          a hash of the address's query, all text: the last of a name sent twice
    #   number         this block's number among those of its name
    #   count          how many blocks of its name the page has
    #   heading_level  the level its heading has on the page
    #   has_title      whether the page shows a main heading, an h1, of its own or its layout's
    #   errors         { $field_id => $text }
    #   typed          the refused answers by field, or undef
    # A component with nothing to show, such as one whose option names a record that is
    # gone, returns undef. It leaves no element and no script on the page, and the log
    # has a warning.
    method data ( $db, $options, $request ) { return {} }

    # A component whose roles are not everyone also needs
    #   method example ( $db, $options, $request )
    # which is called in place of data when a page is shown as an example, to someone made up. It returns what data
    # returns, invented: nothing of a real person, and in words that say it is a sample. A part that a script would
    # load gets its content here too. There is none in this class, so that a theme is not loaded when one is forgotten.
    # One for everyone may have none: its data is always shown.

    # The path of a script file that Registry serves, such as /js/components/x.js.
    method script { return undef }
}

1;

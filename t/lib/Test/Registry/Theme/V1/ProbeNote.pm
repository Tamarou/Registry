# ABOUTME: A platform web component of the test theme, for everyone: it shows its one option and the tenant's slug.
# ABOUTME: Its HTML is t/fixtures/themes/1/components/probe-note.html.ep.
use 5.42.0;
use Object::Pad;

use Registry::Theme::Component;

class Test::Registry::Theme::V1::ProbeNote :isa(Registry::Theme::Component) {
    method name     { return 'probe-note' }
    method describe { return 'A note, with the tenant it is shown for.' }
    method options  { return { says => { required => 1, describe => 'What the note says.' } } }
    method roles    { return 'everyone' }

    method data ( $db, $options, $request ) { return { seen_at => $request->{tenant} } }
}

1;

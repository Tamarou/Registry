# ABOUTME: A platform web component of the test theme, for everyone, with a form of its own.
# ABOUTME: Its HTML is t/fixtures/themes/1/components/probe-answer.html.ep.
use 5.42.0;
use Object::Pad;

use Registry::Theme::Component;

class Test::Registry::Theme::V1::ProbeAnswer :isa(Registry::Theme::Component) {
    method name     { return 'probe-answer' }
    method describe { return 'A question, with a form to answer it.' }
    method roles    { return 'everyone' }

    method data ( $db, $options, $request ) {
        return { send_to => $request->{action}, wrong => $request->{errors}, typed => $request->{typed} };
    }
}

1;

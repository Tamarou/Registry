# ABOUTME: A platform web component of the test theme, for admins: it names the one who asks.
# ABOUTME: Its HTML is t/fixtures/themes/1/components/probe-admins.html.ep. Asked for anyone else, it dies.
use 5.42.0;
use Object::Pad;

use Registry::Theme::Component;

class Test::Registry::Theme::V1::ProbeAdmins :isa(Registry::Theme::Component) {
    use List::Util qw(any);

    method name     { return 'probe-admins' }
    method describe { return 'What only an admin may see.' }
    method roles    { return ['admin'] }

    method data ( $db, $options, $request ) {
        die "probe-admins was asked for someone who is not an admin\n" if !any { $_ eq 'admin' } @{ $request->{roles} };
        return { who => $request->{person}{name} };
    }

    method example ( $db, $options, $request ) { return { who => 'Sample Admin' } }
}

1;

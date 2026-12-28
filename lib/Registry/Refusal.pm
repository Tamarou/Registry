# ABOUTME: The typed refusal a page or step throws when its requester lacks the authority it declares.
# ABOUTME: around_action catches only this class and renders the guard refusal (403); any other error stays an error.
use 5.42.0;

package Registry::Refusal {
    use Mojo::Base 'Mojo::Exception';

    # The guard predicate the requester failed, by name, or the unknown name asked for.
    has 'guard';

    # A refusal for the guard named $guard, as an object (not thrown).
    sub for_guard ( $class, $guard ) {
        my $name = $guard // '';
        return $class->new("Refused by the '$name' guard\n")->guard($name);
    }
}

1;

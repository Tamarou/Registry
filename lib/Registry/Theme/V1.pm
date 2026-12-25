# ABOUTME: Version 1 of Registry's theme: the contract of each page, and the platform web components pages may use.
# ABOUTME: Its files are in themes/1. Registry::Theme reads both, and says what a contract and a component may hold.
use 5.42.0;

package Registry::Theme::V1;

# { $page_name => \%contract }, one for each file under themes/1/pages.
sub contracts ($class) { return {} }

# The class of each platform web component.
sub components ($class) { return }

# The names of the components that every page may use.
sub general ($class) { return }

1;

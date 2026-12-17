# ABOUTME: The classes app.css section 13 (UTILITY CLASSES) defined before the shell removed it, frozen.
# ABOUTME: The shell's template check and shell-precheck's test read them here, since app.css no longer has them.
use 5.42.0;
use warnings;

package Test::Registry::UtilityClasses;

use Exporter 'import';
our @EXPORT_OK = qw( utility_classes );

# As section 13 listed them, which is also the list sql/deploy/shell-precheck.sql froze.
my @CLASSES = qw(
  d-none d-block d-inline d-inline-block d-flex d-inline-flex d-grid
  flex-row flex-column flex-wrap flex-nowrap
  justify-start justify-center justify-end justify-between justify-around justify-evenly
  items-start items-center items-end items-baseline items-stretch
  p-0 p-1 p-2 p-3 p-4 p-5 p-6 p-8
  m-0 m-1 m-2 m-3 m-4 m-5 m-6 m-8
  mb-0 mb-1 mb-2 mb-3 mb-4 mb-5 mb-6 mb-8
  mt-0 mt-1 mt-2 mt-3 mt-4 mt-5 mt-6 mt-8
  text-left text-center text-right text-justify
  text-xs text-sm text-base text-lg text-xl text-2xl text-3xl
  text-primary text-secondary text-success text-danger text-warning text-info text-muted
  font-normal font-medium font-semibold font-bold
  bg-primary bg-secondary bg-success bg-danger bg-warning bg-info bg-light bg-white
  sr-only
);

# utility_classes() -> the 85 class names, in section 13's order.
sub utility_classes () { return @CLASSES }

1;

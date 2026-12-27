# {{location.heading}}

This is the test theme's own page of this step.

``` form location "Continue"
text-input name "Name" required=yes
select time_zone @time_zones label="Time zone" required=yes
text-input street_address "Street"
text-input city "City"
text-input state "State"
text-input postal_code "Postal code"
number-input capacity "Capacity" min=1
checkbox probe_box "Open to probes" default=yes
```

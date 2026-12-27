# {{location.heading}}

``` form location "Continue"
text-input name "Name" required=yes
select time_zone @time_zones label="Time zone" required=yes
text-input street_address "Street"
text-input city "City"
text-input state "State"
text-input postal_code "Postal code"
number-input capacity "Capacity" min=1
```

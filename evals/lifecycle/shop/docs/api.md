# What the apps read

The mobile and till apps parse `Receipt#to_h` as JSON. They are strict, so keep to this:

- A key is always present. When it does not apply, its value is `null`.
- An amount of money is a whole number of cents, in a key that ends with `_cents`.
- Adding a key is fine. Renaming or removing one breaks an app that is already installed.

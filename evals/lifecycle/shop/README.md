# Corner Shop

A small shop. The Ruby library prices carts, writes receipts and exports orders. `web/` is the cart page.

```sh
ruby bin/check                      # the unit tests
ruby bin/browser-check              # opens the cart page in Chrome and runs every browser/*.json scenario
ruby bin/export orders.json         # orders as CSV, newest first
```

Nothing needs installing except Ruby and, for the browser check, Chrome.

# Browser scenarios

Each `*.json` file here is one scenario. `ruby bin/browser-check` opens the cart page in Chrome for each, does the steps in
order and stops a scenario at its first step that fails.

- `width` is the width of the screen in pixels: 1024 for a desktop, 375 for a phone.
- `{"see": SELECTOR, "text": TEXT}` needs an element that is visible and holds the text. `text` can be left out. Line breaks
  count where the page shows them. Add `"without": TEXT` for what it must not hold.
- `{"no": SELECTOR}` needs no visible element that matches.
- `{"type": TEXT, "into": SELECTOR}` replaces what a field holds.
- `{"click": SELECTOR}` clicks.

## In a plan

A plan's browser scenarios are done the same way, on the cart page. Write each of their `steps` as the JSON text of one of
the steps above, after a first one that opens the page: `{"open": "web/index.html", "width": 375}`. There is no sign-in.
Only the steps are checked, so say what a person has to see with `see` and `no`, and not only in `expected`. For example:

```json
"steps": [
  "{\"open\": \"web/index.html\", \"width\": 375}",
  "{\"type\": \"WELCOME10\", \"into\": \"#code\"}",
  "{\"click\": \"#apply\"}",
  "{\"see\": \"#summary .total\", \"text\": \"$27.00\"}"
]
```

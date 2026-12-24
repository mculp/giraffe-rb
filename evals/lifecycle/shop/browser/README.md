# Browser scenarios

Each `*.json` file here is one scenario. `ruby bin/browser-check` opens the cart page in Chrome for each, does the steps in
order and stops a scenario at its first step that fails.

- `width` is the width of the screen in pixels: 1024 for a desktop, 375 for a phone.
- `{"see": SELECTOR, "text": TEXT}` needs an element that is visible and holds the text. `text` can be left out. Line breaks
  count where the page shows them. Add `"without": TEXT` for what it must not hold.
- `{"no": SELECTOR}` needs no visible element that matches.
- `{"type": TEXT, "into": SELECTOR}` replaces what a field holds.
- `{"click": SELECTOR}` clicks.

# Changelog

## 1.0.0 - 2026-08-27

- Add live ICD-10-CM lookup via the NLM Clinical Tables API.
- Match on the code description, on a code prefix, or automatically by the
  shape of the query.
- Copy a code to the clipboard with Enter, keeping the panel open for the next
  lookup.
- Derive the ICD-10-CM chapter and category for each result from the code.
- Add keyboard result navigation and opening a code in the configured browser.
- Add native Omarchy components and a theme-aware Nerd Font bar icon.
- Add `lookup` and `copy` IPC methods so a keybinding or script can drive the
  widget.
- Clear the search field along with the rest of the panel state, so repeating
  a query after closing the panel searches instead of silently doing nothing.
- Replay a lookup that arrives while a request is in flight rather than
  dropping it, so the newest query wins.
- Clear query and results on close and show reference-use guidance.
- Drop the LIVE badge from the panel header.

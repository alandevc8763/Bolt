SwiftTerm v1.13.0 (commit in REVISION), macOS sources only. Changes made for Bolt:

- `Mac/MacTerminalView.swift`: `becomeFirstResponder` is `open` instead of `public`, so panes can track focus.
- `BundleShim.swift`: supplies `Bundle.module`, which SwiftPM would otherwise generate.
- Removed `iOS/` and `Documentation.docc/`.
- `Apple/AppleTerminalView.swift`: cell width is rounded, not rounded up, to the pixel grid. Rounding up turned
  an 8.04 px glyph into a 9 px cell on 1x displays, which made text look letter-spaced.
- `rowHighlighter` (declared in `Mac/MacTerminalView.swift`, used by `buildAttributedString` in
  `Apple/AppleTerminalView.swift`): lets the app color keywords while a row is drawn.
- `Mac/MacTerminalView.swift`: the scroller draws only its knob (`PlainScroller`) and is hidden while there is
  nothing to scroll.

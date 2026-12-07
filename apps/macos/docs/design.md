# Designing Nami pages

Nami for Mac uses Ember's **Mono** style, the same style as Nami for iOS:
black and white, hairline borders, no gradients, glass or shadows. Red marks
errors and green marks something ready or done. Nothing else has a colour.

The **Models** page (`Sources/NamiStudio/ModelsView.swift`) is the reference for
settings pages. **Snippets** (`SnippetsView.swift`) is the reference for pages
with an editable list. The building blocks are in `StudioComponents.swift`.
The tokens and fonts are in `StudioStyle.swift`.

## Principles

- **Show only what the user acts on.** Each control gets a short label and
  nothing else. Leave out intro paragraphs, subtitles under labels, hints under
  fields, and example placeholder text.
- **Put explanations behind one click.** A page's explanation goes in
  `StudioView.Page.help` (`StudioHelp.swift`). The Settings sheet shows it beside the title as a
  `questionmark.circle` button that opens a popover of about 320 pt: a title and
  three to five short sentences. Don't rely on hover tooltips to explain things.
- **Lists are read-only until you choose Edit.** Rows show their content as
  plain text. Each row has pencil (`pencil`) and delete (`trash`) icons on the
  right. Clicking a row never starts editing.
- **Editing is explicit.** Edit turns that one row into fields with **Cancel**
  (Esc) and **Save** (⌘Return). Changes apply only on Save. Only one row is edited
  at a time: while a row is being edited, the other rows' icons and **Add** are
  disabled. **Add** opens an empty editor, and the item is created only on Save.
  Disable Save until the item is valid.
- **Deleting asks first.** Use a `confirmationDialog` that names the item and
  says it can't be undone.
- **Settings save automatically.** Switches, menus and single fields such as the
  trigger words apply at once. List items use Edit/Save instead.

## Layout

- Wrap the page's content in a `ScrollView` and apply `.studioPageColumn()`: at
  most 680 pt wide, centred, 28 pt at the sides, 24 pt at the top and 40 pt at
  the bottom. Leave `StudioStyle.sectionSpacing` (24 pt) between sections.
- A section is `StudioSection("Title") { … }`: a small muted title above its
  content, with an optional accessory such as a count or a link at the right.
- Group rows in a `StudioCard`: a 12 pt rounded card on `surface` with a
  hairline border. Rows inside are separated by hairlines. A row is 40 pt tall
  with 12 pt side padding.
- Use `StudioRow(icon:title:) { trailing }` for a row with a control, or
  `StudioRow(icon:_:value:tone:)` for a value. Use `StudioToggleRow` for a
  switch and `StudioMenu` for a choice from a menu. Any other view in a card
  gets `.rowFrame().cardRow()`.
- Use `StudioSegmentedPicker` when two or three choices exclude each other and
  each one changes what the section shows.
- Put an **Add** row at the end of a list card, with `StudioRowButtonStyle` and
  a `plus` icon.

## Type and colour

Text is set in Geist; keys, numbers, timings and paths in Geist Mono
(`.geist(size, weight)` and `.geistMono(size, weight)`). Use only the
`StudioStyle` colours, never raw colours. They adapt to light and dark mode.

| Use | Style |
| --- | --- |
| Page title | Geist 15 semibold, `strong` |
| Section title | Geist 12 medium, `quiet` |
| Row title | Geist 14, `ink` |
| Row value | Geist 14, `quiet`; Geist Mono 12 for numbers |
| List item title | Geist 14 medium, `ink`, with its detail in Geist 13 `quiet` |
| Icons and quiet actions (Cancel) | `quiet` |
| Errors | `ErrorLine`: one red line, the full message on click |

Buttons:

| Style | Use |
| --- | --- |
| `.studioPrimary` | The one main action: Save, Allow…. `accentFill` with `primaryForeground` text. |
| `.studioSecondary` | Other actions: Download, Choose…, Check again. Grey with a hairline. |
| `.studioIcon` | Icon-only actions in rows and the header, 28 pt target. |
| `StudioQuietButtonStyle` | Small muted text actions inside content. |

Text fields use `.studioInput()` (or `.studioInput(mono: true)` for keys and
paths). Multi-line text uses a `TextEditor` with `.studioEditor()`.

## Before you finish

- Add the page to `StudioView.Page` and `Page.sheetSections`, whose order sets its ⌘ number, and to `Page.rail` for an icon on the rail.
- Check it in light **and** dark mode, and in the 760 pt minimum window width.
  Render it offscreen from a temporary test with `NSHostingView` and
  `cacheDisplay`. Don't launch the app for this, and delete the test afterwards.
- Give every icon-only button a `.help` and an `.accessibilityLabel`.

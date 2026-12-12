# Design

Splt looks like a well-kept paper ledger: ink on warm paper, with big printed numbers. Every rule below serves one aim, which is to show who owes what and get out of the way.

## Rules

1. **Color means something.** Chrome is ink on paper. Color appears only for a person or for the direction of money. Nothing is colored for decoration.
2. **The number leads.** Each screen has at most one big figure, set in the serif face, on the paper itself. It doesn't sit in a card.
3. **Lines before boxes.** Inside a card, separate things with space first and a hairline second. A list's rows share one card, with hairlines between them, unless each row is a thing in its own right, like a group.
4. **Depth is stacked card stock under one light.** Light comes from above, so raised things have a lit top edge and a soft neutral shadow below. Use the helpers under Depth rather than new values. Colored glows, decorative gradients, decorative sparkles and blur on content stay banned. The one sparkle marks a value Splt filled in for you. The system's own bars and sheets keep their glass.
5. **One primary action per screen.** Everything else is plain text or sits in a menu.
6. **Removing beats restyling.** If a screen works without an element, take the element out.
7. **Motion confirms.** Things move because the user did something. Settling up is the one moment allowed to celebrate.
8. **Every list says when.** Lists of expenses have day headings for a trip, or when all the expenses fall within about a month. Longer lists have month headings. Under a month heading, or in a list with no headings, each row ends with its day, as in "Dimitri paid · Nov 14". `ExpenseSectioning` picks the headings and `ListDates` writes the dates: "Today", "Yesterday", "Sat, Nov 14", and the year only when it isn't this year. The balance link page's `shortDay` follows the same rule.

## Widgets

- **Each size says something the others don't.** Your Balance: small is how much, medium adds with whom, the Lock Screen gets the figure and the one inline line. To Split: the Lock Screen circular is how many, the Home Screen medium is which ones, with Mine. A size that only repeats another is cut (rule 6).
- **The serif figure is money.** A count, like To Split's, is never set in the hero face on the Home Screen.
- **One mark for To Split:** `tray.full`, on the circular and the Split Last Payment control. `wallet.pass`, `message` and `photo` only ever say where a payment came from.
- **Paper, not system fills,** behind every Home Screen size, and the app's words: "With friends", "Owes you", "Mine", "Nothing to split".
- **Private by default.** Names and amounts are `privacySensitive`, so iOS hides them while the iPhone is locked, and with the Face ID lock on the widgets show counts only.

## Color

Use `Ink`, never raw colors or `systemGroupedBackground`.

| Token | Use |
| --- | --- |
| `Ink.paper` | Screen background, via `.paperBackground()` |
| `Ink.sheet` | The rare raised surface, via `.cardSurface()` or `.raisedRow()` |
| `Ink.text` | Primary text, primary button fill, app tint |
| `Ink.secondary` | Supporting text, at least 4.5:1 on paper |
| `Ink.tertiary` | Decorative marks only, never text |
| `Ink.hairline` | Dividers and control borders |
| `Ink.switchOn` | The track of a switch that is on. Put `.tint(Ink.switchOn)` on every `Toggle`: the app tint is nearly white in dark mode, and a style set at the root does not reach sheets |
| `Ink.owed` | Money coming to you |
| `Ink.owe` | Money you owe, and destructive actions |

Full-screen photo viewers, for a receipt or a cover photo, sit on `Ink.photoBackdrop`.

`PersonPalette` holds twelve muted pigments, one per person. Direction is never shown by color alone: always pair it with words or a sign.

## Type

Use `Typeface`. Serif is for figures and screen titles, and the system sans is for everything else.

| Token | Use |
| --- | --- |
| `Typeface.hero` | The one big number, through `HeroAmount` |
| `Typeface.figure` | Amounts in rows, tabular |
| `Typeface.display` | The welcome tour's titles |
| `Typeface.title` | A serif title in the content, such as a group's name |
| `Typeface.heading` | Serif section or card heading |

Use Dynamic Type styles for all other text. Use two weights at most in a view.

## Components

- `PrimaryButtonStyle`: full width, a slab of ink with gentle corners that sinks when pressed. It lies flat while disabled. Use it once per screen.
- `QuietButtonStyle`: hairline outline, for a secondary action next to a primary one.
- `ShareStrip`: a thin bar of people's colors, and the app's one recurring mark. It replaces gradients as a group's identity.
- `AvatarView`: a small solid disc. A person's color goes on avatars and strips, never on large surfaces.

## Depth

Paper is the bottom level, cards sit on it, and system glass floats above both. `Shared/Design/CardSurface.swift` holds every value. Corners come from three sizes only: `Depth.cardRadius` for cards and raised rows, `Depth.controlRadius` for buttons, tiles and fields, and `Depth.thumbnailRadius` for photos.

| Helper | Use |
| --- | --- |
| `.cardSurface()` | A raised card outside a List |
| `RaisedRows { }` | Several List rows on one card, with hairlines between them |
| `.raisedRow()` | A List row as its own card. List clips rows, so these helpers draw the card inside the row, with room for its shadow. In a grouped List, also use `.raisedSection()` |
| `.raisedContextMenuShape()` | Lifts only the card when a raised row's context menu opens |
| `.solidDisc(diameter:)` | A person's disc: a soft highlight and a small shadow |
| `.letterpress()` | Presses the one big number into the paper. `ShareStrip(isGrooved: true)` does the same for the strip beneath it |

Dark mode relies on a lighter sheet and a lit top edge, because shadows barely show there. Increase Contrast replaces the soft effects with a plain outline or a flat fill.

## Motion

Use the `Motion` tokens, never SwiftUI's own `.smooth` or `.snappy`, so retuning a token changes every place it's used:

- `quick` for presses, selections and toggles of a single control.
- `smooth` for layout: applying or clearing a filter, showing or hiding a section. The group screen's Expenses, Balances and Spending cross-fade with `smooth` under a segment picker that stays put. The hero belongs to Expenses only and sits below the picker.
- `snappy` for things under your finger: the split bar, the orbit's focus, snapping back after a pinch.
- `settle` for things arriving, such as a banner or the number pad rising from the bottom.
- `reveal` for a slow moment worth watching: the recap and the orbit morph.

The same change moves the same way however it's triggered. A picker or menu that reshapes the screen animates through `$binding.motion()`, just like a button that does the same thing with `Motion.perform`. Numbers roll with `.numericText(value:)`, given the value so digits roll up when it grows and down when it shrinks. Every animation must respect Reduce Motion, which the `Motion` helpers handle. The settle ceremony is the one exception to the tokens: its timings are hand-tuned.

## What users ask of this category

Splt keeps these limits permanently:

- Adding an expense has no caps, ads, countdowns or upsells.
- There's no account wall: the first screen is your groups.
- Amount, title and payer come first. Split options stay one step away.
- Balances read as one line per person.
- Settling up is one clear action and can be undone.

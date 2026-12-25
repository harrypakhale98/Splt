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
8. **Every list says when.** Lists of expenses have day headings for a trip, or when all the expenses fall within about a month. Longer lists have month headings. Under a month heading, or in a list with no headings, each row ends with its day, as in "Dimitri paid · Nov 14". `ExpenseSectioning` picks the headings and `ListDates` writes the dates: "Today", "Yesterday", "Sat, Nov 14", and the year only when it isn't this year. The balance link page's `shortDay` follows the same rule. To Split says "2 hours ago" or "yesterday" for a new payment and the day for an older one, through `PaymentWhen`.
9. **A balance is words above a figure**, such as "You owe", with no plus or minus. A row says it in words too, unless its heading already does. The Your Balance widget does the same.
10. **A name is said once.** A group's, a friend's or an expense's name is the screen's title in the bar, and the page doesn't repeat it.

## Widgets

- **Each size says something the others don't.** Your Balance: small is how much, medium adds with whom, the Lock Screen gets the figure and the one inline line. To Split: the Lock Screen circular is how many, the Home Screen medium is which ones, with Mine. A size that only repeats another is cut (rule 6).
- **The serif figure is money.** A count, like To Split's, is never set in the hero face on the Home Screen.
- **One mark for To Split:** `tray.full`, on the circular and the Split Last Payment control. `wallet.pass`, `message` and `photo` only ever say where a payment came from.
- **Paper, not system fills,** behind every Home Screen size, and the app's words: "With friends", "Friends owe you", "Mine", "Nothing to split".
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
| `Ink.owe` | Money you owe, destructive buttons on our own paper, and the badge and icon of a sync problem |
| `Ink.direction(of:)` | The color of an amount that is a balance: owed, owe, or plain text at zero |
| `Ink.whiteLabelFill` | Behind a white label the system draws: every swipe action, and Apple's Paste button |
| `Ink.photoBackdrop` | Behind a photo shown whole, for a receipt or a cover photo |

The system draws menus and alerts, and their destructive buttons keep its red. Error text is `Ink.secondary`: the words say what went wrong.

`PersonPalette` holds twelve muted pigments, one per person. Direction is never shown by color alone: always pair it with words or a sign.

## Type

Use `Typeface`. Serif is for figures, large screen titles, and a name or a state set in the content. The system sans is for everything else, section labels and small titles in the bar included.

| Token | Use |
| --- | --- |
| `Typeface.hero` | The one big number, through `HeroAmount` |
| `Typeface.figure` | Amounts in rows, tabular |
| `Typeface.display` | The titles of the welcome tour and the recap, and the number pad's keys |
| `Typeface.title` | The title of the recap's share card, and the number pad's keys when they are short |
| `Typeface.heading` | A name or a state, such as your name in Account or an empty state's title |

The amounts beside chart bars are the exception: small sans, because they label the bar.

Use Dynamic Type styles for all other text. Use two weights at most in a view.

## Layout

Every screen and sheet has two left edges. Cards start at `Depth.pageMargin`, 16 points in. Text and buttons on paper start at `Depth.paperMargin`, 20 points in. From a card to the next heading is 25 points, in every list and form.

| Helper | Use |
| --- | --- |
| `.paperHeader()` | A section's label. Set the words with `SectionHeader`, and a button beside them with `.headerActionStyle()` |
| `.paperFooter()` | The note under a card, closer to that card than to the next one |
| `.paperRow()` | A List row of text or a button on paper, such as the big number |
| `.raisedSection()` | On every section of a grouped List or Form, which otherwise adds a margin of its own |
| `.bottomBar { }` | The main button when it stays on screen, on paper. What scrolls fades out just before the button |
| `.halfHeightSheet()` | A sheet that opens at half the screen, and at full height with accessibility text sizes |

## Components

Use these rather than building the same thing again.

- `PrimaryButtonStyle`: full width, a slab of ink with gentle corners that sinks when pressed. It lies flat while disabled. Use it once per screen.
- `QuietButtonStyle`: hairline outline, for a secondary action next to a primary one.
- `BalanceStatement`: a balance written big, words above the figure, with other currencies as quiet lines below. `NetPositionHero` puts it at the top of Groups and Friends. `DirectionAmount` is the small one, for a row.
- `ExpenseRowView`: an expense in any list, in a group, with a friend or in Search.
- `.namedInBar()`: the bar title of a group, a friend or an expense. A name too long for one line takes two smaller ones.
- `PersonSwitch`: a person in a list of who is in a split or who paid. `PeopleChips` are only for who had an item.
- `.labelStyle(.cardRow)`: an icon and words in a card's row, so the words of every row line up.
- `RowChevron`: the mark at the end of a row that opens a screen, a menu of actions or a menu of values.
- `EmptyStateView`: a screen with nothing on it. `GroupPaperNote` is one line for an empty part of a screen, and `NothingMatchesNote` adds "Clear Filters" to it.
- `UndoBanner`: what happened and the one button that takes it back.
- `CurrencyPicker`: the one currency list, with the current choice at the top.
- `GroupGlyph`: a group's symbol or cover photo.
- `ShareStrip`: a thin bar of people's colors, and the app's one recurring mark. It replaces gradients as a group's identity. Under a big number each person is as wide as their amount.
- `AvatarView`: a small solid disc. A person's color goes on avatars and strips, never on large surfaces.

## Depth

Paper is the bottom level, cards sit on it, and system glass floats above both. `Shared/Design/CardSurface.swift` holds every value. Corners come from three sizes only: `Depth.cardRadius` for cards and raised rows, `Depth.controlRadius` for buttons, tiles and fields, and `Depth.thumbnailRadius` for photos. Chips, such as a reaction or the period menu, are capsules, and chart bars have 2 point corners.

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

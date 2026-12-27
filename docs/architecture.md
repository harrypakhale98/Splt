# Architecture

## Goals

1. Free to build, run and use forever. No paid backend, no paid SDK.
2. Feels like an app Apple would ship. Standard SwiftUI controls and Liquid Glass chrome.
3. Correct money math. Every amount is an integer in minor units.
4. Works offline first and syncs when it can.

## Layers

```
Views  ->  Stores (Observable)  ->  Repository  ->  SwiftData  <->  Sync (CKSyncEngine)
                      |
                      +-> SpltCore (pure logic, no UI, no storage)
                      +-> Intelligence (on-device models)
```

### SpltCore

A Swift package with no dependencies. It holds:

- `Money` and currency minor-unit rules
- Split strategies: equal, exact, percent, shares, adjustment, itemized
- A largest-remainder allocator so splits always add up to the total
- Balance calculation and debt simplification
- Parsing helpers that the app can unit test without a simulator

### Data

SwiftData is the local source of truth. A repository protocol hides it from the views so tests can use an in-memory store.

### Sync

Sync is built on `CKSyncEngine`.

- Each group is a record zone. Groups you create live in your private database.
- Inviting shares the zone with a `CKShare` that anyone with its link can join. The link travels inside one Splt invite link, and the owner sets who can join in the system sharing sheet (Manage Access). Accepted groups appear in the shared database.
- People without the app are placeholders inside a group. Whoever joins is asked which one they are while a placeholder is waiting, whichever link they opened. Picking one claims it, or they join as someone new. The claim writes their iCloud user on the name, so nobody else can take it and other phones let the name go. A join link is read from iCloud first and joins nothing until the person says yes. One that fails for a reason that can pass is kept on the phone to try again.
- Who has joined a group comes from its `CKShare`. Each phone keeps the accepted participants it read, per zone, in its own sync metadata. They are never synced or put in a Splt backup file, and they are cleared when the iCloud account changes. `MemberStatus` turns a person and that reading into joined, not on Splt, hasn't joined yet or unknown, and every screen asks `services.memberStatus` for it. Only the group owner's phone can tell that someone hasn't joined, so other phones show nothing for them. On the owner's phone, someone the share does not list who has a change of their own in the group's activity (`MemberActivity`) is unknown, not hasn't joined yet. Only changes made since this share was made count, and the reading keeps the share's date for that. The activity is read from the store when a group's share or records change, and is never saved.
- Conflicts resolve per record, last writer wins, so concurrent edits to one record can lose a change. The phone whose change lost says so on the expense or payment, also when its change to an expense had already been sent and was replaced later (`SyncConflictNotes`). Expenses are soft deleted so history is kept.
- A group someone else shared that goes from a phone, without the person leaving it, is remembered by name in `TakenAwayGroupsStore` so the app can say so once. The list is kept on that phone only.
- `SyncStatus` says Up to Date only when nothing waits to be sent. Changes that keep waiting show Waiting to Send. When groups are kept only on the phone, Up to Date says that some groups or expenses are only on this iPhone. The hidden group behind a friend counts only while it holds an expense or payment that is not deleted. The coordinator reads those groups again when the balance cache's mark for them changes, not with every batch.
- Change notifications use CloudKit subscriptions, which cost nothing.
- Phones in one group can run different app versions, and each reads the same records. An older version can't read a `SplitDefinition` case it doesn't know, so the expense drops out of its balances. To add a new kind of split, never write it into `split`. Put it in a new field, such as `splitV2`, and keep writing the same split as exact amounts into `split`. Newer versions use `splitV2` only while its amounts still match `split`. If an older phone edited the expense, `split` wins. Add the field to `Config/CloudKitSchema.ckdb` and deploy the schema before you ship the release.

`Splt/Data/Sync` holds the data side of sync: change tracking, the merge policy and the payloads. `Splt/Sync` holds the transport: the engine, CloudKit and sharing.

Sync sits behind a protocol. Builds without the iCloud entitlement use a no-op engine, so the app runs fully offline in the simulator and in CI.

### Backup and spending

Backup lives in `Splt/Data/Backup` and `Splt/Features/Settings`. It writes everything to one file and restores it later. Spending lives in `Splt/Features/Spending`. It charts your share over the last 12 months, and a group has its own Spending tab.

### Intelligence

Everything runs on the device.

| Feature | Framework |
| --- | --- |
| Quick add ("dinner 60 with Sam and Priya") | Foundation Models |
| Receipt scanning and line items | VisionKit and Vision |
| Cleaning up scanned item names | Foundation Models |
| Spending recap and plain-language search | Foundation Models |
| Category suggestions | Foundation Models, Natural Language |
| Voice entry | Speech |
| Siri and Shortcuts | App Intents |
| Search in Spotlight | Core Spotlight |
| Comment translation | Translation |

Each feature degrades quietly when the model is unavailable.

Receipt scanning reads the full-size photo. It cuts the receipt out of the photo and squares it up, the way the document camera does. It reads a long receipt in overlapping square bands, because Vision shrinks a tall page until its print is too small to read. When a reading doesn't add up, it also reads the whole photo and keeps the better result. `Tools/ReceiptBench` measures accuracy on the Mac, against made-up receipts or real photos with their right answers.

`Tools/CaptureBench` does the same for payments read from texts and screenshots into To Split, and `Tools/TextBench` for quick add, search and categories. Each scores the app's own code against cases with known answers, and keeps cases it was never tuned on apart. Anything the readers are unsure of is left blank or flagged rather than guessed.

Every reader looks currency signs up in one table, `Shared/Inbox/CurrencySign.swift`. "$" and "Rs" mean the person's own currency when theirs is written that way, and a code written beside them decides. In quick add and search, an amount with a sign the table doesn't have is left blank.

### Exchange rates

Fetched from the free ECB-backed Frankfurter API, cached on the device, and always optional. The rates saved last time answer until new ones load, and the widget and the screens that rank currencies follow when they do. A group can pin a fixed rate for a trip, typed in by hand, and a pinned rate always wins.

## Targets

| Target | Role |
| --- | --- |
| `Splt` | iOS app |
| `SpltTests` | Unit tests |
| `SpltUITests` | UI tests |
| `SpltWidgets` | Your Balance widget (small, medium, Lock Screen), To Split widget (Lock Screen count; Home Screen medium list with a Mine button), Add Expense and Split Last Payment controls. It can't open the store, so it reads `Shared/Inbox`, the `ToSplitSnapshot` and the `BalanceWidgetSnapshot` the app saves (`BalanceWidgetPublisher` after every save and sync), and draws with `Shared/Design` and `Shared/Balance` |
| `SpltShare` | Share extension that reads a payment from a screenshot or text |
| `SpltKit/SpltCore` | Shared logic package |

Siri and Shortcuts work through App Intents inside the app target. While the Face ID lock is on they are offered no friend or group names (after Face ID, an answer still says which one), and a shortcut saved with one keeps its id, so it still runs for the right one. A shortcut whose group or friend can't be found any more fails and says so. Only one with nothing chosen uses the group you used last.

### To Split

Payments caught by Shortcuts automations (Wallet, Message, Email), the share extension or Siri wait in To Split, at the top of Activity. Everything lives in `Shared/Inbox`, a JSON file in the `group.com.harrypakhale.splt` app group that the app and both extensions read and write through `NSFileCoordinator`. It never syncs. `LogPaymentIntent` runs without Face ID, because Wallet runs it at the checkout, often on a locked phone, and it only adds to the inbox. The app (`Splt/Features/Inbox`) decides how loudly to ask about each payment, which group it goes to, when to nudge, the evening summary and the trip wrap-up. Before it adds a payment as an expense, it looks for one you already added by hand (`AlreadyAdded`) and asks. A payment read with only a day keeps that (`hasTime`), and only its day is shown. A payment marked Mine stays under Marked Mine for 30 days, where it can be put back. The app also saves trip wrap-ups before they open, each with its opening time, so the widget shows one on time while the app is closed. What it saves for the widgets follows the store in the background too, after a silent push or a Siri add, and names no group, friend or trip while the Face ID lock is on. The share extension can't read the app's settings, so the app copies the Default Currency to the app group for it. What a "$" or a bare number means in a text or screenshot still goes by the iPhone's region.

The form, To Split and Siri add an expense by the same rules: `LastUsedStore` holds the group used last and the currency used last in each group, and only a group's members share the cost. All three remember the group. Only the form remembers the currency, because only there do you see it before saving.

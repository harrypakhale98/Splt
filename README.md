# Splt

[![CI](https://github.com/harrypakhale98/Splt/actions/workflows/ci.yml/badge.svg)](https://github.com/harrypakhale98/Splt/actions/workflows/ci.yml)

Split costs with friends and groups on iPhone.

[Get Splt on the App Store](https://apps.apple.com/app/splt-split-bills-expenses/id6832841859). See [splt-app.com](https://splt-app.com/).

Splt is free forever: no daily limit on expenses, no ads, no account and no subscription. Groups sync through iCloud, and the smart features run on the device. There is no Splt server.

<table>
  <tr>
    <td><img src="website/images/shots/1-groups.webp" width="180" alt="Groups: your overall balance across every group, then a trip you owe in and an apartment you're owed in"></td>
    <td><img src="website/images/shots/2-orbit.webp" width="180" alt="A trip's balances as an orbit: six people in a ring, with lines for who owes whom"></td>
    <td><img src="website/images/shots/3-split-bar.webp" width="180" alt="A new expense split equally between six people on a bar of their colors, with handles to drag"></td>
    <td><img src="website/images/shots/6-settle.webp" width="180" alt="Settle Up: one total, then each payment with who pays whom and how much"></td>
  </tr>
  <tr>
    <td align="center">Groups</td>
    <td align="center">Balance orbit</td>
    <td align="center">Split bar</td>
    <td align="center">Settle up</td>
  </tr>
</table>

## Features

**Splitting**
- Six ways to split: equally, exact amounts, percentages, shares, adjustments and by item.
- A split bar you drag to set each person's share.
- Any currency per expense, and recurring expenses.
- Quick add from a sentence, typed or spoken, and receipt scanning where each person picks their own items.

**Balances and settling up**
- Group and one-to-one balances, with debts simplified to the fewest payments.
- A balance orbit that draws who owes whom.
- Settle up in full or in part. Splt never moves money.
- Reminders you share as a message, and a balance link that opens in any browser for friends without an iPhone. They can send an expense or payment back, and you check it before it goes in.

**Catch Payments**
- A Shortcuts automation, a bank text or a screenshot adds a card payment to a To Split list.
- Payments stay on the device and split into a group with a swipe.
- Widgets and Controls show what's waiting and open Add Expense in one tap.

**Groups and data**
- Invites by link or QR code, a default split and a cover photo for each group.
- Spending charts for your share over the last 12 months, and a full edit history on each expense.
- Export as CSV, PDF or JSON, import a CSV from another app, and back up to a file you can restore.

**Privacy**
- No account and no Splt server. Each group is stored in the iCloud of whoever made it.
- Smart features run on the device.
- An optional Face ID lock that also keeps names and amounts out of notifications, Spotlight and widgets.

## Build

You need Xcode 27.2 or later and iOS 26 or later.

```sh
git clone https://github.com/harrypakhale98/Splt.git
cd Splt
open Splt.xcodeproj
```

Pick the Splt scheme and an iPhone simulator, then run. The simulator works fully offline, without sync. To sync through iCloud on a real device, follow [docs/sync.md](docs/sync.md).

## Tests

The money, split and balance logic lives in a Swift package and tests without a simulator:

```sh
cd Packages/SpltKit && swift test
```

The app tests run from the Splt scheme on a simulator. All the build and test commands, the folder layout and the project rules are in [docs/development.md](docs/development.md).

## More

- [Website](https://splt-app.com/), [support](https://splt-app.com/support) and [privacy](https://splt-app.com/privacy)
- [How the app is built](docs/architecture.md), [the design rules](docs/design.md) and [how to work on it](docs/development.md)
- To report a security problem, see [SECURITY.md](SECURITY.md)
- Bug reports and ideas are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md)

## License

Copyright (c) 2026 Hardik Pakhale. All rights reserved. The source is public so you can read it, but it is not open source: you may not copy, modify, redistribute or build another app from it. See [LICENSE](LICENSE).

# Splt

[![CI](https://github.com/harrypakhale98/Splt/actions/workflows/ci.yml/badge.svg)](https://github.com/harrypakhale98/Splt/actions/workflows/ci.yml)

Split costs with friends and groups on iPhone.

Splt is free forever: no daily limit on expenses, no ads, no account and no subscription. Groups sync through your own iCloud, and the smart features run on the device. There is no Splt server.

<table>
  <tr>
    <td><img src="website/images/shots/1-groups.webp" width="180" alt="Groups: your overall balance across every group, then a trip you owe in and a flat you're owed in"></td>
    <td><img src="website/images/shots/2-orbit.webp" width="180" alt="A trip's balances as an orbit: six people in a ring, with lines for who owes whom"></td>
    <td><img src="website/images/shots/3-split-bar.webp" width="180" alt="A new expense split equally between six people on a bar of their colors, with handles to drag"></td>
    <td><img src="website/images/shots/6-settle.webp" width="180" alt="Settle Up: one total and the fewest payments that settle the whole group"></td>
  </tr>
  <tr>
    <td align="center">Groups</td>
    <td align="center">Balance orbit</td>
    <td align="center">Split bar</td>
    <td align="center">Settle up</td>
  </tr>
</table>

## What it does

- Groups and one to one balances, with debts simplified to the fewest payments.
- Six ways to split: equally, exact amounts, percentages, shares, adjustments and by item.
- A balance orbit that draws who owes whom, and a split bar you drag to set the shares.
- Any currency per expense, and recurring expenses.
- Quick add from a sentence, by typing or by voice, and receipt scanning. Receipt photos sync through iCloud, and each person can pick their own items.
- Settle up in full or in part. Splt never moves money.
- Reminders you share as a message, and a balance link that opens in any browser for friends without an iPhone. They can send an expense, a payment or the items they had on a receipt back as a link, and you check it before it goes in.
- Spending charts for your share over the last 12 months, and a default split and a cover photo for each group.
- Invites by link or QR code, and export as a spreadsheet (CSV), PDF or JSON.
- Your Balance widget: where you stand with everyone, and the friends you have the most money with, on the Home Screen or Lock Screen. Hidden while the Face ID lock is on.
- Catch Payments: a Shortcuts automation, a bank text or a screenshot adds a card payment to a To Split list on Activity. It stays on the device, never syncs, and splits into a group with a swipe. A To Split widget counts what waits on the Lock Screen, and on the Home Screen lists it and marks a payment as yours without opening the app. Controls open Add Expense or the last payment.
- Import a CSV export from another app, and back up everything to a file you can restore.
- A light, dark or system appearance switch, and a full edit history on each expense.
- An optional Face ID lock, which also keeps names and amounts out of notifications and Spotlight.

## Build

You need Xcode 26 or later and iOS 26 or later.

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

The app tests run from the Splt scheme on a simulator.

## More

- [Website](https://splt-app.com/), [support](https://splt-app.com/support) and [privacy](https://splt-app.com/privacy)
- [How the app is built](docs/architecture.md) and [the design rules](docs/design.md)
- To report a security problem, see [SECURITY.md](SECURITY.md)

## License

Copyright (c) 2026 Hardik Pakhale. All rights reserved. The source is public so you can read it, but it is not open source: you may not copy, modify, redistribute or build another app from it. See [LICENSE](LICENSE).

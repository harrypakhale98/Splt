# Receipt bench

Scores the receipt scanner against receipts whose right answers are known. It builds the app's own scanner sources into a Mac tool, and the Mac reads text with the same Vision engine as the phone. The simulator can't run Vision dependably, so this is where scanner accuracy gets measured.

```sh
Tools/ReceiptBench/run.sh score Tools/ReceiptBench/Samples
```

It prints each receipt that fails and what went wrong, then a summary. The line to watch most is **Wrong, but said it adds up**. Those are scans that are wrong and show no warning, and it should stay at 0.

## Real receipts

Put photos in `Tools/ReceiptBench/Samples`. Git ignores that folder, since receipts carry card digits and addresses. Next to each photo goes an answer file with the same name, such as `cafe.jpg` and `cafe.json`, written from the paper:

```json
{
  "currency": "USD",
  "locale": "en_US",
  "merchant": "Cafe Roma",
  "date": "2026-11-28",
  "items": [
    { "name": "Latte", "amount": "4.50" },
    { "name": "Coupon", "amount": "-1.00" }
  ],
  "subtotal": "3.50",
  "tax": "0.29",
  "tip": "1.00",
  "total": "4.79",
  "notes": "crumpled"
}
```

- Amounts are text, as printed. An item's amount is its line total, and a discount is negative.
- `tax` includes service and delivery fees printed after the subtotal, since the split treats them the same way.
- A receipt shot in several photos lists them in order: `"pages": ["long-1.jpg", "long-2.jpg"]`.

`run.sh read <photo>` prints what the scanner reads, and `run.sh lines <photo>` prints the raw lines Vision returns with their positions.

## Made-up receipts

`run.sh make <folder> [count] [seed]` draws test receipts with their answer files. They include whole-receipt phone photos at different distances and slight tilts, and tight document scans from 6 to 60 items. They catch regressions, but only real photos show how the scanner does on crumpled paper, faded ink and odd layouts.

`score <folder> --before` reads photos the way the app did before 2026-12-04, shrunk to 2,000 pixels. To compare against older scanner code, check out that commit in a worktree, copy `main.swift` and `run.sh` into it, and run there.

# Capture bench

Scores how payments are caught for To Split: bank texts and receipt emails through the text reader, screenshots through the screenshot reader, and repeats of one payment through the inbox. It builds the app's own `Shared/Inbox` sources into a Mac tool, and the Mac reads text with the same Vision engine as the phone.

```sh
Tools/CaptureBench/run.sh all
```

It prints each case that fails and what went wrong, then a summary. The line to watch most is **wrong amount or currency**. Those are payments caught with the wrong money and no warning, and it should stay at 0. A missed payment is better than a wrong one: the person can still add it by hand.

- `run.sh texts` reads the bank texts and receipt emails.
- `run.sh shots [--show]` draws iPhone screenshots (Wallet, bank apps, the Lock Screen, Messages, Mail, payment apps) and reads them. `--show` prints what Vision read for every one.
- `run.sh dupes` catches a payment from Wallet, a text and a screenshot, and checks it is kept once, and that two real payments that look alike are both kept.
- `run.sh photos <folder>` reads receipt photos that have answer files, as the share extension does. Draw some with `Tools/ReceiptBench/run.sh make <folder> 24`.

Every case is made up, so nothing here carries real card or account details. The build goes to `$TMPDIR/splt-capture-bench`, and so do the drawn screenshots.

## Fresh cases

Cases in `freshTextCases`, `freshShots()` and the dupes marked fresh were written after the rules were tuned, and are scored on their own. They say how the rules do on text they haven't seen. When you change the rules, add new fresh cases rather than tuning on these.

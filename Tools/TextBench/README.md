# Text bench

Scores how the app reads typed and spoken text: quick add notes, search questions and category titles. It builds the app's own sources into a Mac tool. The Mac has the same on-device model as the phone, so the model runs here too.

```sh
Tools/TextBench/run.sh qa qam search searchm cat catm
```

| Mode | What it scores |
| --- | --- |
| `qa` | 188 quick add notes in six locales, rules only |
| `qam` | The same notes with the rules and the on-device model |
| `fresh`, `freshm` | Notes that were never tuned on, without and with the model |
| `search`, `searchm` | 50 search questions with the rules, and the model's reading of them after its checks |
| `cat`, `catm` | 66 titles from the keyword table, and with the model and the word embedding |

Add `-v` to print every note that is not fully right.

`run.sh note "<text>" [locale] [-m]` reads one note instead of scoring, and prints the normalized text and the draft. The locale is `en_US` unless you name one. `-m` uses the on-device model along with the rules, and goes after the locale.

Each note is filled in the way the form fills it, then each field is scored:

- **right**: what the note says.
- **flagged**: not placed, but shown to the person, such as a name that fits two people.
- **left blank**: not filled in.
- **SILENTLY WRONG**: filled in wrong with no warning. This is the number to watch, and it should stay at 0.

A note counts as whole right only when its amount, people, payer and split are all right.

## Adding notes

Notes live in `main.swift`. Each has the text, the locale, the right amount as text and, when the note says so, the people, the payer and the split. Amounts are text, so nothing is ever a floating point number. Leave `amount` nil when the right answer is to leave it blank. Put new notes in `freshCases` first, run the bench, and only move them to `qaCases` once a fix has been made for them, so `fresh` keeps measuring wording nobody tuned on.

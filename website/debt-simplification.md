---
title: "Debt Simplification: Settle in the Fewest Payments"
description: How simplifying debts works. Net balances, why a group never needs more than one payment fewer than its size, and why the true minimum is hard.
permalink: /debt-simplification
guide: true
published: 2026-12-08
updated: 2026-12-08
---
# Debt simplification

After a trip or a month of shared bills, a group can end up with a tangle of small debts. Debt simplification replaces them with the fewest payments that leave everyone settled up. Here's how it works, step by step.

## Step 1: Net balances

Forget who owes whom for each expense. For each person, add up what they paid and take away their share of everything. That one number is their balance.

- A positive balance means the group owes them.
- A negative balance means they owe the group.
- The balances always add up to zero, because every dollar paid is someone's share.

Debts that go round in a circle disappear here. If Sam owes Priya $20, Priya owes Alex $20 and Alex owes Sam $20, every balance is zero, and nobody needs to pay anyone.

## Step 2: Match people who owe with people who are owed

Once you have balances, any list of payments that brings every balance to zero settles the group. The question is how few you need.

A simple method works well: the person who owes the most pays the person who is owed the most, as much as they can. Repeat until every balance is zero. Each payment brings at least one person to zero, so a group of *n* people never needs more than *n* − 1 payments.

## When the simple method isn't enough

Five friends end a trip with these balances:

| Person | Balance |
| --- | --- |
| Sam | owes <span class="figure">$90</span> |
| Priya | owes <span class="figure">$60</span> |
| Alex | is owed <span class="figure">$40</span> |
| Jo | is owed <span class="figure">$50</span> |
| Maya | is owed <span class="figure">$60</span> |
{: .sums .numbers}

The simple method starts with the biggest numbers. Sam pays Maya $60, Priya pays Jo $50, Sam pays Alex $30 and Priya pays Alex $10. That's four payments.

But Priya owes exactly what Maya is owed. If Priya pays Maya $60, Sam can pay Alex $40 and Jo $50. That's three payments.

The trick is to split the group into as many separate circles as possible, where each circle adds up to zero on its own. Each circle of *k* people needs *k* − 1 payments, so more circles means fewer payments.

## Why the true minimum is hard

Finding the best way to split a group into circles is a hard problem. Computer scientists call it NP-hard: no known method is fast for every large group, because the number of ways to split a group grows very quickly with its size.

For everyday groups this doesn't matter. With a dozen people or fewer, a computer can check every split in a moment.

## How Splt does it

[Splt](/) uses both methods. It runs the simple method first. For groups of up to 12 people, it also searches for the split into the most circles, and keeps whichever answer needs fewer payments. Ties are broken the same way every time, so everyone in the group sees the same list. The code is [public](https://github.com/harrypakhale98/Splt/blob/main/Packages/SpltKit/Sources/SpltCore/Ledger/DebtSimplifier.swift), so you can read exactly how it works.

You can turn Simplify Debts off for a group, too. Then each person pays back the people they owe directly, which some groups find easier to follow.

Try it with your own numbers in the [who owes who calculator](/who-owes-who-calculator).

{% include get.html %}

## More guides

- [Who owes who calculator](/who-owes-who-calculator)
- [How to split travel expenses with friends](/split-travel-expenses)
- [Bill split calculator](/bill-split-calculator)

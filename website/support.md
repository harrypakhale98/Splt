---
title: Support
description: Help with Splt, and answers about sharing groups, friends without an iPhone, importing, backups, catching card payments and deleting your data.
updated: 2026-12-20
permalink: /support
---
# Support

To get help, email [support@splt-app.com](mailto:support@splt-app.com) or [open a GitHub issue](https://github.com/harrypakhale98/Splt/issues/new/choose). Issues are public. Say what you did, what you expected and what happened. Leave out names and amounts you would rather keep private. The version number is in Account, under About.

To report a security problem, please do not use an issue. Follow [SECURITY.md](https://github.com/harrypakhale98/Splt/blob/main/SECURITY.md) instead.

{::options toc_levels="2..3" /}

* Contents
{:toc .contents}

## Getting started

### Is Splt really free?

Yes. Every feature is free, and it stays free: no daily limit on expenses, no ads, no account and no subscription. The source code is public, so you can read how it works.

### Do I need an account?

No. Your Apple Account is your identity and there is nothing to sign up for. You can use Splt without iCloud, but then groups stay on your device and cannot be shared with other Splt users.

### Is there an iPad, Mac or Android app?

Splt is made for iPhone. Friends on any phone or computer can see a group's balances with a balance link. It's a snapshot, so it doesn't change after you send it.

### Can I bring my groups from another app?

Yes, if it exports a group as a CSV file. Export the group from that app, save the file to Files, then open Account and choose Import. You can also tap Import at the end of the welcome tour, or on the Groups screen when you have no groups yet. Splt shows what the file holds and lets you match each person to someone you already split with before anything is added.

## Sharing with friends

### Do my friends need Splt?

To share a group and see the same data, yes, and they need iCloud. You can also add someone by name, and they show as Not on Splt yet in the group. If they join later, Splt asks which one they are, so their history carries over.

A friend without an iPhone can still see the balances. Open the group and tap the share button at the top, Share as a Link. The link opens in any browser, on any phone or computer, including Android, and nothing needs to be installed. It shows who pays whom and the recent expenses. It's a snapshot and won't change after you send it, so send a new link when you want them to see newer balances. With Let Them Send Expenses Back on, they can send you an expense or a payment, or pick the items they had on a bill split by item. What they send comes back as a link, and nothing changes until you check it in Splt.

### How do I invite people and see who has joined?

After you create a group, Invite Your Group lists everyone who hasn't joined. Tap Invite Everyone to send one link to the group chat, or Invite next to one person to send a link made for them. When only one person is waiting, the button says Invite and their name. You can also invite from Group Settings.

In Group Settings, someone you added by name shows Not on Splt yet, and a friend who uses Splt but hasn't accepted the group shows Hasn't joined yet. The group screen shows how many have joined, like 2 of 5 joined, until everyone has. Hasn't joined yet shows only on the iPhone of the person who made the group. The count shows there too, and others in the group can see it when everyone who hasn't joined was added by name. Neither shows while iCloud is off.

### Why is sync not working?

Open Account in Splt to see the sync status. Check that you are signed in to iCloud on your device and that you have free iCloud storage. A group someone else shared uses their iCloud storage, not yours. Splt keeps changes on the device and uploads them when it can.

## Everyday use

### How do I catch card payments?

Open Account, then Catch Payments, for the setup steps. In short, a Shortcuts automation for Wallet, or one for a bank text or email with Splt's Log Payment from Text action, hands Splt a shop name and an amount. You can also share a screenshot to Splt. Each one waits in To Split at the top of Activity: swipe right to split it into the suggested group, swipe left for Mine, or tap it to open the filled-in form. Nothing is split until you choose. Payments stay on your iPhone and never sync, and Splt never asks for a bank login.

### How do I lock Splt?

Open Account and turn on Require Face ID, or Require Touch ID on an iPhone with Touch ID. Splt then asks for it when it opens, and again after you've been away for 30 seconds, and keeps names and amounts out of notifications, widgets and Spotlight.

## Your data

### Where is my data?

On your device and in your own iCloud. There is no Splt server, and the developer cannot see your groups. Read the [privacy page](/privacy) for the details.

### Can I move my data out?

Yes. Open a group, then Group Settings, and export it as a spreadsheet (CSV), PDF or JSON. To keep everything at once, make a backup, as below.

### How do I back up everything?

Open Account, then Back Up Everything. Leave Include Photos on to keep your receipt and group photos too; the screen shows about how large the file will be. Tap Make Backup, then Save or Share Backup, and choose Save to Files or another place you trust. The file is named like "Splt Backup 2026-11-10.spltbackup". Splt never uploads it anywhere, so it is only as safe as where you keep it.

### How do I restore a backup?

Open Account, then Restore from Backup, and pick the file, or tap the file in the Files app. Splt shows what the backup holds and what will happen before you confirm.

- Restoring never deletes or changes anything already in Splt. It only adds what is missing.
- A group that is already here, or was deleted here, is skipped, and Splt tells you how many were.
- Every other group comes back as your own new group and syncs to your iCloud. If it was shared, invite the others again. You stay you, and everyone else comes back as a person you added by name, whom you can claim once they join.
- Restoring the same backup again adds nothing.
- A damaged file, or one from a newer version of Splt, is refused and nothing changes. Update Splt and try again.

### How do I delete my data?

Delete a group in its Group Settings. To clear everything Splt has stored in iCloud, see [Deleting your data](/privacy#deleting-your-data).

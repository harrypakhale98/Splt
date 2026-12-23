---
title: Support
description: Help with Splt, and answers about sharing groups, friends without an iPhone, importing, backups, catching card payments and deleting your data.
updated: 2026-12-22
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

A friend without an iPhone can still see the balances. Open the group and tap the share button at the top, Share as a Link. The link opens in any browser, on any phone or computer, including Android, and nothing needs to be installed. It shows who pays whom and the recent expenses. It's a snapshot and won't change after you send it, so send a new link when you want them to see newer balances. With Let Them Send Expenses Back on, they can send you an expense or a payment, or pick the items they had on a bill split by item. What they send comes back as a link. Open it on the iPhone that made the balance link, within six months of sharing that link. No other iPhone can add it. Nothing changes until you check it in Splt.

### How do I invite people and see who has joined?

These steps are for Splt 1.7 and later. To see your version, open Account and look under About. Earlier versions have Link or QR Code and Invite with iCloud in Group Settings instead of Invite People and Manage Access.

Open Group Settings and tap Invite People. It makes one link for anyone, and you can send it, copy it or show it as a QR code. You don't have to add people by name first. Someone you did add picks their name when they open the link, and keeps everything already added for them. If they tap Not Now, they have still joined. They can open the invite again to pick their name.

To invite one person, tap Invite next to them in Group Settings. That link is made for them. On a friend's page, tap Not on Splt yet · Invite. It shows for anyone you added by name who hasn't joined yet.

After you create a group, Invite Your Group lists everyone who hasn't joined. Tap Invite People to send one link to the group chat, or Invite next to one person. When only one person is waiting, the button says Invite and their name.

Anyone who has an invite link can join with it, even one made for someone else, and can see the balances and recent expenses inside it without joining. Send it only to people you trust. See [Invite links](/privacy#invite-links).

In Group Settings, someone you added by name shows Not on Splt yet, and a friend who uses Splt but hasn't accepted the group shows Hasn't joined yet. The group screen shows how many have joined, like 2 of 5 joined, until everyone has. Hasn't joined yet shows only on the iPhone of the person who made the group. The count shows there too, and others in the group can see it when everyone who hasn't joined was added by name. Neither shows while iCloud is off.

### How do I stop people joining, or remove someone?

If you shared the group, open Group Settings and tap Manage Access. There you can choose who can join, remove people or stop sharing. Letting only invited people join also removes everyone who joined with a link. Only the person who shared the group has Manage Access.

To remove someone who has joined, do both of these:

- **Remove** takes them off the member list. In Group Settings, swipe left on their name and tap Remove. They need to be settled up and not part of a recurring expense. After this they can still see and change the group.
- **Manage Access** ends their access. Remove them there too. If you didn't share the group, ask the person who did.

While the group's link is open, someone you removed can join again with an invite link they already have. To stop that, let only invited people join in Manage Access. That also removes everyone else who joined with a link, so invite them again there.

Someone who hasn't joined has no access to end, so Remove is enough. If you sent them an invite link, they can still join with it until you let only invited people join.

An invite link you already sent still shows the balances inside it. That can't be taken back.

### How do I leave, delete or archive a group?

All three are at the bottom of Group Settings. You see Leave Group or Delete Group, never both.

- **Leave Group** is for a group someone else shared with you. You stop seeing it, and the others keep it. You can't leave while you owe money, are owed money or are part of a recurring expense. Settle up first, and change or delete the recurring expense.
- **Delete Group** is for a group of your own. It removes the group, with every expense and payment, for everyone in it. This can't be undone. You can't leave a group you shared. To keep it just for you, stop sharing in Manage Access, in Group Settings. The group then goes from everyone else's iPhone and stays on yours.
- **Archive Group** is for anyone in the group, and it puts the group away for everyone. The group moves to Archived, at the bottom of Groups. Nothing is deleted and its balances still count, but its recurring expenses pause. Restore Group brings it back for everyone.

### Why is sync not working?

Open Account in Splt to see the sync status. Check that you are signed in to iCloud on your device and that you have free iCloud storage. A group someone else shared uses their iCloud storage, not yours. Splt keeps changes on the device and uploads them when it can.

## Everyday use

### How do I catch card payments?

Open Account, then Catch Payments, for the setup steps. In short, a Shortcuts automation for Wallet, or one for a bank text or email with Splt's Log Payment from Text action, hands Splt a shop name and an amount. You can also share a screenshot to Splt. Each one waits in To Split at the top of Activity: swipe right to split it into the suggested group, swipe left for Mine, or tap it to open the filled-in form. Nothing is split until you choose. If a payment looks like an expense you already added, Splt asks first. Choose Already Added to match it to that expense, or Split Anyway to add it as a new one. Payments stay on your iPhone and never sync, and Splt never asks for a bank login.

### What is Everything Else in To Split?

These are payments Splt keeps but doesn't ask you about. Tap Everything Else, below the other payments, to see them. You can still split them or choose Mine. A payment goes there when:

- it has been waiting for more than a week,
- the same shop charged you the same amount at least 20 days apart, like a subscription, or
- the shop is muted.

### How do I mute or unmute a shop?

Swipe left for Mine on two payments from the same shop. If you have never split a payment from there, Splt mutes the shop and says it won't ask about it again. Tap Undo to take that back. Later, open Marked Mine in To Split and tap Put Back next to the payment. It lists what you marked Mine in the last 30 days. Choosing Mine from the widget or a notification counts too, but only a swipe in the app mutes a shop. Payments from a muted shop still arrive, under Everything Else, without a notification.

To unmute a shop, open Account, then Catch Payments, and tap Unmute next to it. Splitting a payment from the shop unmutes it too.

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
- A group that is already here is skipped, and Splt tells you how many were.
- A group you deleted here comes back as a new copy.
- Every group that comes back is your own new group and syncs to your iCloud. If it was shared, invite the others again. You stay you, and everyone else comes back as a person you added by name, whom you can claim once they join.
- Restoring the same backup again adds nothing, unless you have deleted one of its groups since.
- A damaged file, or one from a newer version of Splt, is refused and nothing changes. Update Splt and try again.

### How do I delete my data?

Delete a group in its Group Settings. To clear everything Splt has stored in iCloud, see [Deleting your data](/privacy#deleting-your-data).

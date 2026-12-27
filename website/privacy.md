---
title: Privacy Policy
description: Splt doesn't collect your data. There is no Splt server, no account and no analytics. Groups stay on your iPhone and in the iCloud of whoever made them.
updated: 2026-12-26
permalink: /privacy
---
# Privacy Policy

Last updated: December 2026
{: .updated}

Splt doesn't collect your data. There is no Splt server, no account and no analytics. The one outside service it talks to is a free exchange rate lookup, described below.

{::options toc_levels="2" /}

* Contents
{:toc .contents}

## At a glance

| What | Where it's kept | Who can see it |
| --- | --- | --- |
| Groups, expenses, payments and comments | Your iPhone, and the iCloud of whoever made the group | You and the people in that group |
| Receipt and group photos | The same, with their expense or group | The same |
| Card payments you catch | One file on your iPhone. They never sync | Only you |
| Balance links | Inside the link itself | Whoever you send it to |
| Invite links | Inside the link itself | Anyone who has the link, without joining |
| An invite Splt couldn't open yet, in versions after 1.7 | Your iPhone, for up to a week. It never syncs | Only you |
| Backups | A file you save | Whoever can open where you keep it |
| Exchange rate lookups | Not kept. A currency code and a date go to Frankfurter | Frankfurter sees your IP address |
| This website | Nothing. No cookies or analytics | GitHub Pages sees your IP address. On iPhone and iPad, Apple does too, for its App Store banner |
{: .glance}

## Where your data lives

- On your iPhone, in the app's own storage, and in that iPhone's backup if you back it up.
- In your own iCloud, if you are signed in to iCloud. Splt uses Apple's CloudKit to keep your devices in step and to share a group with the people you invite. A group you made is kept in your iCloud and counts against your storage, including what others add to it. We can't see it.
- In someone else's iCloud, if they shared the group with you. The whole group is kept there, with what you add to it, and counts against their storage, not yours. It stays there after you leave.

If you turn iCloud off, Splt keeps working and keeps everything on the device.

## Who can see a group

You and the people who join that group. You invite people with an invite link, which you send, copy or show as a QR code. Anyone who has an invite link can use it to join, even one made for someone else, so send it only to people you trust. Anyone in the group can send one while the group's link is open. An invite link also shows a snapshot of the group to anyone who opens it in a browser, without joining. See [Invite links](#invite-links).

If you shared the group, you can change who can join, remove people or stop sharing with Manage Access, in Group Settings. In version 1.7 and earlier, it's called Invite with iCloud. Letting only invited people join closes the group's links, and also removes the people who joined with one. Taking someone who has joined off the member list doesn't end their access. Only Manage Access does, and they can join again with an invite link until you let only invited people join. Closing a link stops people joining with it, but anyone who already has an invite link can still see the snapshot inside it.

People who join can see the group's members, expenses, payments, comments, receipt photos and cover photo, and which receipt items each person picked. Everyone in a group can add, change and remove what is in it.

They may also see your iCloud name, the one on your Apple Account. When you join a group, or share one of yours, iCloud can give that name to the others in the group. Splt shows it on their iPhones until the name you chose in Splt reaches them. If you never chose one, they keep seeing your iCloud name, unless you joined as a name someone had added for you. Then they see that name. Before you join from a Splt invite link, Splt says this and asks first. A plain iCloud link is opened by your iPhone, which asks in its own words.

In versions after 1.7, Splt reads an invite from iCloud before it asks you to join. So anyone who opens a group's invite in Splt can see two things before they join: the name the group had when it was shared, and the iCloud name of the person who shared it. That is so even if someone else in the group sent the invite.

In versions after 1.7, when you join as a name someone added for you, Splt writes your iCloud user id on that name in the group, to show that it's taken. If other groups shared with you have the same name, it's written there too, unless someone else joined as it there. The id is a code from iCloud, not your name or email address. Splt already keeps it with your own name in each group you're in.

An email address or phone number that you pick from Contacts, or type in Edit Friend in versions after 1.7, isn't shared with the group. It stays on your device unless you use it to send them an invite, pay them with a payment app or save a backup.

Version 1.7 and earlier have two more ways to invite. Invite with iCloud sends an invitation to the people you choose. Unless the group's link is open, only they can join with it. Link or QR Code gives the group's iCloud link on its own, which anyone who has it can use to join. Those versions also have an invite link and QR code in New Friend, for adding you as a friend. They carry the name you type, and anyone who has them can read it. In version 1.6 and earlier, they also carry the id Splt uses for you on your iPhone.

## What Splt doesn't do
{: #what-splt-does-not-do}

- It doesn't track you or use an advertising identifier.
- It doesn't include ads, analytics or crash reporting from other companies.
- It doesn't send your groups, people, amounts, notes or photos anywhere but iCloud, and from there only to your own devices and the people in that group.
- It doesn't read your contacts. When you add someone from Contacts, the system picker hands Splt only the people you choose.

## Exchange rates

Splt looks up exchange rates from Frankfurter (api.frankfurter.dev), a free service that publishes European Central Bank reference rates. So rates are ready when an expense is in another currency, it fetches the latest rates for your groups' currencies about twice a day. It can do that when you use Splt, and when something wakes Splt in the background, such as a payment it catches or a change from iCloud. It also fetches a past day's rates when you date an expense in the past. Spending also fetches the rates on the days you shared costs in other currencies, so it can show them in your currency. The request holds a currency code and sometimes a date. It holds no account, no identifier and nothing about your groups. Like any web request, it shows your IP address to that service. Rates are cached on the device. A rate you pin for a group is used for that pair instead of the looked-up one.

## Features that use the device

- **Camera.** Receipts are scanned on the device with Apple's frameworks, and the text is read there too. A receipt photo you keep with an expense syncs through iCloud with that expense, so your other devices and everyone in a shared group can see it. A group's cover photo syncs the same way. With iCloud off, photos stay on the device.
- **Photos and files.** When you attach a receipt from your photo library or import a CSV file from another app, the system picker hands Splt only the photo or file you choose. When you save a trip recap or a receipt image from the share sheet, iOS asks whether Splt may add photos to your library. That lets Splt add the image, not see the photos already there.
- **Microphone and speech.** Voice entry is turned into text on the device.
- **Face ID.** The lock is off until you turn on Require Face ID in Account. iOS checks your face or passcode and tells Splt only whether it matched. Splt never sees or stores your face data.
- **Smart entry and suggestions.** These use Apple's on-device language model when it is available.
- **Translation.** Comments are translated with Apple's system translation.
- **Notifications.** A reminder you set for yourself is a local notification that Splt schedules on your device. A reminder you send a friend with Remind in Splt is saved, with the amounts they owe you, in the groups you share where they owe you, and syncs through iCloud to everyone in those groups, but Splt shows it only to you and that friend. A notice about a friend's change is built on your device after iCloud wakes the app. Splt has no push server.
- **Your Balance widget.** So the widget can show them whenever you add it, Splt keeps your overall balance and the names and balances of the three friends you have the most money with in storage on your iPhone shared only with Splt's own widgets, and updates it as your balances change. It never leaves the device. iOS hides the amounts and names while the iPhone is locked. While the Face ID lock is on, Splt saves none of it and the widget asks you to open Splt.
- **Spotlight and Siri.** Group and friend names, each group's cover photo, and who is in each group go into the search index on your device so Spotlight and Siri can find them. While the Face ID lock is on, they're left out of that index, and in versions after 1.7, Splt doesn't offer those names to Siri or Shortcuts either. Adding an expense or hearing a balance through Siri needs an unlocked iPhone, and Face ID too while the lock is on. The answer then says the group or friend.
- **Pay with.** When you tap a payment app in Settle Up, Splt opens that app or its website, with the amount, a short note and, if Splt has it, the friend's number or address, where that app accepts them. That is one you picked from Contacts, one you typed in Edit Friend in versions after 1.7, or the one they were invited with in Manage Access, called Invite with iCloud in version 1.7 and earlier. Splt never handles the payment, and what the other app does with it is up to that app.

## Catch Payments

If you set up a Shortcuts automation, Wallet hands Splt a shop name, an amount and a date. A bank text or an email hands Splt its text. That text, or a screenshot you share to Splt, is read on the device for the same three things.

They wait in To Split in one file on this iPhone, shared only with Splt's own widgets and share extension. They never sync, and Splt never keeps the text or the screenshot. The share extension also reads your Default Currency from storage shared only with Splt, so an amount you type in the share sheet starts in it. Only an expense you choose to make from one syncs like any other expense. Payments you split or mark Mine are forgotten after 30 days, and waiting ones after 90, the next time Splt catches, splits or marks a payment, and in versions after 1.7, the next time you open it. If that file can't be read, Splt sets a copy of it aside on this iPhone, and in versions after 1.7 deletes the copy 90 days later. Splt never asks for a bank login.

Splt also remembers, in the same file, each shop you've split or marked Mine: a simplified form of its name, how often you split it or marked it Mine, the group and category you last used, and whether it's muted. It keeps this after the payments are forgotten. In versions after 1.7, while a shop is muted, Splt also keeps its name as written. That goes when you unmute the shop or split a payment from it.

On the Lock Screen, the To Split widget shows only how many payments are waiting, and the controls show nothing. The Home Screen To Split widget also lists the newest payments with their shop, amount and the group or friend Splt suggests. When a trip has payments to wrap up, it shows the trip's name too. iOS hides those details while the iPhone is locked. Splt keeps the names of those groups, friends and trips in storage on your iPhone shared only with its own widgets and share extension. While the Face ID lock is on, the widget shows only the count, and in versions after 1.7, Splt saves none of those names there. All of it is worked out on your device.

## Exports

Exporting a group as CSV, PDF or JSON creates a file on your device. It goes where you send it from the share sheet, and nowhere else.

## Backups

Back Up Everything, in Account, makes one file with your groups, people, expenses, payments, comments and activity, and your receipt and group photos unless you turn Include Photos off. Deleted expenses and undone payments are in it too, while their group is still in Splt. It also holds the email addresses and phone numbers Splt has for people. It holds no iCloud account details. The file is made on your device and goes only where you save or send it from the share sheet. Splt never uploads it anywhere, so keep it somewhere safe and treat it like any file with your finances in it. Restoring a backup reads the file on your device and adds what it holds to your own groups.

## Balance links

Share as a Link, at the top of a group or under its More button, makes a web link for a friend without an iPhone. Packed into the link itself, after the "#", are the group's name, trip dates and currencies, people's names and colors, how much each person has paid, who has left the group, who owes whom, who made the link and when, and, if you leave Recent Expenses on, up to the latest fifty expenses with each one's name, date, total, who paid and each person's share, and the items of any bill split by item with who is on each. When Let Them Send Expenses Back is on, it also marks you and the people who have joined the group in Splt, so the page asks them to pick their items in the app. Where your iPhone can't tell whether someone has joined, it marks them if they use Splt. Browsers never send that part to a server, so the page on this website reads it in the browser and nothing is uploaded. The page loads nothing from any other site and runs no analytics. The link holds no contact details, no account and no id for anyone. It is a snapshot that never changes, and it can't be taken back: anyone who has it can see those names and amounts, so send it only to the people in the group. The page remembers which person you chose, in your browser only.

If you leave Let Them Send Expenses Back on, the link also carries a random reply code. It names no person or group; only your iPhone knows which group, people and expenses it stands for, and it forgets after six months. Anyone who has the link can then fill in an expense or a payment on the page, or pick the items they had on a bill split by item, and the page packs it into a new link the same way, in their browser. Nothing is uploaded: they send that link to you however they like. It says who it's from, but anyone who has the link can choose any name on it, and Splt can't check who sent it. When you open it, Splt shows what it says and changes nothing until you tap the button to add it. Picks are saved the way Pick Your Items saves your own. Turning the switch off leaves the code out, and the page then offers no form.

In versions after 1.7, a code can also end sooner. That happens when your iPhone learns that the group's link was limited to invited people, that sharing stopped, or that someone was removed from the group. It ends the codes in every link you shared for that group before then, both balance links and invites. Splt then won't add what is sent back from them. Someone leaving by themselves doesn't end a code.

## Invite links

Invite for one person and Invite People both make an invite link. In version 1.7 and earlier, Invite People is called Invite Everyone, and the link opens on the same page as a balance link. An invite link carries the same snapshot of the group as a balance link with Recent Expenses on, inside the link after the "#". The QR code leaves the expenses out. It also carries the group's iCloud link, which anyone who has it can use to join, and who the link is for or, in a link for the whole group, who is still waiting to join. For a person added by name, it also carries an id Splt made for that name when it was added, so whoever joins can take the name over. The id is random, or for a name restored from a backup, scrambled from its old id and yours so that neither can be read from it. It names no account, and a name keeps its id in every group you add it to. It carries no id for a friend who is already on Splt. An invite link holds no contact details. Anyone the link is forwarded to can see all of this without joining, and it can't be taken back, so send it only to the people in the group.

In versions after 1.7, invite links start with join.splt-app.com. On an iPhone with a version of Splt after 1.7, tapping one opens Splt. Otherwise a small page there passes the invite on to the page on splt-app.com. The invite stays after the "#", so it isn't sent to a server.

In versions after 1.7, an invite link and its QR code can also carry a reply code, as a balance link does. Let Them Send Expenses Back, on the invite sheet, is on unless you turn it off. While it's on, anyone who has the link can send you an expense, a payment or item picks to check, without joining. As with a balance link, Splt can't check who sent it, and nothing is added until you tap the button. The link then also marks you and the people who have joined, as a balance link does. With the switch off, the invite carries no code.

In versions after 1.7, if Splt can't open an invite, for example because you're offline or not signed in to iCloud, it keeps that invite on your iPhone so you can try again. It holds the group's iCloud link and, for an invite made for someone added by name, that name's id. It never syncs and isn't in the file Back Up Everything makes. Splt drops it when you join or tap Cancel, when another iCloud account signs in, or a week after you last opened it or tapped Try Again. It keeps one invite at a time.

On an iPhone or iPad, tapping "Get Splt, free" on an invite, or Get Splt under its balances, copies the invite to your clipboard, so you can paste it into Splt after you install it. The copy holds the group's iCloud link and, if you're joining as someone added by name, that name and its id. The page sends it nowhere. Splt reads it only when you tap Paste.

## Deleting your data

Deleting a group in the app removes it from your devices and your iCloud. Its receipt photos are removed from a device the next time Splt opens there. If you own a shared group, it is removed for everyone in it. To clear everything Splt has stored in iCloud, open Settings, then your name, then iCloud, then Manage Account Storage, choose Splt and delete its data. Your groups then stay on your devices as local copies. Versions after 1.0.0 don't upload them again. Deleting the app removes what it stored on the device.

A group someone else shared with you is in their iCloud, not yours. Leaving it takes it off your devices. The group, and what you added to it, stays with the others and in that person's iCloud. Clearing your own iCloud data or deleting the app doesn't remove it there either. Only the person who shared it can delete it for everyone.

When you delete an expense or undo a payment, it stops counting, but Splt keeps it so it can be restored. It stays on the phones of everyone in the group and in iCloud, with its receipt photo if it has one, until the group is deleted.

In versions after 1.7, you can delete a friend you share nothing with, such as a group, an expense or a payment. Open the friend, then the menu at the top, and tap Delete Friend. That takes them off your friends list.

## This website

splt-app.com has no analytics, cookies or trackers, and its pages load nothing from other sites. A few pages run small scripts from this site: the split bar on the home page, the calculators and the balance link page. They work only in your browser and send nothing. The one thing kept is which person you chose on a balance link page, in your browser. It is hosted on GitHub Pages, which, like any web host, sees your IP address when you visit. On iPhone and iPad, Safari shows Apple's App Store banner for Splt and gets it from Apple, so Apple sees your IP address too. The App Store links go to Apple, which sees only that you came from splt-app.com.

Invite links made in versions after 1.7 use join.splt-app.com. Its one page passes the invite on in your browser. It has no analytics or cookies and keeps nothing. Its web host sees your IP address when the page opens, but not the invite.

## Children

Splt has no accounts and collects nothing, so there is nothing about children to collect.

## Changes

If this ever changes, the change will be on this page with a new date, and in the project history on GitHub.

## Contact

Email [support@splt-app.com](mailto:support@splt-app.com) or open an issue at [github.com/harrypakhale98/Splt/issues](https://github.com/harrypakhale98/Splt/issues). Issues are public, so use email for a private matter. To report a security problem, see [SECURITY.md](https://github.com/harrypakhale98/Splt/blob/main/SECURITY.md).

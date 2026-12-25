# Sync

Splt syncs through your own iCloud with `CKSyncEngine`. There is no server to run and nothing to pay for: a group is stored in the iCloud of the person who created it and counts against their storage, also for what the people they shared it with add, and CloudKit is free for apps.

Builds without the iCloud entitlement (the simulator, previews, tests, unsigned CI builds) use a no-op engine and run fully offline.

## Turn it on with your own team

1. Open `Splt.xcodeproj`, select the `Splt` target, Signing & Capabilities, and pick your team.
2. Change the bundle identifier to one you own, for example `com.yourname.splt`.
3. Open `Config/Splt.entitlements` and change the container to `iCloud.` plus your bundle identifier. The app reads the container name from the signed entitlements, so this is the only place to change.
4. Build to a real device that is signed in to iCloud. Xcode creates the container and the push entitlement for you.

If you regenerate the project with XcodeGen, `project.yml` already points at the entitlements file.

## Deploy the schema before shipping

CloudKit creates record types on the fly in the Development environment, but TestFlight and App Store builds use Production, which has no types until you deploy them.

1. Open the CloudKit Dashboard, choose the container and stay in Development.
2. Choose Import Schema and pick `Config/CloudKitSchema.ckdb`. It holds every record type and every field the app can write, including the ones it only sets sometimes. Running the app once is not enough, because Development only learns a field the first time a value is saved in it.
3. Under Record Types, check that `Person`, `Group`, `Expense`, `Payment`, `Comment`, `Activity`, `RecurringExpense` and `ItemClaim` are there.
4. Choose Deploy Schema Changes and confirm, then switch to Production and check the same types.

When a release adds a field to `RecordSchema.swift`, add it to `Config/CloudKitSchema.ckdb` too (a test fails until you do), then import and deploy again before the release ships. Deploying only adds, so it is safe to repeat.

Phones that update need nothing from you. An app only keeps the fields it knows, so the first launch of a version that knows more reads every group once more (see How it works). It notices from `RecordSchema` itself, so there is no version number to raise.

No indexes are needed: the app never queries, it only reads zone changes.

## How it works

- Each group is one record zone. Groups you create live in your private database.
- People are copied into every group zone that mentions them, so each group is self contained. Email addresses and phone numbers from Contacts stay on the device and are not in the copy.
- Local edits mark records dirty in the data store. The sync layer turns those into uploads and clears the flag when the server accepts them, so a failed upload is never forgotten.
- Comments, activity rows, recurring expenses and item claims are deleted from iCloud outright. When iCloud says it no longer has one that this phone wants to save, the app fetches changes first. If another phone deleted it, it is deleted here too. If nothing explains it, it is sent again as new.
- Each phone adds the recurring expenses that came due when the app opens. It first asks iCloud what changed, for at most five seconds, so one that was edited or deleted on another phone is not added as it was before.
- When a record changes on two devices at once, the data layer's merge policy keeps one whole version: the later edit wins, a delete beats an older edit, and an undo beats the delete. Changes are not merged field by field, so the other edit to that record is lost. Expenses and payments are soft deleted so history stays.
- The phone whose change lost says so on the expense or payment. For an expense that also holds when the change had already been sent, and a phone that never saw it saved over it later. The phone knows from the expense's edit history: it holds an edit this person typed that the arriving version lacks. When the history cannot tell, it says nothing (see Known limits).
- When a group someone else shared goes from a phone and the person did not leave it, the phone keeps the group's name (`TakenAwayGroupsStore`) and the app tells them once that it is no longer shared with them. The list stays on that phone: it is never synced or put in a Splt backup file. A group that comes back is taken off it. Nothing is kept for a group you left, on this phone or another of yours, for a group of your own, or after the iCloud account changes.
- The sync status under Account says Up to Date only when nothing made on the phone is waiting to be sent. Changes that have waited longer than ten seconds, with no problem the person could fix, show Waiting to Send, and inviting still works. An ordinary send takes a second or two and never shows it. When groups are kept on the phone only (see Known limits), Up to Date says that some groups or expenses are only on this iPhone. It gives no number. The hidden group behind a friend counts only while it holds an expense or payment that is not deleted: adding the first one makes the line show, and deleting the last one takes it away. The phone reads those groups again when something in them changes, not with every batch from iCloud.
- Undo after a swipe in To Split takes the expense back. It is soft deleted like any other, but its rows in Activity are deleted for everyone and no "deleted" row is written, so nobody is told about an expense that was never meant to be there. Deleting an expense any other way still says so.
- The sync engines hand a record over once, and a version of the app drops what it does not know. So after an update that adds a field or a record type, the app reads every group's records again, before it queues anything to send. It tries again until all of them have been read. Without this, the next edit on that phone would clear the new field for everyone.
- Your identity is derived from your iCloud account, so all your devices are the same person in every group.
- Silent pushes from CloudKit wake the app to fetch changes. With Notifications turned on in Account, a change from a friend that arrives in the background becomes a local notification such as "Sam added Dinner in Lisbon". No server is involved.

## Sharing

1. A group's settings have one invite row, Invite People. It opens the invite sheet, which makes one Splt invite link (`https://splt-app.com/b/`) to send, copy or show as a QR code. The first invite shares the group: the app creates a zone wide `CKShare` that anyone with its link can join, with read and write access, and the Splt link carries that iCloud link. Invite next to a person makes the link for that one person, and Invite People right after New Group makes it for the whole group chat. New Friend has no invite link, QR code or scanner. A `splt://invite` link from an older version still opens.
2. The owner of a shared group also gets Manage Access, which opens the system sharing sheet: who can join, remove people, stop sharing. Setting it to invited people only closes the link. CloudKit then removes the people who joined through the link, so the group disappears from their devices. Don't count on anyone else staying: Apple's headers say in one place that the share's public participants are removed (`CKShare.h`) and in another that all participants are, and that any change to who can join drops invitations nobody has accepted yet (`CKShareParticipant.h`). The walk-through below checks it. Once closed, the app asks before it opens the share again.
3. A friend you invited opens the link they received. The system hands the app a share invitation, the app accepts it and the group appears in their list. They are added to the member list automatically.
4. People you added by name before they joined are placeholders. When the real person joins, claim the placeholder: every expense, payment and comment that mentioned the placeholder is rewritten to the real person. The phone that made the claim remembers it, so a record added offline that still names the placeholder is rewritten when it arrives later. Other phones only see ordinary edits. Once an iCloud user has joined as a name, that name is theirs. Only that same user can take it over, from another of their devices, after a reinstall or when they join again.
5. A friend leaves a group with Leave Group in the group's settings. Their removal from the member list reaches the others first, and if they are offline it is sent once they are back. Then the app deletes the group's share record from their shared database, which is how CloudKit has a participant leave. If CloudKit refuses that, the app gives up the zone instead, as version 1.0.0 did. The system sharing sheet is only shown to the person who shared the group, because its Remove Me option would leave the share without leaving the member list.
6. The person who shared a group cannot leave it, because it lives in their iCloud and CloudKit cannot hand it to someone else. They can stop sharing in Manage Access, which keeps the group on their own devices and removes it from everyone else's, or delete the group, which removes it for everyone.
7. Group Settings marks people added by name as Not on Splt yet. On the owner's phone, a friend who uses Splt but hasn't accepted the share is marked Hasn't joined yet, and the group screen counts who has joined. This comes from the share's accepted participants, which the app reads when the share changes, each time the group's settings open, and once for each group after an update. A share that does not list someone is not believed over what they did: when the group's activity has a change of their own, made since they were last removed and since this share was made, the owner's phone says nothing about them and does not count the group. It never says they joined on that alone, because access may have been taken away since. A group shared again after sharing was stopped has a new share, so what people did under the old one does not count. The share's date is iCloud's and a change's date is the phone's that made it, so a change dated up to two minutes before the share still counts. The activity is read on the device when the group's share or records change. The share's date is kept on the device with the reading, and nothing new is synced. Other phones can't see every participant, so they show nothing for them. Invite links carry an id only for a person added by name, never for someone on Splt.
8. Whoever joins is asked which name is theirs when someone added by name is still waiting. That holds for a Splt invite for the whole group and for a plain iCloud link, which the system sharing sheet and older versions send. An invite made for one person added by name offers that person first, and always asks. Nobody is asked when no name is waiting, or when the owner opens their own link. After a group invite or a plain iCloud link, someone the group's activity shows was added by somebody else under their own id is not asked either: they join as themselves.

## What a group member can do

CloudKit gives everyone in a shared zone write access to the whole zone, and any app can write to it, not only Splt. So every record that arrives is treated as untrusted.

- A record only counts inside its own group: its group id must be the zone it came from, and a record cannot take over or delete one from another group.
- An item claim only counts on an expense in its own group.
- A zone with the name of a group on this device but another owner is ignored, so edits never go to it.
- Amounts larger than the app itself allows, and modified dates more than ten years ahead, are refused.
- The date an expense or payment happened on is not checked, so no record is refused for it. Spending lists at most fifty years of months under All Time, and counts anything older in the first of them.
- Each device makes a recurring expense's occurrences itself, so a template only catches up on the last year, at most 100 expenses each time the app opens.
- A person record cannot delete anyone, and only your own devices can rename you here. Deleting a person's copy, even in a group you own and shared, never removes someone who is still in a group on your device: the copy is uploaded again.
- A file name on a synced expense can only ever point at a receipt photo, and one on a synced group only at a cover photo.

Inside one group, members are trusted: anyone can edit or delete its expenses, payments and members. A member can also write an activity row in someone else's name. On the owner's phone that only takes Hasn't joined yet off that person, who then has to pick their items in the app. They can also change the name of anyone they share a group with, on the devices of everyone else in that group, because a person record has no owner. A member could also mark a name added by hand as already joined. Then nobody but the iCloud user the mark names can take that name over, in any group it is in, and the app has no way to clear the mark. Change this only with a real test across accounts: other people's devices upload copies of a person, so the last writer is often not that person.

## Check it against real iCloud

Most tests run sync against stand-ins for CloudKit, and the simulator has no iCloud. Two checks use the real thing.

### On a Mac, with one account

`SpltTests/Sync/LiveCloudKitTests.swift` runs the real engine against the real container in the Development environment. It needs an Apple silicon Mac that is signed in to iCloud and your team selected for signing, and it deletes the groups it makes.

```sh
TEST_RUNNER_SPLT_LIVE_ICLOUD=1 xcodebuild test -project Splt.xcodeproj -scheme Splt \
  -destination 'platform=macOS,arch=arm64,variant=Designed for iPad' \
  -only-testing:SpltTests/LiveCloudKitTests
```

It first checks that the app, as this build and this Mac really are, picks iCloud and comes up to date. Then it uploads a group with every kind of record, downloads it into a second store and compares the two, sends edits, settles a conflict each way, deletes an expense, shares the group for invited people and then by link, opens that link as its owner, and deletes the group. A second case drops a store's saved engine state and checks that it catches up from nothing, keeps its other group in step, and does not send back a group that was deleted meanwhile. Each change is checked on the server and on a store that starts from nothing. It is not looked for on the store next to the one that made it, because CloudKit does not report a zone as changed to the device that changed it, and here both stores are one device.

It writes only into groups it made, so the account can have other groups in the Development environment. `SpltTests/Sync/OwnZones.swift` keeps each engine to those groups: it still fetches the others, but they are dropped before they reach a store, and nothing is queued for them. So the run does not check that the groups already there can be read. The test's profile also stays apart from the account's own person, so a Development build on another of your devices does not take "Me" as your name from a test group. `LiveTestIsolationTests` checks both against the fakes.

### On two iPhones, with two accounts

What one Mac cannot show is a change arriving from another device, and sharing between two people. Before a release that touches `Splt/Sync`, walk through this with two iPhones on two iCloud accounts, A and B, and a third person C for the link. Watch the sync status under Account on each.

1. A taps Invite People and sends B the link. B joins once with the app closed and once with it open. The group opens on B, and B is on A's member list once.
2. A and B edit the same expense while offline, then go online. Both end up with the same version, and the phone whose edit lost says so on the expense. Then B goes offline, A edits another expense and waits for Up to Date, and B edits that expense and goes online. If B's edit wins, A's phone says A's change was replaced, and B's phone says nothing.
3. B taps Leave Group. B is gone from A's member list and from Manage Access, and B shows no sync error and is not told the group is no longer shared. If B has a second device, it says the group is no longer shared and that B may have left it on another device. A invites B again and the history comes back.
4. C joins with the same link. A sets Manage Access to invited people only: the group leaves C's phone. A taps Invite People, agrees to open the link again, and C joins again.
5. A adds Dana by name, sets Manage Access to invited people only and invites C there, which sends a plain iCloud link. C opens it and is asked which one they are. C picks Dana and is on A's member list once. Then A opens the link again from Invite People. Write down whether C still has the group: Apple's headers don't agree on it (see Sharing, 2).
6. A adds B by name and invites B with B's own link: A sees Not on Splt yet next to B until B joins, then the label clears and the joined count goes up. B is offered that name first. Then A makes a second group with B, who is now on Splt, and shares it: A sees Hasn't joined yet next to B until B accepts. On B's phone, a friend who hasn't joined shows no label.
7. A makes a third group with B, who is on Splt, and B joins with the link. B is asked nothing. On A, B has no label and the joined count goes up. If Hasn't joined yet stays on A after A opens the group's settings again, iCloud is not listing B: write it down, then have B add an expense. The label must go as the expense arrives on A, with the app left open.
8. A stops sharing in Manage Access: the group leaves B's phone and stays on A's, and B is told once that it is no longer shared with them. A shares again, then deletes the group: it leaves B's phone and B is told again.
9. On A, open Settings, iCloud, Manage Account Storage, Splt, and delete its data. A's groups stay on A's phone and are not uploaded again. Under Account, A's status says Up to Date and that some groups or expenses are only on this iPhone.
10. On either phone, add a few expenses online and watch the status under Account. It may show Syncing, and never Waiting to Send.

## Known limits

- A record edited on a phone before it has read its groups again, for example offline right after updating, can still clear a field that phone never saw.
- Sharing and push only work on real devices signed in to iCloud. The simulator cannot be used to test them.
- Everyone needs an Apple Account and iCloud turned on. People without it can still be placeholders.
- Claiming a placeholder is refused while the placeholder and the real person both paid, or both have a share, in one expense, or one paid the other, because their amounts would need merging by hand. Deleted expenses do not count. A record like that which arrives after the claim is left as it is, and its expense or payment says so.
- Two people editing the same record before either has synced can lose a change, even in different fields: the later edit replaces the whole record. This also applies to a group's member list and a comment's reactions. Separate records, such as two new expenses, never conflict.
- A receipt photo from before 1.1 reaches other phones only once the phone that has it opens 1.1, which sends each such photo once without changing the expense. A phone still on 1.0 never sends or receives photos.
- After switching iCloud accounts, groups already on the device stay as local copies and are not uploaded to the new account.
- After you delete Splt's data in the iCloud storage settings, your groups stay on each device as local copies and are not uploaded again. Groups you make afterwards sync as usual. A device still on version 1.0.0 does upload them again.
- Setting a group to invited people only, or taking someone off with Remove Access in Manage Access, does not take them off the group's member list. Remove them in the group's settings, or have them join again. The share stays the same one, so those who had changed something in the group show no label on the owner's phone, where the others show Hasn't joined yet. Stopping sharing and sharing again makes a new share, and then they all show Hasn't joined yet.
- Who has joined is only as good as the share's list and the group's activity. A friend the share does not list, who joined and has changed nothing yet, shows Hasn't joined yet on the owner's phone until their first change arrives.
- A phone on a version before this one is not asked which name is theirs after a plain iCloud link, so it joins as a second person. Merge fixes that.
- A device that stays offline for a very long time may have to refetch everything. A group deleted elsewhere in the meantime is removed there too while iCloud still remembers the deletion. After that a group of your own stays on that device as a local copy and is not uploaded again, and a group someone else shared is removed. A comment or person deleted elsewhere in the meantime can come back until it is deleted again. The Activity row of an expense taken back with Undo in the meantime stays on that device.
- Undo in To Split deletes only the Activity rows that phone has. If someone commented on the expense, or edited it just before and the edit had not arrived yet, their Activity row stays and opens a deleted expense.
- Deleting a shared group as its owner removes it for everyone.
- Remove from the member list leaves access. Taking someone off a group's member list in the group's settings does not end their iCloud access to the group: their phone still receives its changes and can change it. Only the owner can end that, with Remove Access in Manage Access, or the person can tap Leave Group. Someone removed there can join again with an invite link they already have, until the owner lets only invited people join.
- A change that was sent and replaced later is only noted on an expense, not on a payment. Items people picked, which the phone folds into the split by itself, are not counted as a change. When the two edit histories share no edit, the phone only says so if the title, total, payers, split or note shows it. A lost change to only the date, category, group, receipt, place or repeat is then not noted. It prefers saying nothing to a false note, because an older version of the app can drop an edit history it cannot read.
- A phone tells a group you left on another device from one taken away by your own removal from its member list. When you leave, the group usually goes from iCloud before the other phone sees that removal, so that phone tells you the group is no longer shared with you, and that you may have left it on another device. It says nothing when iCloud reports the group's zone as purged or reset, or for the hidden group behind a friend, which has no name of its own.
- Picks added from a balance link for a friend added by name can be lost when that friend joined on another phone moments before. The phone that added them still shows the picks, and the other phones do not take them. The friend can pick again in the app.
- A group is stored in its owner's iCloud. When the owner's storage is full, nobody can upload changes to that group, and the app tells the others it is the owner's storage. Changes stay on each device and sync once space is available.

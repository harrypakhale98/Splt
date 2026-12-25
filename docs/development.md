# Development

Splt is an iPhone app for splitting costs with friends and groups. It has no account, no server and no ads. Groups sync through the user's own iCloud with `CKSyncEngine`, and the smart features run on the device. One person builds it; pull requests aren't accepted, and work goes straight to `main`.

Read these before changing anything in their area:

- [architecture.md](architecture.md): layers, targets, sync, To Split and Intelligence
- [design.md](design.md): the design rules and the `Ink`, `Typeface`, `Depth` and `Motion` tokens
- [sync.md](sync.md): iCloud setup and deploying the CloudKit schema

## Build and test

Xcode 27.2 or later, iOS 26 deployment target, Swift 6. Pipe `xcodebuild` through `xcbeautify` to keep the output readable.

```sh
# Money, split and balance logic (fast, no simulator)
cd Packages/SpltKit && swift test

# App and unit tests, as CI runs them
xcodebuild build-for-testing -project Splt.xcodeproj -scheme Splt \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO | xcbeautify
xcodebuild test-without-building -project Splt.xcodeproj -scheme Splt \
  -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build \
  -only-testing:SpltTests CODE_SIGNING_ALLOWED=NO | xcbeautify

# Website tests (Node 22+)
node website/b/test/decode-fixture.mjs
node website/assets/test/demos.mjs
for t in website/assets/test/*.mjs; do case $t in */motion.mjs) ;; *) node $t ;; esac; done
```

CI uses an iPhone 17. If you don't have that simulator, use another iPhone from `xcrun simctl list devices available`.

Prefer `swift test` in SpltKit when a change only touches SpltCore. Builds without the iCloud entitlement use a no-op sync engine, so the simulator runs fully offline.

## Project file

`project.yml` is the source for `Splt.xcodeproj`. Change targets, settings, Info.plist keys and version numbers (`MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`) in `project.yml`, run `xcodegen generate`, and commit both. Don't hand-edit `project.pbxproj`. Source folders are synced, so new Swift files need no project change.

## Layout

| Path | What's there |
| --- | --- |
| `Splt/` | The app: `App`, `Data`, `DesignSystem`, `Features`, `Intelligence`, `Sync`, `Resources` |
| `Shared/` | Code the app and extensions share: `Balance`, `Design`, `Inbox`, `Widgets` |
| `SpltWidgets/`, `SpltShare/` | Widgets and controls, and the share extension |
| `Packages/SpltKit/` | `SpltCore`: pure money, split and balance logic with no dependencies |
| `SpltTests/`, `SpltUITests/` | Unit tests and UI tests |
| `Config/` | Info.plist files, entitlements, `CloudKitSchema.ckdb` |
| `website/` | splt-app.com (Jekyll on GitHub Pages), including the balance link page in `website/b/` |
| `Tools/ReceiptBench/`, `Tools/CaptureBench/`, `Tools/TextBench/` | Measure the accuracy of receipt scanning, payment capture, and quick add, search and categories on the Mac (see each README) |

## Rules that are easy to break

- **Money is an integer in minor units.** Never use `Double` for amounts. Splits go through SpltCore's allocator so they always add up to the total.
- **Use the design tokens.** `Ink` for color, `Typeface` for the serif faces, `Depth` helpers for cards and corners, `Motion` for animation. Never raw colors, `systemGroupedBackground`, or SwiftUI's own `.smooth`/`.snappy`. Every `Toggle` gets `.tint(Ink.switchOn)`. Everything respects Reduce Motion.
- **New strings go in the String Catalog.** CI fails if `Splt/Resources/Localizable.xcstrings` is missing a key the code uses or keeps one it no longer uses.
- **Commit the website fixtures.** Some `SpltTests` rewrite files in `website/` (balance link and demo fixtures). If they change, commit them, or CI fails.
- **Keep the CloudKit schema in step.** A field added to `RecordSchema.swift` must also go in `Config/CloudKitSchema.ckdb`; a test fails until it does.
- **Website colors and motion follow the app.** Changing `Shared/Design/InkAndType.swift`, `Splt/DesignSystem/PersonPalette.swift`, `Splt/DesignSystem/Motion.swift`, `SettleCeremony.swift`, `Shared/Design/CardSurface.swift`, `Shared/Design/ShareStrip.swift` or `Splt/DesignSystem/Ink.swift` also redeploys and rechecks the website. So does changing anything in `SpltCore`, because the website's calculators copy its money reading, splitting and settling.
- **No third-party packages.** The app uses Apple frameworks only. Ask before adding a dependency.

## Style

- Commit messages are one short sentence in the imperative, like "Make the app's animations consistent".
- App copy and docs use plain, short sentences.

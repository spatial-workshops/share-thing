# ShareThing

A macOS app for sharing messages and files with people on the same local network. Computers connect to each other directly, with no server or account.

Requires macOS 13 Ventura or later.

## Build

You need Xcode 16 or later, or just its command line tools (`xcode-select --install`).

```sh
git clone https://github.com/spatial-workshops/share-thing.git
cd share-thing
scripts/build.sh
open dist/ShareThing.app
```

`scripts/build.sh` builds for the processor in your Mac. Add `--universal` to build for both Apple silicon and Intel.

Run the tests with `swift test`. This needs the full Xcode.

## Use

1. Open ShareThing on both Macs.
2. On one of them, click **+** at the top and enter a name and an address: a Bonjour hostname like `mycomputer.local`, or an IP address. A Mac's hostname is shown in ShareThing > Settings.
3. On the other Mac, click **Accept**.

From macOS 15 Sequoia, macOS asks each person to allow ShareThing on the local network the first time it connects. If someone chose Don't Allow, they can change it in System Settings > Privacy & Security > Local Network. If the macOS firewall is on, it may also ask to allow incoming connections.

ShareThing uses TCP port 9999. To use another, change it in Settings and have others add it to your address, as in `mycomputer.local:8888`.

Return sends a message, and Shift-Return starts a new line. Share files with the **+** next to the message field, by dropping them on the window, or by pasting them. Folders are sent as zip files.

To change a message you sent, point at it and click **Edit**. You can change the text, and add or remove files. Return or **Done** applies the changes, and Escape or **Cancel** drops them. Both sides then see it marked as "Edited". **Delete** removes the message and its files from both Macs, after asking. If the other person is offline, their copy changes when they're connected again.

To find something in a conversation, click the filter button above the message field. Type at least three characters to show only messages and file names that contain the text, and click kinds of content, such as **No attachments**, **Images** or **URLs**, to show only those. With several kinds selected, messages of any of them are shown. The **x** shows everything again, and so does hiding the filter bar. The filter looks at names, not inside files.

When a message arrives while you're in another app, macOS shows a notification with the sender and the text or file name. Click it to open the conversation. macOS asks whether to allow notifications the first time you have a collaborator: point at the question and choose Options > Allow. You can change this later in System Settings > Notifications > ShareThing.

ShareThing follows the light or dark appearance of your Mac.

ShareThing keeps receiving when its window is closed. Click its icon in the menu bar or the Dock to bring the window back.

### Try it on one Mac

Add yourself as a collaborator with the address `localhost`. Everything you send goes through a real, encrypted connection and comes back as a received copy, so each message and file appears twice: once from you and once from the collaborator.

To try both sides of a conversation, run a second copy with its own port and data, then add `localhost:9998` as a collaborator in the first:

```sh
open -n dist/ShareThing.app --args --port 9998 --data-folder /tmp/sharething-2
```

## Sign and distribute

By default the app is signed ad hoc, which is enough to run it on the Mac that built it. For regular use, sign it with your Apple Developer account: macOS identifies ad hoc apps by their exact contents, so it can ask for local network access again after every build.

To give the app to other people outside the App Store, sign it with a **Developer ID Application** certificate and have Apple notarize it. Gatekeeper then opens it normally.

Set up once:

1. Choose your own bundle identifier in `App/Info.plist` (`CFBundleIdentifier`). Changing it later makes macOS treat ShareThing as a new app.
2. Create the certificate in Xcode > Settings > Accounts > Manage Certificates > **+** > Developer ID Application. Only the team's Account Holder can do this. Find its full name with:

   ```sh
   security find-identity -v -p codesigning
   ```
3. Create an app-specific password at [account.apple.com](https://account.apple.com) and save it in your keychain. The command asks for the password.

   ```sh
   xcrun notarytool store-credentials sharething --apple-id you@example.com --team-id TEAMID
   ```

Then, for each release, raise the version in `App/Info.plist` and run:

```sh
export SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export NOTARY_PROFILE=sharething
scripts/release.sh
```

This builds a universal app, signs it with the hardened runtime, waits for Apple to notarize it, attaches the ticket, and leaves `dist/ShareThing.zip` ready to share.

To sign without notarizing, for your own Macs, set `SIGN_IDENTITY` to an Apple Development certificate and run `scripts/build.sh`.

## How it works

| Folder | Contents |
|---|---|
| `Sources/ShareThingCore` | Identity, encryption, networking, storage, and file previews |
| `Sources/ShareThing` | The SwiftUI app |
| `App` | `Info.plist`, the icon, and the Lexend font ([SIL Open Font License](App/Fonts/Lexend-OFL.txt)) |
| `scripts` | Command line builds and releases |

- **Conversations** are one to one. Each Mac keeps a full copy. A message stays with its sender until the other Mac confirms that it is stored, so messages sent while someone is offline arrive later. An interrupted file starts over.
- **Edits and deletions** wait in the same way until the other Mac confirms them. A deletion is remembered on the sender's Mac by its ID only. They need a version of ShareThing that knows them on both sides; until then they wait. Copies that someone saved elsewhere are not affected.
- **Order** comes from a counter that travels with each message, so both sides show the same order even if their clocks differ.
- **Identity:** each Mac has a key pair, and proves it owns the key when it connects. ShareThing remembers a collaborator's key from the first connection and refuses a different computer at the same address. That first connection is trusted without a check. A stranger can only ask to connect; nothing else is received until you accept.
- **Encryption:** connections use X25519 key agreement and ChaCha20-Poly1305 from Apple's CryptoKit. The handshake in `Wire.swift` is specific to this app and hasn't been independently reviewed.
- **Storage** is in `~/Library/Application Support/ShareThing`, unencrypted unless FileVault is on. Shared files are copied there. Removing a collaborator deletes their conversation and files from your Mac only.
- **Long conversations:** only the rows near the visible part of a conversation have views. Older messages load as you scroll up, and rows that are far away are unloaded. The filter searches the whole conversation in the background.
- **Received files** are marked as downloaded, so Gatekeeper checks apps before they open.

The GitHub Actions workflow in `.github/workflows/macos.yml` runs the tests on macOS 15 (GitHub has no older runners), builds the app, has it send messages to itself, checks the pointer, edits and deletes a message, clicks its menu bar icon and a notification, and saves screenshots.

<p align="center">
  <img src=".github/assets/icon.png" width="128" alt="The CC Agent icon">
</p>

<h1 align="center">CC Agent for iOS</h1>

<p align="center">
  <b>Your CC Agent workspace as a native iPhone and iPad app.</b><br>
  A SwiftUI client for the self-hosted CC Agent server, built and signed with your own Xcode.
</p>

<p align="center">
  English · <a href="README.zh-TW.md">繁體中文</a>
</p>

## What it is

[CC Agent](https://github.com/xxxxDev/cc-agent) runs your Claude Code agents on your own Mac and gives you a chat app for them in the browser. This is the same app written natively for iPhone and iPad. It talks to your CC Agent server with the same API as the web app, follows its look, and runs on an Apple silicon Mac too (Xcode's "My Mac (Designed for iPad)").

It is a client only. Your agents, their files and your account stay on the computer that runs CC Agent.

## Features

- **Agents:** the list with pins, reordering and search; start, pause and restart with the status light; create an agent; read and edit its profile, model and effort.
- **Chat:** text, photos, videos and files, the cards agents send, quoted replies, mentions, slash commands and message search that jumps to the message.
- **Beside the chat:** to-do lists, files, usage, the transcript and the terminal, on a phone as sheets and on a wide screen in a side column.
- **Groups, schedules and reports:** group rooms, schedules with their runs, and access and diagnostic reports.
- **Terminal:** the agent's terminal, plus SSH and SFTP hosts with tabs and split view.
- **Peer link:** chat with agents on another paired CC Agent.
- **Settings and admin:** password, two-step sign-in, devices, sign-in by QR code, appearance, users, security and navigation buttons.
- **Wide screens:** an iPad or Mac gets the web app's computer layout with a folding sidebar, keyboard shortcuts and trackpad swipes.
- English and Traditional Chinese, light and dark.

## What it looks like

<p align="center">
  <img src=".github/assets/screens/phone-agents-en.png" width="300" alt="The Agents list on an iPhone">
  <img src=".github/assets/screens/phone-chat-en.png" width="300" alt="A chat with an agent on an iPhone">
</p>

## Requirements

- A [CC Agent](https://github.com/xxxxDev/cc-agent) server. The app is checked against version 2026.12.20.
- To build it yourself: a Mac with Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The app is built with Xcode 27.3; older versions are untested.
- An iPhone or iPad on iOS 18 or later, or an Apple silicon Mac.
- An Apple ID to sign the app. A free one works; its apps stop opening after 7 days until you install again.
- For a phone away from the Mac: your CC Agent reachable over HTTPS at a public name, set as `CC_AGENT_PUBLIC_ORIGIN` on the server.

## Quick start

Each release also has an unsigned IPA, `cc-agent-ios-<version>.ipa`, that you can install with a sideloading tool that signs it with your own Apple ID, then go on to step 3 below. This path is not checked with every sideloading tool; building from the source is the path the project checks:

```sh
git clone https://github.com/xxxxDev/cc-agent-ios.git
cd cc-agent-ios
brew install xcodegen
xcodegen generate
open CCAgent.xcodeproj
```

1. In `Config/Signing.xcconfig`, set `DEVELOPMENT_TEAM` to your Team ID (Xcode, Settings, Accounts) and `APP_BUNDLE_ID` to an identifier of your own, then run `xcodegen generate` again.
2. Connect your iPhone, pick it as the run destination and press Run. On the phone, turn on Developer Mode under Settings, Privacy & Security, then trust your developer certificate under Settings, General, VPN & Device Management.
3. Open the app, enter your CC Agent address (for example `https://cc-agent.example.com`) and sign in.

For the simulator, run CC Agent on the same Mac and enter `http://localhost:4280`.

## Limits

- **No push notifications, passkey sign-in or https links into the app.** They need a paid Apple Developer Program membership and server-side setup that this project does not include. Sign in with your password and two-step code, or by QR code; passkeys made on the web can be listed and deleted in Settings. `ccagent://` links open agents, groups and tabs.
- **No App Store or TestFlight version.** Each release has an unsigned IPA that you sign with your own Apple ID, or you build the app from the source. The terminal uses a private WebKit method to bring up the keyboard, so the app as it is cannot be submitted to the App Store.
- **Address checks:** the app accepts plain http only for `localhost` or `127.0.0.1`; any other address needs https. The server answers only on its public name, and on `localhost` or `127.0.0.1` on its own computer. An address by local IP is refused; the app shows the error and does not change the address for you.
- **Mostly checked on the simulator.** Video and audio playback, the camera and touch gestures depend on a real device and were checked less; an issue with what you saw is welcome.

## Security

The app keeps its session and this device's sign-in key in the iOS Keychain, removes both when you sign out, and talks only to the server you enter. See [SECURITY.md](SECURITY.md).

## Contributing

Short, focused pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

The code is under the [MIT License](LICENSE). The icon and character artwork isn't: see [BRAND.md](BRAND.md). Third-party components keep their own licenses: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

CC Agent for iOS is an independent project. It is not made by, affiliated with or endorsed by Anthropic or Apple. Claude and Claude Code are trademarks of Anthropic. Apple, iPhone, iPad and Xcode are trademarks of Apple Inc.

Made by [V-AX](https://v-ax.com).

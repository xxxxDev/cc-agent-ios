# Security

## How CC Agent for iOS is meant to run

CC Agent for iOS is a client for a [CC Agent](https://github.com/xxxxDev/cc-agent) server you run yourself. It has no server of its own and sends nothing anywhere else: every request goes to the address you enter on the sign-in screen. A link you tap in a message (http, https, mailto or tel) and the Claude sign-in page are handed to the system to open.

- You sign in with the same account, password and two-step code as the web app, or, on a wide screen, with a QR code the app shows, approved by scanning it with a phone already signed in to your account.
- The session cookie and this device's sign-in key (one per server, used when this phone scans a computer's sign-in QR code) are kept in the iOS Keychain, readable only on this device after it has been unlocked once. Signing out removes both.
- Requests carry the same `Origin` and CSRF token as the web app, so the server applies the same checks to the app as to a browser.
- The app accepts a plain HTTP address only for `localhost` or `127.0.0.1`, for a server running on the same Mac during development. Any other address needs HTTPS.

## Keep in mind

- Anyone who can unlock your phone can use the app as you. Sign out, or remove the device under Settings, if you lose it.
- An agent and the terminal tab act on the machine that runs CC Agent, with that machine's permissions. Treat the app with the same care as a terminal on that machine.
- You sign the app yourself. Use the unsigned IPA from this repository's releases, and check its SHA-256 against the release notes, or build it from the source; not an IPA someone sends you.
- Videos are streamed by the system player, which reads them with the app's session cookie. A redirect it follows on its own is not covered by the app's same-origin check.
- The terminal replaces a private WebKit method so the keyboard comes up when you tap it. The change applies to every web view in the app; the attachment viewer shows files with a content security policy and in a sandbox.

## Reporting a vulnerability

Please do not open a public issue for a security problem. Email [support@v-ax.com](mailto:support@v-ax.com) instead. You can also use GitHub's **Report a vulnerability** button on this repository.

Include steps to reproduce, the app version (Settings, at the bottom of the page) and your CC Agent server version.

Do not send passwords, tokens, private keys, account data, or raw private logs. Include only the information needed to reproduce the problem.

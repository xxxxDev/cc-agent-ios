# Contributing

Thanks for helping. CC Agent for iOS is a small project, so a short, focused change is the easiest to review.

## Before you start

- For a bug, open an issue with what you did, what you expected and what happened, plus the app version (Settings, at the bottom of the page), your CC Agent server version and your device and iOS version.
- For a larger change or a new feature, open an issue first so we can agree on the approach.
- For a security problem, follow [SECURITY.md](SECURITY.md) instead.

## Development

```sh
brew install xcodegen
xcodegen generate
open CCAgent.xcodeproj
```

For the simulator, run a CC Agent server on the same Mac (`npm start` in the cc-agent repository) and sign in to `http://localhost:4280`.

The project's test suite is maintained separately and is not part of this repository. In your pull request, describe how you checked the change: what you ran, on which device or simulator and iOS version, and what you saw. Never test against a CC Agent server or data you care about.

## Guidelines

- Match the style of the code around your change.
- The app follows the CC Agent web app: the same API calls, the same texts and the same look. Name the web app file a screen follows in a comment, as the existing code does.
- Explain any behaviour you change, especially sign-in, permissions and anything that writes data, so it can be checked.
- Edit `project.yml`, not the generated Xcode project, and keep your own Team ID and bundle id out of commits (they go in `Config/Signing.xcconfig`, which you leave unchanged in a pull request).
- Text shown to people has an English and a Traditional Chinese version, usually through `L.t(...)`.
- Code comments are in English and say why, not what.

By contributing, you agree that your contribution is released under the [MIT License](LICENSE).

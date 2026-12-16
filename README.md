# Pocket Tavern

[简体中文](README.zh-Hans.md)

Pocket Tavern is an open-source chat app for iPhone and iPad. Import SillyTavern-compatible character cards and prompt resources, connect a model service you choose, and keep your chats and imported resources on your device.

## Features

- Chat with imported character cards and manage separate conversations.
- Use presets, world books, persona cards, and regular-expression rules.
- Connect compatible model APIs and view streaming replies.
- Read Markdown and supported HTML content; use optional text-to-speech.
- In the full edition, run compatible scripts and plugins.

## Editions

| Capability | Pocket Tavern | Pocket Tavern + |
| --- | --- | --- |
| Local character cards, presets, chats, and Markdown | Yes | Yes |
| Local static HTML rendering | Yes | Yes |
| Interactive author JavaScript and script windows | — | Yes |
| EJS prompt templates | — | Yes |
| Import regex rules from local files | Yes | Yes |
| Import compatible scripts and plugins by URL | — | Yes |

The full edition can load external resources only when enabled in its settings. The App Store edition renders local content and does not run author scripts. See the [compatibility guide](docs/en/Compatibility.md) for details.

## Requirements

- iPhone or iPad running iOS/iPadOS 18 or later.
- A model service and credentials if you want to generate replies. Provider access and usage may have separate terms or charges.

## Download and setup

Download the unsigned App Store or Full IPA and SHA-256 checksums from the [latest GitHub release](https://github.com/446F7269616E/PocketTavern/releases/latest). Sign the IPA with your own certificate and provisioning profile before installing it on a device, or [build from source](CONTRIBUTING.md#构建与验收范围).

Follow [Basic Setup](docs/en/Help.md) to connect a service, import a character, and send your first message.

## Documentation

- [Basic setup](docs/en/Help.md) · [Feature guide](docs/en/Features.md)
- [Compatibility](docs/en/Compatibility.md) · [Privacy](docs/en/Privacy.md) · [Data storage](docs/en/DataStorage.md)
- [Terms of use](docs/en/Terms.md) · [中文 README](README.zh-Hans.md)
- [All project documentation](docs/README.md) · [Source packages and builds](docs/release/PUBLIC_RELEASE_CHECKLIST.md)

## Contributing and support

Read the [contribution guide](CONTRIBUTING.md) before opening a pull request. Report issues through [GitHub Issues](https://github.com/446F7269616E/PocketTavern/issues). Please remove credentials and private conversations from reports.

## License

Original project code is licensed under [AGPL-3.0-only](LICENSE). Third-party components retain their respective licenses; see [third-party notices](Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt).

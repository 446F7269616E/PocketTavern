# Pocket Tavern

[简体中文](README.zh-Hans.md) · [Download](https://github.com/446F7269616E/PocketTavern/releases/latest) · [First chat](docs/en/Help.md) · [Documentation](docs/README.md)

Pocket Tavern is a **free and open-source local tool for prompt engineering** on iPhone and iPad running iOS or iPadOS 18 or later. You can quickly add, use, and test large language model (LLM) APIs, refine prompts in conversation, and compare replies across models.

![The City Greenhouse chat in Pocket Tavern on iPad, the iPhone Duo outer display, and iPhone](docs/assets/pocket-tavern-devices.png)

**Pocket Tavern itself provides no generative AI (AIGC) services or LLM APIs. To use all features, you need to add your own API connections.**

**Please follow the [Pocket Tavern Terms of Use](docs/en/Terms.md), the user agreement of each model provider you connect to, and the applicable laws and regulations in your country or region.**

No Pocket Tavern account is required. Chats and imported resources stay on your device. When you generate a reply, **your chosen provider receives your prompt and selected context and may charge for usage.**

## Highlights

- **Quick API setup** — Use built-in connection options for popular providers, then switch connections and models at the top of a chat.
- **Prompt comparison** — Start with a built-in character or import a SillyTavern-compatible card. Open separate chats with the same character to try different prompt presets and generation settings.
- **Rich text and code** — Read plain text, Markdown, and static HTML with syntax highlighting for code blocks.
- **Local file management** — Import character cards, presets, and world books. Manage them in the Files app and recover deleted items from the in-app trash.
- **Native Swift app** — Built for iPhone and iPad with performance and battery life in mind.

## Choose an edition

Both editions support streaming replies, presets, world books, personas, regex rules, Markdown, static HTML, text to speech, and full library backups.

- **Pocket Tavern** (App Store edition) renders local content and leaves author scripts disabled.
- **Pocket Tavern +** (full edition) adds compatible scripts, plugins, interactive HTML, EJS templates, and optional external resources.

See [Compatibility Notes](docs/en/Compatibility.md) for file formats, model protocols, and edition differences.

## Install and start a chat

1. Download the unsigned IPA for your edition and the SHA-256 checksum list from the [latest release](https://github.com/446F7269616E/PocketTavern/releases/latest). Verify the download and sign it with your certificate and provisioning profile before installation. You can also [build from source](CONTRIBUTING.md#构建与验收范围).
2. Follow [Help & Support](docs/en/Help.md) to add a model connection. Open **Coding Assistant** to try it, or import your own character from **Chat Setup**.

## Guides and support

- [Feature Guide](docs/en/Features.md) · [Data Storage and backups](docs/en/DataStorage.md)
- [Privacy Policy](docs/en/Privacy.md) · [Terms of Use](docs/en/Terms.md)
- [Get help or report a bug](SUPPORT.md#english) · [Report a vulnerability privately](SECURITY.md#english)
- [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Corresponding source and builds](docs/release/PUBLIC_RELEASE_CHECKLIST.md)

## License

Original contributions the project is authorized to license are available under [AGPL-3.0-only](LICENSE). See [third-party notices](Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt) for bundled components. Pocket Tavern is independent of SillyTavern and the model providers it supports.

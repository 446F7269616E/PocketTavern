# Pocket Tavern Compatibility Notes

[简体中文](../zh-Hans/Compatibility.md) · [Help & Support](Help.md) · [Feature Guide](Features.md) · [Documentation](../README.md)

## Choose an edition

| Feature | Pocket Tavern (App Store) | Pocket Tavern + (full) |
| --- | --- | --- |
| Model connections, streaming chat, system and remote speech | Yes | Yes |
| Local character cards, presets, world books, persona cards, themes, settings, and regex JSON | Yes | Yes |
| Markdown, code highlighting, local static HTML/CSS | Yes | Yes |
| Full backup import and export | Yes | Yes |
| Remote images, styles, fonts, and media | No | With permission |
| Author JavaScript, script windows, EJS prompt templates | No | Supported subset |
| Script and plugin imports by URL | No | Supported sources |

The App Store edition’s local rendering limits apply to content loading. Both editions can contact authorized model and speech services and open links in a browser. See the [Privacy Policy](Privacy.md) for permission details.

## Which files can I import?

- **Character cards.** Use compatible JSON or PNG files containing `chara` or `ccv3` text metadata. Ordinary PNG images lack character definitions.
- **Prompt resources and settings.** The app identifies these by JSON structure. It preserves source data and unknown fields and uses supported fields for prompts and display. Chat JSONL cannot be imported as a character card or a full backup.
- **Full backups.** Under **Settings → Data Management**, choose an app-exported ZIP or a legacy `.ptbackup` file. Read [how replacement and recovery work](DataStorage.md) first.
- **Scripts and plugins (full edition).** Supported formats include compatible script JSON, `.js`, `.mjs`, and plugin ZIPs with `manifest.json`. Use direct HTTPS links or supported public GitHub repository URLs. Import plugin ZIPs from **Plugins**. Some packages yield only standalone scripts or regex rules. Others can only be stored as snapshots.

## Model and speech APIs

| Use | Support |
| --- | --- |
| Text generation | OpenAI-compatible Chat Completions, Anthropic Messages, and Gemini Generate Content. Streaming and complete text responses are supported. |
| Currently unsupported | OpenAI Responses API, multimodal input, and tool execution. A listed model may offer features the app cannot use. |
| Remote speech | An OpenAI-compatible HTTPS `audio/speech` endpoint returning MP3. Speech uses a separate configuration from chat. |

You can [configure a model manually](Help.md) if the service has no catalog. Each connection can customize authentication, output limits, message processing, and sampling settings. Seed, top-k, stop sequences, and reasoning parameters depend on the protocol. The app can display supported reasoning formats and omits historical native thinking blocks from subsequent requests.

## Why can the same resources produce different results?

- **Message roles.** Default settings preserve message boundaries. With system prompt extraction enabled, Claude and Gemini move only consecutive leading `system` messages to the system field. Later `system` messages are sent in place as `user` messages.
- **Prompts and world books.** The app supports prompt order, chat and example separators, character depth notes, read-only variable macros, and world book includes. Missing definitions for enabled custom prompts stop request preparation. World books support recursive matching, selection within groups, and a locally estimated token budget. Estimates may differ from provider counts.
- **Scripts (full edition).** The app supports subsets of Helper, events, Popup, Slash commands, and module paths. Chat scripts can register additional prompts. `generate` accepts per-request `injects`, named presets, and history limits. `generateRaw` uses the supplied message sequence. Complete desktop pages, server extensions, full STScript, and private extension interfaces require separate adaptation.

For implementation details in Chinese, see the [interface list](../SUPPORTED_INTERFACES.md), [model protocols](../API_CONNECTIONS.md), and [plugin compatibility guide](../PLUGIN_COMPATIBILITY.md).

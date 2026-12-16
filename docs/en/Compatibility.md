# Pocket Tavern — Compatibility

[简体中文](../zh-Hans/Compatibility.md) · [Help & Support](Help.md) · [Documentation](../README.md)

Updated: December 17, 2026.

The app provides a local compatibility layer for SillyTavern data formats and commonly used scripting interfaces. Imported documents retain their original JSON and unknown fields. The app's own models and services handle conversations, prompt assembly, storage and network requests.

Both Pocket Tavern (App Store) and Pocket Tavern + (Full) support model APIs, streaming chat, and speech. The Full edition adds interactive HTML, external resources with permission, and EJS templates. The App Store edition imports local character cards, presets, worldbooks, persona cards, themes, settings, and regex rules. It also renders static HTML and CSS. The plugin, JavaScript, and scripting features below apply to the full edition.

| Area | Supported features |
| --- | --- |
| Imports | JSON/PNG character cards, presets, worldbooks, persona cards, themes, compatible scripts and plugin archives |
| Messages and variables | Messages, reply variants, hidden state and message/script variable scopes, subject to conversation and source permissions |
| Presets and prompts | Prompt items and ordering, common generation parameters, worldbook insertion, read-only variable macros and worldbook includes |
| Pages and scripts | System WebKit HTML/CSS/JavaScript, common Popup options, events, module paths and a subset of Slash commands |
| Models | OpenAI-compatible Chat Completions, Anthropic Messages and Gemini Generate Content using services you configure |

Chat scripts can register prompts for the current conversation. Native replies and Helper `generate` can place them at a chat depth or use them to activate worldbook entries. Helper `generate` also accepts per-request `injects`. `generateRaw` still takes an explicit sequence of role and content objects. See the [script compatibility notes](../PLUGIN_COMPATIBILITY.md#脚本附加提示词2026-11-22-当前).

Compatibility is limited to the implemented features. Full desktop pages, server extensions, complete STScript, tool execution and private interfaces of other extensions require separate adaptation. External resources in the full edition, model generation and remote speech follow their respective permission settings. The App Store edition renders local content.

Prompt assembly includes explicitly configured chat/example separators and the character's depth note. Missing enabled custom prompt definitions cause a preparation error. Seed, top-k and stop sequences depend on the selected protocol; Claude/Gemini move only leading system messages into a separate system field, with later system messages kept in place as user messages. This role adaptation does not preserve all independent system-message semantics. Worldbook selection supports recursive scanning, competition between entries in the same group, and a locally estimated token budget. The estimate can differ from the model provider’s token count.

Each API connection can explicitly choose authentication, manual model configuration, output-token fields, message post-processing and sampling omission. Defaults retain the existing message boundaries. Orange indicates that the manual configuration passed a local check. Sending requires permission to share data with the service. The light turns green after the first successful reply. Reasoning options use public provider formats or explicit settings; an unknown gateway does not receive guessed thinking fields. Helper generation supports a one-request named preset and strict history limits; generation-request listeners can modify the configuration before it is sent. Unsupported generation options fail explicitly. Public reasoning response formats are accepted without replaying historical native thinking blocks.

This project is independently maintained and is not affiliated with or endorsed by the named projects or model providers. Names identify compatibility targets. See the [interface list](../SUPPORTED_INTERFACES.md) for conditions and the [third-party notices](../../Sources/TavernPocket/Resources/THIRD_PARTY_NOTICES.txt) for bundled library licenses.

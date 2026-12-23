# Pocket Tavern Feature Guide

[简体中文](../zh-Hans/Features.md) · [Help & Support](Help.md) · [Compatibility Notes](Compatibility.md) · [Documentation](../README.md)

Start with [your first message](Help.md#send-your-first-message) to connect a model. Both editions have **Chats**, **Presets**, and **Settings**. The third tab is **Regex** in the App Store edition and **Plugins** in the full edition.

## Manage chats

- **Start or switch chats.** Choose a character in the library and create a chat. Tap the chat title to start or switch between independent conversations with that character. Use the top controls to change presets, API connections, and models or to open regex rules and world books.
- **Find a conversation.** Search by title, character name, or the preview of the last visible message. Touch and hold a chat to pin, rename, or move it to the Recycle Bin.
- **Read and edit.** Replies can appear as they stream in. Scroll up to read history and tap **Latest Message** to return. Switch between alternate greetings or reply versions. Edit, copy, favorite, delete, or branch from a message.
- **Reuse text.** Save passages in **Draft Notebook** and append them to the input field. Unsent input is saved separately for each chat.
- **Set shortcuts.** In **Settings → Chat Shortcuts**, assign the left and right controls to actions such as Favorite Messages, Draft Notebook, persona selection, or Read Aloud. Generation Logs becomes available when logging is on.

## Build a prompt

| Resource | How to use it |
| --- | --- |
| Character card | Defines the character, description, and greetings. Import and manage cards in the character library. |
| Persona card | Defines your identity in the conversation. Manage personas in **Settings → Persona Card** or switch within a chat. |
| Preset | Import prompts and generation settings in **Presets**. Choose **No Preset** in a chat to skip them. |
| World book | Stores background information. Open it in a character chat to choose the books or entries used for matching. |
| Regex rules | Process input, replies, or displayed text according to the rule settings. Both editions import regex JSON from Files. |

Turn on **Developer Mode** under **Settings → Developer Options** to edit existing resources. To create or duplicate custom resources or use the full preset editor, also enable **Allow Custom Content Creation**.

## Use scripts and plugins in the full edition

1. Open **Plugins** and use the add button to import a file, or enter a source address under **Script Management → Import from URL**.
2. Check the source and permissions before enabling trusted content. Manage scripts and rules by character, preset, global library, or plugin.
3. Buttons above the input field come from character, global, preset, and plugin scripts active in this chat. The first two actions appear side by side. Tap **More** to choose any remaining action from the pop-up menu. Open the floating window from the chat toolbar. For a preset with a floating window, select it in **Presets** and tap the window button in the upper left. To stop using a script, disable it in Script Management.

Once loaded, a character’s MVU script processes new replies using the card’s rules. When the script registers the corresponding actions, use the buttons above the input field to reload initial variables or reprocess the latest message. Cards that load remote scripts need permission to load external resources.

Scripts can run automatically and access chats. Review [script permissions and networking](Privacy.md#scripts-and-plugins-in-the-full-edition) before enabling them.

## Adjust display, speech, and background reception

Find these controls in **Settings**.

| Section | Options |
| --- | --- |
| Appearance & Themes | Colors, message and input backgrounds, text size, line spacing, and a photo background with adjustable blur. Appearance does not change prompts. |
| Chat & Display (App Store) or Chat & Scripts (full) | Markdown, code, and HTML display. The full edition adds script and external resource controls. **Keep Receiving in Background** requests limited background time. The system decides how long it lasts. |
| Text to Speech | System speech is the default. For remote speech, enter the endpoint, model, voice, and any required key. Grant separate permission before previewing text or reading replies aloud. |
| App Language | Opens system language settings for the app. Choose English or Simplified Chinese. |

## Manage data and get help

Edit services in **Settings → API Connections**. Model keys appear as dots after a successful connection or when you reopen a saved profile. To replace a key, tap the clear button on the right, enter the new key, and save.

Restore documents under **Settings → Recycle Bin**. Use **Settings → Data Management** to back up, move, or reset your library. See [Data Storage](DataStorage.md) for the effects of each action and how to export logs. Open **Settings → About** to find the version and build number, read documentation and license notices, or [contact the developer](../../SUPPORT.md).

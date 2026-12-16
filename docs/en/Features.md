# Pocket Tavern — Feature Guide

[简体中文](../zh-Hans/Features.md) · [Basic setup](Help.md) · [All documentation](../README.md)

Pocket Tavern organizes its main areas as **Chats**, **Presets**, **Plugins**, and **Settings**. Available features depend on the edition; the [compatibility guide](Compatibility.md) describes format and runtime limits.

## Chats

### Conversations

- Each character can have multiple independent chats. Create a chat from the character library, switch between chats for that character, or use the chat title menu to manage the current conversation.
- Search the chat list, pin or rename a conversation, and move it to the Recycle Bin. Restore deleted conversations from **Settings → Recycle Bin**.
- Choose the preset and API connection/model from the chat controls. Character chats also provide shortcuts for regex rules and the world book; the full edition includes script tools.
- Replies can stream as the selected model sends them. Scroll up to read earlier messages and use **Latest Message** to return to the newest reply.
- When a character has alternate greetings, the message navigation control can switch greetings. Assistant replies can keep multiple response versions. Available message actions include editing, copying, bookmarking, branching, and deleting.
- The Draft Notebook stores reusable text that you can edit and append to the current input. Bookmarks provide a list that jumps back to the saved message.

### Display and reading

- Messages support Markdown and syntax-colored code. HTML rendering follows the selected edition and content settings; the App Store edition renders local static HTML.
- Use the optional Read Aloud tool for a character reply. System speech works on device; remote speech uses a separately configured service and permission.
- Chat appearance settings control colors, text size, spacing, and optional photo backgrounds. These display choices do not change the prompt sent to a model.

## Presets and prompt resources

- Import compatible preset files from the Presets library and select one for a chat. Presets provide prompt settings and generation options used when preparing a request.
- Import world books and choose which books or entries are active for prompt assembly. The world book shortcut is available from a character chat.
- Import persona cards and choose the identity to use in a chat.
- Existing resources can be edited in Developer Mode. Creating or copying custom cards, presets, world books, or persona cards also requires **Allow Custom Content Creation**.
- Imported files can contain fields beyond the parts currently used by Pocket Tavern. See [compatibility](Compatibility.md) for the supported behavior.

## Plugins and scripts

### Full edition

- Open **Plugins** to manage compatible scripts, regex rules, and extensions. Use the add button or **Plugins → Script Management → Import via URL** to import a supported JavaScript or MJS file, regex JSON, or a plugin ZIP with a manifest.
- After importing an item, choose whether to enable it. Scripts and rules are organized by their source, such as a character, preset, global library, or plugin.
- Character script buttons appear above the chat input. The chat toolbar can open a compatible script window; a preset can open its own window from the Presets library.
- Settings control interactive content and external resource loading. Imported scripts are executable code; review the source and enable only content you trust.

### App Store edition

- The App Store edition does not run author JavaScript or download plugins by URL. Use the **Regex** page to import regex JSON from Files.
- Its rendering settings cover Markdown and local static HTML.

## Settings

Open **Settings** to manage connections, chat behavior, appearance, and app data.

### API Connections

Add and edit model-service endpoints, credentials, and model selection. The app can load a service's model catalog or use a manually configured model when the service does not provide a catalog. Review the recipient and enable data sharing before requesting a catalog or sending a prompt. Connection authorization is managed per service.

The key appears as dots after a successful connection and when you reopen a saved profile. Use the clear button on the right to enter a replacement, then save.

### Persona Cards

Manage locally imported persona cards and choose the active persona for chats.

### Appearance and Theme

Adjust theme colors, message and input backgrounds, text size, and line spacing. You can select a photo background and adjust its blur. These settings affect presentation only.

### Chat and Scripts / Chat and Display

- **Pocket Tavern +** provides chat and script controls, including interactive content and external resource settings.
- **Pocket Tavern** provides local chat display options, including Markdown and static HTML rendering.
- **Keep Receiving in Background** asks iOS for limited background time while a reply is unfinished. iOS controls how long the app can continue in the background.

### Chat Quick Tools

Choose actions for the left and right chat shortcuts. Available actions include message navigation, Draft Notebook, persona selection, Read Aloud, and edition-specific tools such as script windows or generation logs.

### Text-to-Speech

System speech is the default and runs on device. An optional OpenAI-compatible MP3 service can be configured with its own endpoint, model, voice, and optional credential. Remote synthesis requires separate permission; previewing or playing a reply sends the selected text to that service.

### App Language, Recycle Bin, and About

- **App Language** opens the iOS language settings for Pocket Tavern. The interface supports English and Simplified Chinese.
- **Recycle Bin** lets you restore removed chats and resources or permanently empty the bin.
- **About** links to project information, support, compatibility, privacy, data storage, terms, and license notices.

### Developer Options and Data Management

- **Developer Mode** enables editing of existing resources. **Allow Custom Content Creation** separately enables creating custom resources. **Generation Logs** adds local diagnostics for the current app session.
- Open **Developer Options → Runtime Logs** or the generation logs for a chat to export one or more records.
- **Data Management** lets you [export and import ZIP backups](DataStorage.md).
- **Restore Default Settings** resets preferences while keeping chats, imported resources, connections, and saved credentials.
- **Delete All Data** removes app-managed user data and saved credentials. Review the [data storage guide](DataStorage.md) before using it.

## Related documentation

[Basic setup](Help.md) · [Compatibility](Compatibility.md) · [Privacy](Privacy.md) · [Data storage](DataStorage.md) · [Terms of use](Terms.md)

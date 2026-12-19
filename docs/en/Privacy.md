# Pocket Tavern Privacy Policy

[简体中文](../zh-Hans/Privacy.md) · [Terms of Use](Terms.md) · [Data Storage](DataStorage.md) · [Documentation](../README.md)

Updated December 19, 2026

This policy covers Pocket Tavern (App Store edition) and Pocket Tavern + (full edition). The independent developer is responsible for the app’s own data processing. For privacy questions or requests, email [doriandev2026@outlook.com](mailto:doriandev2026@outlook.com).

**Your chats and imports are stored on your device.** No account is required. The developer collects no chats, files, usage records, or device identifiers through the app and operates no chat relay, cloud storage, or sync service. The app includes no advertising, telemetry, or analytics services. The developer does not sell personal information or share data for advertising.

**When you generate a reply, your chosen model service receives the request directly.** Accepting the terms and privacy policy at first launch records your choice on the device. Model access, remote speech, and external resources in the full edition each require separate permission.

## When information leaves your device

| Action | Recipient and data sent |
| --- | --- |
| Fetch a model catalog | The service for that connection receives a catalog request and any required authentication. Manual configuration checks run on your device. |
| Generate a reply | The model service receives authentication, the model ID, generation settings, and the assembled prompt. In addition to your input, the prompt can include chat history, character and persona cards, presets, world book entries, variables, and text inserted by scripts. |
| Use remote speech | The speech service receives your preview text or the readable text of the selected reply, plus the model, voice, speed, and any required authentication. Chat playback excludes other messages and separate reasoning blocks. |
| Load external resources (full edition) | Hosts receive requests for images, styles, fonts, media, scripts, or pages. Scripts with network access can also send data they read to destinations they choose. |
| Download or update by URL (full edition) | Script or plugin sources and download hosts receive the request path and any query parameters. Direct links with query parameters are used only for that download. Other source links may be saved locally with the item for updates. |
| Open online documentation, the project, or other links | Your browser visits GitHub or the linked site. The site may also recognize an account signed in through your browser. |

Recipients may see network details such as your IP address. Providers’ policies and your account settings determine whether they log or retain data, use it for training, or transfer it to other regions or recipients. Review the destination and its policies before sending.

## How to control sharing

- **Models.** Edit a connection in **Settings → API Connections**. Under **Third-Party Services and Data Sharing**, review the recipient and grant or revoke permission. Both catalog requests and generation require permission. Approval covers one connection, protocol, and API base URL. Switching models on that connection keeps approval. Changing the protocol or base URL requires new approval. Revocation blocks future sends. Requests already sent may still return a reply.
- **Speech.** Apple system speech is the default. It needs no microphone or speech recognition access. Apple and your device settings govern system voice downloads. Opening or saving speech settings sends no synthesis request. Grant or revoke permission under **Settings → Text to Speech**. Speech profiles with the same scheme, host, and port share permission. **Settings → About → Reset Remote Speech Permissions** clears only speech permissions.
- **External resources.** In the full edition, **Settings → Chat & Scripts → Load External Resources** is off by default. Confirming a load enables the switch globally for subsequent app-managed resource requests until you turn it off or reset it. Turning it off leaves model and speech permissions unchanged. The App Store edition renders local content without loading remote rendering resources or running author scripts.

### Scripts and plugins in the full edition

Enabled scripts can read or change exposed messages, variables, presets, and settings. They can request generation through an authorized model connection. Scripts may run automatically while you view a chat or generate a reply, even with the floating window closed. Enable only trusted content and disable it when you no longer need it.

Before you first enable an installed executable script or plugin, the app shows its permissions and asks for confirmation. Approval is stored locally for that content version. Changes to executable content require fresh approval. Disable or delete the item to revoke approval. The app’s web runtime denies camera, microphone, and motion access.

## Local data, backups, and deletion

The app reads the files and photos you select through system pickers. Editing, prompt assembly, variable processing, and rendering take place on your device. Chats, imports, backgrounds, and recycled documents are accessible in Files. Connection settings, indexes, unsent input, and recovery records are stored in a private app folder.

- **Keys.** Model and speech keys entered in dedicated fields are stored separately with system file protection. They are excluded from system and app backups, script data, logs, and chat exports. Credentials pasted into chats, scripts, or imported files are stored and backed up with that content.
- **Logs.** When generation logging is on, requests, responses, reasoning, and processing records can be held in memory. Turning it off or ending the app process clears those records. Exported logs remain at the destination you chose.
- **Copies.** Ordinary documents may enter iCloud or computer backups. The app adds no separate password or encryption to these documents. Anyone with access to the files or backups may be able to read them.
- **Deletion.** The Recycle Bin does not empty automatically. Resetting settings keeps chats and keys and clears model and speech permissions. **Delete All Data** clears app-managed content, the Recycle Bin, and current keys. The welcome screen acceptance record remains. The app does not read or remove legacy Keychain entries. See [Data Storage](DataStorage.md) for instructions.

Deleting local data or revoking permission cannot recall information already sent. Manage exports and system backups where they are stored. Contact providers to ask about or request deletion of data they retain.

## Contact and privacy rights

If you email support, the developer receives your address, message, and attachments and keeps them only as long as necessary to respond, investigate the issue, and meet legal obligations. GitHub Issues are public. Use email for privacy requests and leave out keys and private chats.

Use the email address above to request access to, correction of, or deletion of information you provided directly to the developer, or to exercise other applicable rights such as objection to processing. Rights and exceptions depend on applicable law. The developer will explain any necessary identity checks and respond as required by law.

The app is not directed to children below the minimum age allowed by applicable law and the relevant distribution platform. Parents or guardians can use the same address to ask about information a child sent directly to the developer.

For material changes, the developer will update the date on this page and provide notice as required by law. Where new consent or permission is required, the app will ask before the relevant processing begins.

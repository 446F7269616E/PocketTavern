# Pocket Tavern — User Data Storage

[简体中文](../zh-Hans/DataStorage.md) · [Privacy Policy](Privacy.md) · [Help & Support](Help.md) · [Repository](https://github.com/446F7269616E/PocketTavern)

**Last updated: November 25, 2026**

Pocket Tavern processes and stores data in its app container on your device. The developer operates no cloud database, chat relay, or synchronization service. Model requests go to the service you configure. See the [Privacy Policy](Privacy.md) for optional remote speech, external resources, downloads, and online documents.

## 1. User file locations

Open Files → On My iPhone / On My iPad → Pocket Tavern → TavernPocket. You can also use document-management options offered under Settings → General → iPhone / iPad Storage → Pocket Tavern. The visible hierarchy, names, and space reporting depend on iOS/iPadOS.

These paths are relative to `Documents/TavernPocket/` inside the app container:

| Directory | Contents and format |
| --- | --- |
| `Chats/` | One JSON file per chat, containing messages, reply variants, saved messages, unread state, and conversation Helper data |
| `Characters/` | One JSON file per character, including imported content and associated data |
| `Presets/` | One JSON file per preset |
| `World Books/` | One JSON file per world book |
| `Personas/` | One JSON file per persona card |
| `Themes/` | Imported theme JSON |
| `Drafts/` | One JSON file per global notebook draft |
| `Plugins/` | Individual plugin JSON records |
| `PluginSnapshots/` | Retained original plugin file packages |
| `Backgrounds/` | Chat background JPEG images |
| `Recycle Bin/` | Recycled app documents, grouped by type |

Main resource filenames contain a readable name and UUID. JSON uses a versioned structure; notebook drafts use UUID filenames. These app data files are not necessarily in the original SillyTavern export format. Keep your import originals. Check files and packages for private chats, settings, and scripts before sharing them.

## 2. Private app file locations

The following live under `Library/Application Support/TavernPocket/` inside the app container and are not exposed through the file-sharing location above:

| Path | Contents |
| --- | --- |
| `state.json` | App preferences, connection configuration, selections, resource index, and provisional generation variables for each chat |
| `ComposerDrafts.json` | Unsent input drafts for individual chats |
| `plugins-index.json` | Plugin file index |
| `Private/api-key-<UUID>` | API key for the corresponding model connection |
| `Private/speech-api-key` | Remote speech API key |
| `GenerationRecovery/<operation UUID>.json` | A separate recovery record for each interrupted reply; it may contain text or reasoning not yet archived. Older `InterruptedGeneration.json` records can still be read |
| `ResourceTransaction/` | Temporary backups and recovery records during a save transaction |

System preferences also hold small amounts of state, such as the selected chat and remote speech permissions by receiving site. Permission records contain no chat text or API keys and can be reset in About. WebKit uses nonpersistent website data storage; page and resource caches serve the current runtime and are not developer-operated cloud storage. The app does not automatically upload diagnostic logs to the developer.

## 3. Storage and protection

Content is stored locally as JSON, images, and original resource files. Main state persistence uses a serial writer, atomic replacement, file coordination, and transaction recovery to reduce overwrites caused by interrupted writes or external changes. Older whole-library storage migrates to individual resource files while preserving chat and reply identities.

Dedicated API key files contain UTF-8 text. Their files and directories have access permissions, operating-system file protection, and backup-exclusion flags. The current version does not use the Keychain or read or delete entries created there by older versions; enter old keys again. System file protection permits access after the device's first unlock and does not require a fresh unlock for each access.

Local JSON and images have no additional app-level encryption or separate password. Anyone with authorized access to the device, shared directory, exported files, or backups may be able to read them. Do not put credentials in shareable chats, cards, presets, or scripts. Sensitive fields inside imported content do not automatically become dedicated keys covered by backup exclusion.

## 4. Backups, exports, and space

Open **Settings → Data Management → Export All App Data** and wait for compression to finish. Choose where to save the ZIP file in the system file picker. It includes chats, libraries, settings, connection profiles, message drafts, notebook entries, plugins, backgrounds, and the Recycle Bin. Dedicated API keys, interrupted generation records, and in-memory logs are excluded.

Under **Import All App Data**, choose a ZIP exported by the app or a legacy `.ptbackup` file. For older versions that only accept the original format, unzip the archive and select `PocketTavern.ptbackup`. Confirming replaces current data and Recycle Bin contents and clears local model and speech keys. Enter the keys again and grant permissions for model services, speech, external resources, and plugins as needed.

Open **Settings → Developer Options → Runtime Logs** or the generation logs for a chat. Export an individual log, or tap **Select** to save several records in one JSON file. Generation logs can include prompts, chat text, model responses, and reasoning.

Ordinary files in `Documents/` and `Application Support/` can enter Apple iCloud or computer backups according to your system settings. The `Private/` key directory and `GenerationRecovery/` are marked as excluded from backup. You may need to enter keys again after changing or restoring a device. System backups are not app-provided live synchronization.

Copies you share or export to iCloud Drive, another cloud drive, a computer, or a recipient are managed by that destination or recipient. Deleting content in the app does not delete those copies or system backups.

Each chat row shows its file size. The Recycle Bin shows the space occupied by its contents, which also counts toward Documents & Data for Pocket Tavern in iOS/iPadOS Storage.

## 5. Deletion and recovery

Restore documents removed in the app from Settings → Recycle Bin. Removing a character moves its associated chats there as well. Items stay in the Recycle Bin until you restore them or empty it. When you remove a document through system file management, the app follows the system's file state.

Restore Default Settings keeps chats, imported resources, drafts, the Recycle Bin, and keys. Delete All Data removes app-managed user and private files, including the Recycle Bin and model and speech keys. The iOS/iPadOS Offload App action generally preserves documents and data; use Delete App to remove the app and its data from the device. None of these actions guarantees secure erasure of storage media or deletes old Keychain entries, original import files, your photo library, external copies, system backups, or information retained by third-party services.

Deleted data may be unrecoverable. Back up important content before deleting it. Request deletion of third-party service data directly from that provider.

For local-data and privacy questions, use the [support process](../../SUPPORT.md). Do not send keys or unredacted private files.

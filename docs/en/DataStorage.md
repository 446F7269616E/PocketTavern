# Pocket Tavern Data Storage

[简体中文](../zh-Hans/DataStorage.md) · [Privacy Policy](Privacy.md) · [Help & Support](Help.md) · [Documentation](../README.md)

Updated December 19, 2026

To recover a deleted chat, start with **Settings → Recycle Bin**. To move to another device or keep a copy of your library, open **Settings → Data Management**. Both editions use the same backup format.

## Back up or move to another device

1. On the original device, tap **Export All App Data**. After compression finishes, save the ZIP outside the app folder somewhere you can access from the new device. Protect this file. It may contain entire conversations and items in the Recycle Bin.
2. If the destination device has data you want to keep, export a separate backup first. **Importing replaces the current library and Recycle Bin. The two libraries will not merge.**
3. On the destination device, tap **Import All App Data**, select an app-exported ZIP or a legacy `.ptbackup` file, and confirm. For versions that accept only the older format, extract `PocketTavern.ptbackup` from the ZIP.
4. After a successful import, reenter the required model and speech keys, review the recipients, and grant permission again. In the full edition, reauthorize external resources and executable plugins as needed.

| Included in an app backup | Excluded from an app backup |
| --- | --- |
| Chats and reply versions, libraries, character drafts, unsent input, Draft Notebook entries, plugins and snapshots, backgrounds, Recycle Bin, settings, and connection profiles | Dedicated keys, generation recovery records, in-memory logs, caches, welcome screen acceptance, and permission to send data to services |

Backups preserve original fields in imported content. Credentials written into chats, scripts, or imported files may travel with them. App backups and system backups are separate. Neither provides live sync.

## Delete, restore, or reset

| Action | Result |
| --- | --- |
| Remove a chat or character in the app | The item goes to the Recycle Bin. Removing a character moves its chats there too. Restoring a chat also restores its character if the character is still in the bin. |
| Empty the Recycle Bin | Removes recycled documents and associated unsent drafts. Items have no automatic expiry, use device storage, and are included in full backups. |
| Delete a single message, remove an API connection, or delete a document directly in Files | These actions bypass the app’s Recycle Bin. You cannot undo them there. |
| Reset to Default Settings | Resets preferences and model and speech permissions and removes the local photo background. Keeps chats, imports, drafts, the Recycle Bin, connection profiles, and keys. |
| Delete All Data | Clears app-managed documents and private data, including the Recycle Bin, connections, model and speech keys, and permissions. The welcome screen acceptance record remains. |
| Offload or delete the app in system storage settings | **Offload App** keeps documents and data. **Delete App** removes the app and its local data. See [Apple’s storage guide](https://support.apple.com/en-us/108429). |

These actions leave original files outside the app folder, your photo library, exported copies, system backups, and data held by providers intact. Manage external copies at their destination or contact the recipient.

## Find documents in Files

Open **Files → On My iPhone / On My iPad**, choose **Pocket Tavern** or **Pocket Tavern +**, then open **TavernPocket**. Paths below are relative to `Documents/TavernPocket/`. Documents use the app’s own JSON structure, which can differ from the import format. Keep your originals.

| Directory | Contents |
| --- | --- |
| `Chats/` | One document per chat, including messages, reply versions, favorites, unread state, and chat variables |
| `Characters/`, `Character Drafts/` | Character cards and drafts in progress |
| `Presets/`, `World Books/`, `Personas/`, `Themes/` | Presets, world books, persona cards, and themes |
| `Drafts/` | Draft Notebook entries. Unsent text in individual chats lives in the private folder. |
| `Plugins/`, `PluginSnapshots/` | Plugin records and retained original packages |
| `Backgrounds/`, `Recycle Bin/` | Chat backgrounds and recycled documents grouped by type |

The chat list shows each chat’s file size. The Recycle Bin shows the space its contents occupy. The system’s Documents & Data total also includes other app files.

## Private files and keys

The app does not share `Library/Application Support/TavernPocket/` through Files.

| Path | Contents |
| --- | --- |
| `state.json`, `plugins-index.json` | Preferences, connections, selections, resource and plugin indexes, and temporary generation variables |
| `ComposerDrafts.json` | Unsent text for each chat |
| `Private/api-key-<UUID>`, `Private/speech-api-key` | Keys for individual model connections and the separate speech key |
| `GenerationRecovery/` | Recovery records that may contain unarchived reply text or reasoning |
| `ResourceTransaction/` | Temporary backups and recovery records during saves |

Ordinary files may enter iCloud or computer backups depending on system settings. The app marks `Private/` and `GenerationRecovery/` for exclusion from system backups. Dedicated keys are text files protected by the operating system and available to the app after the first unlock following a restart. The current version does not access legacy Keychain entries. Reenter keys after upgrading if needed.

## Export logs

Open **Settings → Developer Options → Runtime Logs** or the generation logs in a chat. Export one entry or tap **Select** to save multiple records as JSON. Generation logs may contain prompts, chat text, model replies, and reasoning. Exported files remain after you turn logging off. Follow the [support guide](../../SUPPORT.md) to remove sensitive material before reporting an issue.

# Pocket Tavern — Privacy Policy

[简体中文](../zh-Hans/Privacy.md) · [Documentation](../README.md) · [Repository](https://github.com/446F7269616E/PocketTavern)

**Last updated: December 15, 2026**

## 1. Scope and contact

This policy explains how Pocket Tavern handles information. The independent developer is responsible for the app's own processing; use the [support process](../../SUPPORT.md) for contact options. This policy describes when the app sends information to third parties. See each provider’s privacy policy for how it handles information it receives.

## 2. Data collection

The developer does not collect user data through Pocket Tavern, including chats, imported files, usage records, or device identifiers. The app requires no account and includes no telemetry, advertising, or analytics service. If you email support, the developer receives your email address and the message and attachments you send.

When you import files or photos, the app uses the system picker to read the items you select. Editing, prompt assembly, variable processing, and chat rendering all take place on your device. System speech playback requires no microphone access or speech recognition.

When you authorize a model or remote speech service, requests go directly to the provider you select. In the full edition, scripts, external resources, and plugin downloads can also contact their respective hosts. Opening online documentation takes your browser to the site hosting it. The sections below describe what each feature sends and how permissions work.

## 3. Data storage locations

| Location | What is stored there |
| --- | --- |
| App folder in Files (`Documents/TavernPocket/`) | Chats, character cards, presets, world books, persona cards, themes, notebook drafts, and plugins. You can open, share, or delete these files in Files and manage documents in the system’s app storage settings. |
| Private app folder (`Library/Application Support/TavernPocket/`) | Connection settings, resource indexes, unsent message drafts, and generation recovery records. Model and speech API keys are stored separately in `Private/`. They use system file protection, are excluded from backups, and are inaccessible through Files sharing. |
| Memory | When generation logging is enabled, request and response bodies and processing records stay in memory. Turning logging off or ending the app process clears them. |

The developer operates no chat relay, cloud storage, or sync service. Depending on your device settings, local documents may be included in iCloud or computer backups. Anyone with access to the documents can read their JSON and resource files. The app does not apply separate end-to-end encryption to all content. For a directory guide and deletion instructions, see [User Data Storage](DataStorage.md).

You can save an app backup or selected logs to a destination you choose. Generation logs can contain request and response bodies. Exported copies remain after you turn logging off. Dedicated key fields are excluded from app backups, logs, chat exports, and script data. Credentials you paste into a chat, imported file, or script are saved with that content and follow its backup settings. The app does not access the Keychain. Keys saved there by older versions are neither migrated nor deleted and must be entered again after upgrading.

## 4. Model requests

When you generate a reply through an API connection you configured, the selected model provider receives the information the app sends to the model. Depending on your settings, that can include your input, conversation history, character and persona card content, preset prompts, world-book entries selected for the request, variables inserted into prompts, and generation settings. The app uses your endpoint credentials to authenticate those requests.

The app sends requests directly to the service you choose. Manual configuration checks run on your device. Fetching the model list contacts that service and sends the necessary authentication and network information. The provider may receive metadata such as your IP address and may log, retain, use for training, or transfer data to other regions or recipients under its own policies. Enabled scripts can also request generation through compatible interfaces. Review the selected provider’s policy and the request content before sending.

The connection editor shows the model service endpoint and the data requests can contain. A connection can fetch a model list or generate a reply only after you give explicit permission. Turn off the permission in API Connections. A change to the endpoint or protocol requires new permission. Contact the provider to ask about data already sent or retained, or to request deletion.

## 5. Text-to-speech

System speech is the default. It uses Apple's speech synthesis framework and available system voices; Pocket Tavern does not send that text to a developer-operated speech server. Voice downloads or other operating-system behavior are governed by Apple and your device settings.

If you configure and select a remote speech service, Synthesize and Preview sends the original text you entered. Chat playback sends the selected reply text, voice, speed, and necessary authentication to that service. Its privacy and retention rules apply. Remote speech is optional. Opening settings or saving does not contact the service, and the app does not request a speech model directory.

Remote speech settings show the receiving site and content and require separate permission. Connecting a model service does not authorize remote speech. Speech permission is saved locally by receiving site (scheme, host and port) and shared by speech configurations for that site. Turn it off in speech settings or reset remote speech permissions in About. Restore Default Settings and Delete All Data also clear it. System speech needs no remote speech permission.

## 6. Imported scripts and external resources

In the full edition, importing and enabling a third-party script can lead to data leaving the app. Within the access the app gives it, a script can read messages, variables, presets, and settings. When the script can access the network, it can send that data to external services it chooses. A compatible script may also modify exposed data or request model generation. Enable scripts only from sources you trust.

The app shows the permissions for an installed executable plugin and asks for confirmation before enabling it. Approval is kept on your device for the current version of the content. Disable the plugin to revoke approval. Scripts use the app's provided interfaces to access app data. The app's web runtime denies camera, microphone, and motion access.

The App Store edition renders imported content locally without loading remote images, styles, fonts, or media. If you allow external resources in the full edition, images, styles, fonts, media, scripts, and pages may contact their hosts. These hosts may receive your IP address and request details and process the data under their own policies.

Confirming enables Settings → Chat & Scripts → Load External Resources. That switch controls later app-managed loads. You can turn it off, disable the relevant script, or turn off the chat runtime. The recipient handles any data it has already received.

## 7. Downloads and support

When you import a script or plugin from a URL, or update saved remote content, the app contacts the source and associated download hosts. Those hosts can receive your IP address, request path, any query parameters in the link, and other network information. The app uses links with query parameters for the current download only. It can save other source links with the item on your device so you can view the source and request an update. New imports start disabled. You can confirm that you want to enable compatible content after import, or review it before enabling it later.

Opening the project repository, help pages, issue links, or upstream resources contacts the relevant website in your browser. Sites can receive network information and, when you sign in, account information under their own policies.

If you email support, the developer receives your address and the content and attachments you choose to send. They are used to respond, investigate the issue, and meet applicable legal obligations, and retained only as needed for those purposes. Do not include credentials or unnecessary private content. The app does not sell personal information or provide an advertising data-sharing feature.

## 8. Your choices, retention, and deletion

Chats and resources moved to the Recycle Bin remain on the device until restored or the bin is emptied. Recycled files can also be included in system backups. You can disable scripts, revoke external-resource or remote speech permission, and remove configured model connections. Restore Default Settings keeps chats, imports, the Recycle Bin, and saved keys. Delete All Data removes app-managed local data, including the Recycle Bin and model and speech keys. Offload App on iOS or iPadOS can retain documents and data. Legacy Keychain entries are managed separately. See [User Data Storage](DataStorage.md) for directories and instructions.

Deleting local data does not delete copies you exported, operating-system backups, emails you sent, or information already retained by third-party providers. Manage those copies with the relevant recipient or service. To request deletion of information sent directly to the developer or exercise applicable access, correction, deletion, objection, or other privacy rights, contact the email above. Rights and exceptions depend on applicable law. We will explain any required identity check and respond as required by that law.

## 9. Children, security, and changes

The app is not directed to children below the minimum age permitted by applicable law and the App Store. Parents or guardians concerned about information sent directly to the developer can contact us.

The app uses operating-system storage and credential protections, but no device, network, or imported script is risk free. Choose trusted services, use secure endpoints, protect your device, and avoid importing untrusted executable content.

Material policy changes will carry a new revision date and be communicated where required by law. Where a change requires consent or a new permission, it will be requested before the relevant processing. For questions, use the [support process](../../SUPPORT.md).

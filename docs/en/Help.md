# Pocket Tavern Help & Support

[简体中文](../zh-Hans/Help.md) · [Feature Guide](Features.md) · [Compatibility Notes](Compatibility.md) · [Documentation](../README.md)

## Send your first message

At first launch, read the [Terms of Use](Terms.md) and [Privacy Policy](Privacy.md) on the **Responsible Use** screen. If you agree, select the checkbox and tap **Get Started**.

A new library includes **User Guide** and **Coding Assistant** chats. **A working model connection is all you need for your first reply.** You can add your own character card, preset, and persona card later. If you tap **Skip for Now**, you can resume **Chat Setup** from the chat list.

1. Add a connection in **Chat Setup** or open **Settings → API Connections**. Choose the protocol and enter the API address and any required key from your provider.
2. Choose a model using the table below. Review the destination under **Third-Party Services and Data Sharing**. Both fetching a catalog and sending a message require permission.
3. Save the connection and open **Coding Assistant** or your own character chat. Tap the connection button at the top of the chat to confirm the connection and model.
4. Type and send a message. Your provider may charge for usage. To explore the app first, browse the alternate greetings in **User Guide**.

| What your provider offers | What to do |
| --- | --- |
| A model catalog | Grant permission, tap **Connect**, and choose a model. If the catalog is empty, enter a model ID from the provider’s documentation. |
| Only a model ID | Under **Compatibility settings → Model catalog**, choose **Configure model manually**. Enter the ID and tap **Check manual configuration**. This check runs offline. |

## Common questions

- **Can I send with an orange light?** Orange means the manual configuration passed a local check. You can send after granting permission. The first successful reply turns the light green. In catalog mode, green can simply mean the catalog is reachable.
- **Why can’t I send?** Check the connection, model ID, and permission selected for this chat. If the light is red, check the protocol, address, and authentication method, then reconnect or repeat the manual check.
- **How do I use my own character?** Import a character JSON or a PNG with embedded character data from **Chat Setup** or the character library. Select the character and start a chat. An ordinary portrait lacks the required data.
- **Where is Plugins?** The third tab in the App Store edition is **Regex**. See the [edition comparison](Compatibility.md) for supported imports and features.
- **Recovering a chat or moving devices?** Start with [the Recycle Bin and backup guide](DataStorage.md). Importing a full backup replaces the current library.

For other questions, [contact support](../../SUPPORT.md). Report vulnerabilities or exposed keys [privately](../../SECURITY.md).

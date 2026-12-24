# Send a file to your own device

[简体中文](device-inbox-guide.zh-CN.md) · [Get Relayium](https://relayium.com/apps) · [Device Inbox](https://relayium.com/device-inbox)

For a one-time transfer with both screens open, use the browser on each device.
For a file you want to pick up later on your own device, use Device Inbox.
To share with someone who uses a different account, send an encrypted link.

## Try it with a small file

1. Install the receiver on the destination. On iPhone or iPad, use the [App Store](https://apps.apple.com/app/id6801142976). Sign in to the same Relayium account on both devices.
2. Open Device Inbox on the destination. Choose **Ask every time** for a first transfer. Choose automatic receiving only if you want files from this account saved without a prompt.
3. On the sending device, open [Device Inbox](https://relayium.com/device-inbox), select the destination by name, choose a file and confirm. Check the destination name before sending.
4. Open Relayium on the receiving device, approve the request if prompted and check the saved file. On iPhone or iPad, open **Files → Browse → On My iPhone / On My iPad → Relayium → Received**.

## Which version should I use?

| Platform | How to get it | How receiving works |
| --- | --- | --- |
| Browser | [Web](https://relayium.com/) | Use it to send to a registered device. For direct browser transfers, keep both pages open. |
| iPhone and iPad | [App Store](https://apps.apple.com/app/id6801142976), iOS 16 or iPadOS 16 or later | The app saves files to Received. Reception may continue briefly after switching apps. Reopen Relayium to catch up. |
| Mac | [Direct download or Mac App Store](https://relayium.com/apps) | Choose a receive folder and keep the app running. The two channels update independently. |
| Android | Direct APK preview | Keep Relayium open to receive. Export a copy from the app to keep it outside app storage. Stored-link uploads can continue with a foreground notification. |
| Windows | Unsigned x64 desktop preview or CLI | Choose a receive folder. Keep the app running or run the CLI receiver. The preview has no automatic updates. |
| Linux | [CLI](device-inbox-cli.md) | Configure a receive folder and a running receiver. The CLI guide covers service setup. |

## Common questions

**Why is the destination missing?** Check that the accounts match and Receiving is enabled on the correct device. Reopen Relayium there, then refresh the sender’s device list.

**Where did a browser download go?** Check the browser’s downloads. The Received folder above belongs to the iPhone and iPad app.

**Can I close the receiver?** A queued delivery can wait for the receiver to reconnect before it expires. Keep the app running until the file arrives if you need it now.

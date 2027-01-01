# Install Mixdeck on your iPhone (Windows)

You need a Windows 10 or 11 PC, an iPhone with **iOS 17.4 or later** (what the current AltStore needs), a USB cable and an Apple ID. A free Apple ID works.

Type your Apple ID and password only into iTunes, AltServer or AltStore, on your own PC and iPhone.
Never put them in a chat, a GitHub page or this project.

> **You need AltServer 1.8.8 or later (out since 30 December 2026).** Version 1.8.7 says "Your account information was
> entered incorrectly (-20970)" even when the password is right. If you have it, install the new one over it (step 1.2).
> Don't type your Apple ID into unofficial "fixed" copies.

## 1. Set up the PC (once)

1. Install [iTunes from the Microsoft Store](https://apps.microsoft.com/detail/9pb2mz1zmb1s). See [Which iTunes?](#which-itunes)
2. Download [AltServer for Windows](https://cdn.altstore.io/file/altstore/altinstaller.zip), extract the zip and run `setup.exe`. The installer isn't digitally signed, so Windows may warn about an unknown publisher. Only use the copy from this link.
3. Search for **AltServer** in the Start menu and choose **Run as administrator**. If Windows asks, allow it on **private networks**. Its icon appears near the clock. If Windows has your home network set to Public, refreshing without the cable may not work.

## 2. Put AltStore on the iPhone (once)

1. Plug in and unlock the iPhone. Tap **Trust** if asked.
2. Open iTunes, sign in with your Apple ID, click the iPhone button, open **Summary**, tick **Sync with this iPhone over Wi-Fi** and click **Apply**.
3. Click the AltServer icon, choose **Install AltStore**, then your iPhone. Enter your Apple ID there.
4. On the iPhone, open **Settings > General > VPN & Device Management** (the name varies), tap your Apple ID and tap **Trust**. This needs internet. If AltStore isn't on the Home Screen, restart the iPhone.
5. Open **Settings > Privacy & Security > Developer Mode**, turn it on and restart. After the restart, unlock the iPhone, confirm, and enter your passcode. The switch only shows up once AltStore has been installed or the iPhone has been paired with developer tools.

## 3. Install Mixdeck

1. On the iPhone, open [the latest release](https://github.com/jamalscott223-ops/mixdeck/releases/latest) in Safari and download one file:
   - **`Mixdeck-<version>.ipa`**: the full app. Pick this one first.
   - **`Mixdeck-<version>-NoShare.ipa`**: the same app without the Mixdeck button in the iPhone share menu. Use it if the full one will not install or you are out of app slots. You can still paste links inside the app.
2. Keep AltServer running on the PC, with both devices on the same home network, or leave the cable in.
3. Open AltStore, go to **My Apps**, tap **+** and choose the IPA from **Downloads**.

The share button is a small second app inside Mixdeck. With a free Apple ID it uses one extra App ID (you get 10 at a time, and each expires after a week), and it may count towards the 3-app limit.

To get updates inside AltStore, open Mixdeck's **Settings** and tap **Get Updates in AltStore**, or add this address under **Sources** yourself. It installs the full app:
`https://github.com/jamalscott223-ops/mixdeck/releases/latest/download/altstore-source.json`

## 4. Refresh it every week

- With a free Apple ID, Mixdeck and AltStore stop opening **7 days** after they were last signed.
- AltStore tries to refresh them by itself while AltServer is running and both devices are on the same home network. Let AltServer start with Windows.
- To do it yourself, open AltStore, go to **My Apps** and tap **Refresh All**. Every few days is safest.
- **Missed it?** The app will not open, but it is still installed with its data. Do not delete it. Refresh it in AltStore. If AltStore has expired too, use AltServer's **Install AltStore** again without deleting AltStore, then refresh Mixdeck.
- A free Apple ID allows **3 sideloaded apps** active at once. AltStore can deactivate one to make room, or you can switch to the NoShare file.

## Which iTunes?

AltStore's own pages disagree:

| Page | Last updated | Says |
| --- | --- | --- |
| [How to Install (Windows)](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) | 7 December 2026 | Use iTunes from the Microsoft Store. iCloud is no longer needed. |
| [Troubleshooting Guide](https://faq.altstore.io/altstore-classic/troubleshooting-guide) | 23 April 2024 | Remove the Microsoft Store version and get iTunes from Apple. |

Follow the newer page first. If AltServer still cannot find the iPhone or sign in, uninstall the Store version,
install [iTunes from Apple](https://www.apple.com/itunes/) (scroll to "Looking for other versions?" and choose Windows), restart the PC and try again.

## If something fails

- **Could not find AltServer:** check that it is running, that both devices are on the same home network (not a school or public one), and that Windows Firewall allows it. Plugging in the cable avoids Wi-Fi problems.
- **No Trust prompt on the iPhone:** in Task Manager's startup apps, make sure [iTunes Mobile Device Helper](https://support.apple.com/en-us/109054) is enabled.
- **Sign-in or 2FA errors:** update to AltServer 1.8.8 or later, then use its **Install AltStore** again so the iPhone gets the matching AltStore. Check the PC's date and time.
- **-22411 or -20209 with AltServer 1.8.8:** [some](https://github.com/altstoreio/AltStore/issues/1924) [people](https://github.com/altstoreio/AltStore/issues/1934) still get these. Wait a while and try again before changing anything on your Apple ID.
- **Anything else:** look up the code on [AltStore's error page](https://faq.altstore.io/altstore-classic/error-codes).

Checked against AltStore's pages and update feed on 1 January 2027.

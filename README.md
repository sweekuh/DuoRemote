<p align="center">
  <img src="DuoRemote/Assets.xcassets/TapMark.imageset/tap-mark.png" width="92" alt="">
</p>
<h1 align="center">Distant Tap</h1>
<p align="center"><strong>Your Mac is a tap away.</strong></p>

Check a long-running task, answer a dialog or open an app from your iPhone or iPad. Distant Tap connects to the desktop you already use through macOS Screen Sharing. You don’t need a separate Mac app for desktop access.

<p align="center">
  <img src="docs/screenshots/setup.png" width="34%" alt="First connection guide and offline demo">
  <img src="docs/screenshots/macs.png" width="34%" alt="Saved Macs in Distant Tap">
</p>

## Connect your first Mac

1. On an awake Mac, open **System Settings → General → Sharing**. Turn on **Screen Sharing** and allow access for your account. If you already use Remote Management, check that your account can observe and control the screen there.
2. Connect both devices to a trusted local network. For access away from home, connect both devices to [Tailscale](https://tailscale.com). Keep Screen Sharing off the public internet.
3. Tap **Add Mac**. Find a nearby Mac or enter its address. A Tailscale IP or [MagicDNS](https://tailscale.com/kb/1081/magicdns) name works away from home. Sign in with your Mac account.

You can also **Try the demo** without a Mac. The practice desktop and sample permission dialog run entirely on your device.

## Using Distant Tap

- **Look around first.** Sessions start in Observing. Pinch to zoom and drag to look around. Switch to Controlling to use the trackpad, direct touch or keyboard.
- **Answer a pop-up.** Distant Tap reads supported English button labels on your device. Check the preview before tapping. A dialog button takes control and clicks on the Mac, even from Observing. Some system prompts require someone at the Mac.
- **Reach small targets.** Use the magnifier to aim, tap with two fingers to right-click and drag with two fingers to scroll.
- **Work with text.** Use the keyboard, Mac shortcuts or on-device Dictate. Copy from the screen with Live Text. Check the active field before typing or pasting.
- **Use the space you have.** Connect a trackpad or a keyboard. With a keyboard, the Mac fills the screen and the keys go away; once you take control the buttons do too. Tap with three fingers to bring them back. Half-fold an iPhone Duo to use it like a laptop: the Mac above, a full Mac keyboard and a trackpad below, with keys you can hold (⌘Tab, ⌘-click) and three-finger swipes between desktops.
- **Try the experimental [Voice deck](docs/VOICE-DECK.md).** [Live Mic](docs/LIVE-MIC-CLIENT.md) sends audio to a paired Mac over Tailscale. It requires a separate receiver and virtual audio input. Dictate works independently.

Requires iOS or iPadOS 27.1 or later. The screenshots above use demo data. See the [draft App Store listing](docs/APP-STORE.md).

## Security

- macOS Screen Sharing does not encrypt the screen contents or your keystrokes beyond the sign-in. Use Tailscale or a network you trust.
- The app cannot verify the identity of the Mac it connects to. If you connect outside Tailscale, a fake server on that network could capture your Mac's password.
- A saved password is sent automatically only when the Mac is reached through Tailscale (its name resolves to Tailscale addresses that are routed through the Tailscale tunnel), and only to a macOS sign-in. Otherwise the app warns and asks first. "Allow outside Tailscale" in Edit Mac turns this off for one Mac, and also allows Macs that ask for a plain VNC password.
- Passwords are stored only in this device’s Keychain.
- Distant Tap has no account system, usage tracking or developer-operated relay. The app checks saved Macs for reachability and looks for nearby Macs when you ask.
- The app reads your device’s clipboard only when you tap Paste, and iOS asks first ("Allow Paste"). Text from the Mac's clipboard and Copy text from screen's Copy all stay on this device (no Handoff) and expire after 10 minutes; Live Text's own Copy menu works like any other copy.
- Copy text from screen runs Live Text on the phone; the snapshot never leaves it.
- The app switcher shows a blank cover instead of the app, including any open sheet.
- Third-party keyboards are turned off in the app. The text box's lock button hides what you type and turns off autocorrect and suggestions, for typing passwords.
- Paste to Mac types the text. Line breaks use Shift-Return. Apps such as Terminal may interpret that as Return and execute a command. Text with line breaks or over 2,000 characters asks first.

See [known limitations and security reporting](SECURITY.md).

## Building

The Xcode project, scheme and Swift module keep their original technical name, `DuoRemote`. The app displays **Distant Tap**. The [1024 px icon](DuoRemote/Assets.xcassets/AppIcon.appiconset/icon-1024.png) is the source for the in-app mark. Run `tools/render-icon.sh` on macOS to refresh the smaller image after changing it.

You need a Mac with Xcode 27 and an iPhone or iPad running iOS/iPadOS 27.1 or later. A free Apple account is enough to run it on your own phone.

1. Clone the repo and open `DuoRemote.xcodeproj` in Xcode.
2. Select the **DuoRemote** project in the sidebar, then the **DuoRemote** target → **Signing & Capabilities**.
3. Choose your **Team**, and change the **Bundle Identifier** to something unique to you.
4. Connect your iPhone or iPad, choose it as the run destination at the top of the window, and press **Run** (⌘R).
5. The first time, the iPhone asks you to trust the developer: **Settings → General → VPN & Device Management**, then your Apple account.

To keep your signing settings out of git, you can instead create `Config/Local.xcconfig` (the `Config/` folder is already there; git ignores this file) with:

```
DEVELOPMENT_TEAM = YOURTEAMID
APP_BUNDLE_ID = YOUR_UNIQUE_BUNDLE_IDENTIFIER
```

To try it without a device, choose any iOS 27.1+ simulator as the run destination; the simulator needs no signing.

Run the tests with **Product → Test** (⌘U). They use Swift Testing and need no network or Mac.

Metal shaders are compiled when the app runs, so you don't need to download the Metal Toolchain.

## Third-party notices

- [RoyalVNCKit](https://github.com/royalapplications/royalvnc) 1.1.0, MIT licensed, vendored in `Vendor/RoyalVNCKit` with patches listed in `Vendor/RoyalVNCKit/PATCHES.md`. Its license is in `Vendor/RoyalVNCKit/LICENSE`.
- [CryptoSwift](https://github.com/krzyzanowskim/CryptoSwift), used by RoyalVNCKit (royalapplications fork). Copyright (C) 2014-3099 Marcin Krzyżanowski. This product includes software developed by the "Marcin Krzyzanowski" (http://krzyzanowskim.com/).
- Distant Tap builds on [DuoRemote](https://github.com/yezzer/DuoRemote) by Iestyn Lloyd-Wilkins, under the [MIT License](LICENSE).
- D3DES by Richard Outerbridge (public domain), with changes © 1998 Olivetti & Oracle Research Laboratory, included in RoyalVNCKit.

The full licence texts are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), and in the app under Settings → Acknowledgements.

This is an independent project and is not affiliated with, sponsored or endorsed by Apple Inc. or Tailscale Inc. Apple, iPhone, Mac, macOS, Live Text, TestFlight and Xcode are trademarks of Apple Inc., registered in the U.S. and other countries and regions. Tailscale is a trademark of Tailscale Inc. Other names are the property of their owners. Provided as-is, with no warranty. Use at your own risk.

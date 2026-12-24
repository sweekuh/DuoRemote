# App Store listing

English (U.S.), version 1.0. Everything here can be pasted into App Store Connect. `python3 tools/store/check.py` checks the length limits.

## Product page

| Field | Limit | Copy |
| --- | --- | --- |
| Name | 30 | Distant Tap: Remote Desktop |
| Subtitle | 30 | Control your Mac from iPhone |
| Promotional text | 170 | You left a job running on your Mac. See if it’s done, answer the dialog that’s holding it up, and get on with your day. Try the built-in demo first, no Mac needed. |
| Keywords | 100 | vnc,screen sharing,trackpad,keyboard,viewer,access,mouse,headless,server,shortcuts,dictate,work |
| Primary category | | Utilities |
| Secondary category | | Productivity |
| Copyright | | 2026 (the legal name on the developer account) |

Keywords leave out words already in the name and subtitle, other companies’ products and Apple’s trademarks.

## Description

You left a job running on your Mac. Is it finished, or is a dialog waiting for you? Open Distant Tap, see your real desktop and take control when you need to.

LOOK FIRST, THEN TAKE CONTROL
Every session starts in Observing. Pinch to zoom and drag to look around without touching anything on the Mac. When you’re ready, switch to Controlling to click, scroll and type.

ANSWER A DIALOG WITHOUT SQUINTING
When a supported dialog appears, Distant Tap reads its English button labels on your device and shows them as large buttons. Check the preview, tap your answer, and it clicks on the Mac. Some protected prompts still need someone at the Mac.

A REAL MAC KEYBOARD
Use ⌘, ⌥, ⌃ and ⇧ with any key. Hold ⌘ in the laptop layout and the keys show what they do: Copy, Paste, Undo, Save.

MADE FOR THE SCREEN YOU HAVE
• iPhone: a trackpad, a keyboard or direct touch, with one-tap zoom for small targets.
• iPhone Duo: half-fold it like a laptop, with your Mac above and a full keyboard and trackpad below.
• iPad: the same laptop layout in portrait.
• Connect a hardware keyboard and your Mac can fill the screen.

SPEAK, COPY AND PASTE
Dictate types what you say, using speech recognition on your device. Copy text straight from the Mac’s screen with Live Text. Paste from your iPhone, with a check before long or multi-line text.

PRIVATE BY DESIGN
• No account, ads or tracking, and no relay server of ours in between.
• Saved passwords stay in this device’s Keychain.
• A saved password is sent automatically only over Tailscale, unless you change that for a Mac.
• The app switcher shows a cover instead of your desktop.

WHAT YOU NEED
• A Mac you’re authorized to control, awake, with Screen Sharing or Remote Management turned on. There’s nothing extra to install on it.
• The same trusted network, or Tailscale on both devices when you’re away from home. Screen Sharing on its own doesn’t encrypt what’s on screen, so don’t open it to the internet.
• iOS or iPadOS 27.1 or later.

No Mac nearby? Tap Try the demo to practice on a sample desktop.

Live Mic, an optional experimental feature, needs a separate receiver and a virtual audio input on the Mac.

## Screenshots

Finished files are in `docs/store/`. The app’s screens come from the app itself: iPhone from the simulator, iPhone Duo and iPad from `StoreRenderTests`, which places the desktop where the app draws it. The desktop is a made-up sample from `tools/store/desktop.html`, with no real person’s data.

| File | Headline | Shows |
| --- | --- | --- |
| iphone-1 | Check on your Mac from lunch. | Zoomed in on an export, observing |
| iphone-2 | It’s waiting for an answer. Tap. | The dialog card with large buttons |
| iphone-3 | Your phone is the trackpad. | Zoomed to the pointer, in control |
| iphone-4 | Type like you’re sitting at it. | The keyboard deck |
| duo-1 | Fold it halfway. Now it’s a laptop. | The Mac above, full keyboard and trackpad below, tilted at the fold |
| duo-2 | Hold ⌘. The keys show what they do. | Close-up of the shortcut labels |
| duo-3 | Bring a keyboard. Get the whole screen. | Full screen, landscape |
| ipad-1 | Your Mac up top. A full keyboard below. | Laptop layout in portrait |
| ipad-2 | Nothing on screen but your Mac. | Full screen, landscape |

Sizes in pixels, portrait: iPhone 1206 × 2622 and 1320 × 2868, iPhone Duo 2007 × 2853, iPad 13-inch 2064 × 2752. Apple needs the medium iPhone size, and the iPad size for as long as the app runs on iPad. It takes up to 10 per size, with no transparency.

## App Review notes

> Distant Tap is a general-purpose remote desktop client. It mirrors the whole desktop of a Mac the user is authorized to control, through the Screen Sharing or Remote Management service built into macOS. It doesn’t stream or sell software.
>
> To review without a Mac: open the app and tap Try the demo. A sample desktop opens on the device, with no network connection. Tap Observing to take control, use the trackpad and keyboard, and answer the sample dialog.
>
> To review with a Mac: turn on System Settings → General → Sharing → Screen Sharing, put both devices on the same network, tap Add Mac and sign in with a Mac account. Tailscale is optional.
>
> No account is needed. The microphone is used only when the user starts Dictate (speech is turned into text on the device) or Live Mic (sends audio to the user’s own Mac, and needs a separate receiver).

Attach a short video of a real session, including answering a dialog.

## Before submitting

- [ ] Privacy policy URL. Required, and the app must link to it too.
- [ ] Support URL with a way to reach you. Required.
- [ ] `PrivacyInfo.xcprivacy`, declaring the UserDefaults and system boot time APIs. It isn’t in the project yet.
- [ ] Decide on the icon. It closely resembles a translucent iMac, and guideline 5.2.5 and Apple’s trademark rules cover lookalikes of Apple products.
- [ ] Try each feature above on a real iPhone with a real Mac. Remove any that doesn’t hold up.
- [ ] App Privacy answers. “Data Not Collected” fits what the app does today.
- [ ] Age rating questions and EU trader status.
- [ ] Rename the app from DuoComputer in App Store Connect.

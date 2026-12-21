# DuoComputer Live Mic client (prototype)

Live Mic is distinct from Dictate: it forwards audio to the selected Mac, not text to its focused window. The app never records or stores it. The Mac needs a separate private receiver and a macOS input device for the destination app. Installing the iOS app alone does not make one appear.

1. On the saved Mac’s card, tap **… → Set up Live Mic**. You can also open **Live Mic** from the remote screen.
2. Paste the receiver token and tap **Save receiver**. The address is suggested when the saved Mac has a known Tailscale DNS name; use **Change address** if needed. The setup stays open while you copy the token from another app. Save works without a screen-sharing connection, stores the pair in device-only Keychain, and never starts audio.
3. Connect to the Mac over Tailscale and tap **Control**. Tap **Skydive + Live Mic** for voice, or open **Live Mic → Start Live Mic** to just forward audio. The first start asks for microphone permission. Neither path starts capture until the authorized receiver is ready.
4. Tap **Live Mic: Stop** to end the capture, or **Forget receiver** in the configuration to remove the saved link. Observe mode, loss of the remote session, backgrounding, or an interruption also stop capture. Reconnect does not restart it.

The client requires a trusted HTTPS certificate for the WSS endpoint, rejects redirects, and checks that the endpoint resolves over Tailscale to the verified VNC peer. It accepts a single `ready` text message after the upgrade; outgoing audio is 16 kHz 16-bit mono PCM, exactly 640 bytes per binary frame. The queue is in memory only, drops the oldest audio under pressure, and cancels with the socket. URLSession independently resolves the certificate hostname; the supported arrangement is a private Tailscale route, not Funnel.

Before distributing: verify actual input and stop behavior on iPhone with an approved receiver and macOS virtual audio device; try Observe, disconnect, reconnect, Mac switch, app background, and interruption. Confirm the Skydive input meter and a short harmless speech test separately. A signed iPhone install, real microphone, network and Skydive test are not claimed by a generic SDK build.

## Skydive + Dictate

Skydive never starts DuoComputer dictation. Once the private receiver is configured, tap **Skydive + Live Mic** from an authenticated Tailscale Control session. DuoComputer invokes Control–Space and starts the authorized Live Mic connection. In Skydive on the Mac, choose Voice if needed. Control–Space toggles the launcher; if it closes an already open window, reopen it with the keyboard shortcut. Use **Live Mic: Stop** to stop forwarding. **Dictate** remains a separate text tool and is not part of the Skydive shortcut.

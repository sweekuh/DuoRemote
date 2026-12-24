# Distant Tap Live Mic

Live Mic sends iPhone audio to this saved Mac's private receiver. Generic Dictate remains a separate text tool. Installing the iOS app alone does not provide the receiver, virtual microphone or Skydive input selection.

Open **Voice**, beside Trackpad and Keyboard. Save the receiver from the Mac card's **… → Set up Live Mic**, or Voice's receiver settings; saving never starts capture. Connect over Tailscale, choose Control, then deliberately prepare Skydive and start Live Mic. The Voice deck explains missing prerequisites and keeps receiver errors next to recovery actions.

**Mute phone mic** closes capture and transport. Explicit **Unmute phone mic** opens a new authorized connection without launching Skydive. **Stop Live Mic** ends the session and invalidates pending starts. Neither control establishes Skydive's listening or task state. No failure falls back to dictation. The current path has no return audio to the phone.

See [Voice deck behavior, layout and acceptance](VOICE-DECK.md), including the five-second mute check and physical-device gates.

The client keeps normal TLS validation, rejects redirects, and verifies that the private receiver resolves over Tailscale to the checked screen-sharing peer. The independently scoped token stays in device-only Keychain and the Authorization header, never URLs or logs. Capture starts only after receiver readiness. Audio is not recorded or retained; the in-memory queue is bounded, discards stale frames and is cleared on Stop. Observe, known lock, loss of session, host changes, background and audio boundaries stop capture; none of them, nor a remote-session reconnect, rearms it.

If the audio link itself drops after it has been live, for example because the Mac is too busy to answer, the client opens it again for up to a minute. The microphone is off in between, every attempt repeats the Tailscale route, peer and token checks, and Stop ends it. A first start that fails is reported, not retried.

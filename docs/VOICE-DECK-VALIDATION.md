# Voice deck validation — 21 December 2026

The change is based on the saved paired-Live-Mic/diagnostics baseline, in an isolated worktree. The original working tree, installed receiver, audio settings, signing configuration and phone installation were preserved.

## Dictation and Voice handoff

A delayed hidden-card check could resume Dictate after Observe and request Control again. The same check could run during a Live Mic start. Cancelling after Dictate Stop also left the final phrase eligible to type. A host replay of the session methods with simulated screen reads and microphone state reproduced all three failures. The fixed replay passed 11 cases, including a normal Dictate start, cancellation of unfinished text and inactivity during receiver lookup. The focused Swift suite passed 35 tests. These checks do not simulate the actual speech recognizer or verify Skydive mode.

## Continuous audio and receiver limits

The iOS SDK documents 100–400 ms buffers for the audio tap. At 100 ms a callback can contain five 20 ms wire frames. Sending these together exceeded the receiver's four-frame burst allowance. The client now requests 100 ms buffers and spaces messages on a monotonic clock. It keeps the six-frame queue and 120 ms expiry, checks eligibility before each send and drops stale audio after a stall. No synthetic silence is used in production. A link that drops after going live is reopened for up to a minute (see [Voice deck](VOICE-DECK.md)).

- A copied receiver with a counting sink accepted 80 of 100 frames in 100 ms batches before the change. The six-test loopback run accepted 99 of 100 with pacing. A longer run accepted 2,986 of 3,000 over one minute on one connection.
- These macOS tests run the Swift sender and loopback WebSocket against generated data. They also cover a silence interval, an actual absence of frames (timeout, then reconnect until Stop), mute and explicit unmute, and eligibility loss before and during capture.
- 32 focused Swift tests, 25 simulated audio scenarios, 11 receiver tests, the iPhone SDK type-check and the arm64 Simulator build-for-testing passed. Physical capture, real network delivery, virtual audio playback and Skydive reception still need a phone test.

## Live Mic startup and route checks

This branch includes the Live Mic fixes from TestFlight build 202612211609. The Voice deck keeps launcher preparation separate from capture. Use **Live Mic only** to test the microphone independently. Receiver settings still save the pairing without starting audio.

If both initial input lists are empty, Live Mic waits 150 ms for one more read before installing a tap. A verified single built-in mic gets a 250 ms settling period with the engine stopped. Only category or route configuration notifications with absent or empty history and a matching current input can defer history verification during this period. Malformed metadata, a known input change or an interruption still stops startup. The client watches for receiver closure while waiting and checks eligibility and input identity again before starting.

After startup, a category or route configuration notification with absent or empty history no longer stops capture if the engine is still running and the current input is the same single built-in mic. A changed or unidentified current input, a different previous input, malformed or ambiguous history, a stopped engine, and any other event without history still stop it. A running engine alone does not prove the mic stayed the same, so each captured batch is sent only after the current input is read again, and audio within 150 ms of an unexplained event is dropped. If iOS names no input, nothing is sent, and capture stops after half a second. A switch away and back between two checks (about 100 ms) with no report at all would still go unnoticed. This follow-up is covered by policy tests and has not been tried on a phone. The Voice deck distinguishes pairing and session blocks, receiver access or availability failures, and audio activation, format and engine failures. Stop cancels pending work. A fresh tap is required to resume after any of these; only a dropped link reopens by itself, and only with the same microphone.

- 31 focused Swift tests passed on macOS using extracted production logic and stand-ins for iOS constants. They cover lifecycle, mute, input policy, framing and notices.
- 25 simulated startup sequences passed, including delayed activation notifications, a late input, changed inputs, interruptions, Stop and eligibility loss. A separate replay covered mute, a stale notification while muted, Stop during Unmute and a fresh explicit start.
- The unsigned arm64 iOS Simulator build-for-testing passed. The non-DEBUG Live Mic source passed an arm64 iPhone SDK type-check. The full simulator, UI and forwarding runs below predate this follow-up.

Physical acceptance remains open. First test the built-in mic without screen capture, Continuity audio or a concurrent call. Check sustained speech reception across two requests and verify Stop. If an unexpected stop occurs, note only the exact notice, elapsed time and whether the remote session stayed connected. The notice alone cannot identify which app caused a route event.

## Earlier Voice deck build and automated checks

Xcode 27.3, arm64 iOS 27.2 simulator, disposable iPhone 18 Pro Max clone.

| Check | Result and scope |
|---|---|
| Generic iOS Simulator build | Passed, including arm64 and x86_64 compilation. |
| Build for testing | Passed. |
| Full suite with receiver fixture and source renders | 214 tests: **213 passed, one expected Keychain environment issue**, zero unexpected failures and zero skipped tests. |
| Two synthetic bursts and generated-silence pause | Real `LiveMicrophone.start`, URLSession sender and copied receiver: 150 first-burst frames, 251 silent frames, 150 follow-up frames; one connection, a 5.433-second pause, no unexpected frames. |
| Five-second phone mute and explicit Unmute | Mute closed capture/transport. No frames arrived during five seconds of mute or from a stale callback. Explicit Unmute opened exactly one new connection despite a duplicate start. Stop twice left capture off, with two starts/two stops and no reconnection. |
| Missing frames / eligibility lost after ready | Receiver cutoff was terminal in the build validated here; later builds reopen the link after it. Client stop remained terminal; the eligibility failure never started capture. |
| Preparation and pending-start logic | Duplicate preparation and stale tickets rejected; Stop invalidated pending permission/start generations and obsolete ready callbacks. The transport-start API has no launcher argument. |
| Final screen/lock cancellation hook-up | Nine focused preparation, intent, lock, layout and render tests passed after the final hook-up. |
| New key-strip geometry | 44-point keys fit by wrapping at sample widths from 320 to 951 points. |

The Keychain test probes capability before pairing. An unsigned simulator host returns `errSecMissingEntitlement` (-34018); only that exact result is recorded as a known issue. Unexpected errors continue to fail the test. This run does **not** verify successful pairing with an entitled physical app. Signing experiments did not resolve this environment limitation; no signing override or private identity is committed.

The forwarding tests use generated PCM, fixture eligibility and loopback WS, with a count-only sink. They exercise the real client forwarding entry and transport, but substitute microphone permission/capture, Tailnet/TLS and the virtual audio device. Frames and bytes are not evidence of Skydive listening or task completion. The original task-completion cutoff is not diagnosed by this PR.

## Actual simulator app entry

A separate XCUITest harness launched the built app and drove these three workflows:

- App launch → Try the demo → Voice → Keyboard: all three mode labels were hittable; new targets were at least 44 points; old overlay microphone buttons were absent; Dictate appeared separately in Keyboard.
- App launch → Add Mac → saved Mac actions → Set up Live Mic: synthetic token/address fields remained populated after Home and returning to the app, Save stayed enabled, no Start Live Mic action appeared in setup, and no permission alert interrupted the flow. The test did **not** submit Save; successful Keychain persistence remains the environment gate above.
- DEBUG forced-laptop launch: Trackpad, Keyboard and Voice were labeled/hittable and Voice remained below the synthetic fold.

All three workflows passed. The pairing case was rerun after correcting the harness's Hostname selector to its actual placeholder; the application code was unchanged for that correction. Reusable smoke cases are in `tools/VoiceDeckSmoke.swift`; add them to a UI-test target and set `DUO_UI_APP_BUNDLE` in its test environment. Use a fresh disposable simulator, since the pairing fixture adds a synthetic saved Mac.

Actual UI-test attachments:

| App entry | Keyboard / Dictate | Pairing after app switch |
|---|---|---|
| [Voice](screenshots/voice/app-entry-voice.png) | [Keyboard](screenshots/voice/keyboard-dictate-separate.png) | [Pairing fields](screenshots/voice/offline-pairing-after-app-switch.png) |

[Forced laptop screenshot](screenshots/voice/forced-laptop-voice.png) uses a DEBUG synthetic fold on the ordinary simulator; it is not physical Duo hinge evidence. The remote image in these UI checks is the app's built-in Demo, not a real Mac session.

## Source-sized layout renders

The current SessionScreen was also mounted at these source-example sizes:

- [Normal phone, 402×874](screenshots/voice/voice-phone.png)
- [Duo outer, 466×678](screenshots/voice/voice-duo-outer.png)
- [Laptop, 669×951](screenshots/voice/voice-duo-laptop.png), with a synthetic 12-point fold

The Duo dimensions are LayoutLab assumptions, not measured hardware. These offscreen source renders omit the Metal remote canvas; they are for deck geometry review. They caught and verified a mode-header sizing correction so labels stay visible where they fit. Rendering does not establish touch, VoiceOver, real reserved regions or keyboard behavior on hardware.

## Remaining acceptance gates

Physical Duo fold transitions, large Dynamic Type/VoiceOver, entitled-device pairing, actual microphone/AVAudioConverter behavior, private TLS/Tailscale over Wi-Fi and cellular, dedicated virtual-input silence on mute/Stop, and Skydive input/listening/multiple-task behavior remain unverified. The path still supplies no return audio to the phone. Use the acceptance checklist in [VOICE-DECK.md](VOICE-DECK.md) before treating this as a device release.

No archive, TestFlight upload, physical installation, merge or production audio/service change is part of this PR.

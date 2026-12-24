# Voice deck

Voice is a deck beside Trackpad and Keyboard. Opening the deck never starts capture. The remote overlay keeps Observe/Control, Zoom, and existing Mac lock/pop-up recovery; microphone launch, transcript and failure controls belong in the decks.

## First use

1. On a saved Mac, choose **… → Set up Live Mic**, paste its private receiver token and save. Setup can be completed without connecting and survives switching apps. **Saved · not tested** is not a claim of receiver or Skydive readiness.
2. Connect through Tailscale, wait for the screen and choose Control. Voice explains missing pairing, Observe, known lock, pop-up and Dictate prerequisites. Selecting Control or unlocking never starts audio.
3. **Skydive + Live Mic** prepares the launcher. Confirm Control–Space is the owner's shortcut, or open Skydive manually. The shortcut toggles the launcher and might hide it; it is never automatically retried. Select the microphone in Skydive at the top of the Mac screen. Once Voice is active, tap **Start Live Mic** in Distant Tap. **Back to Voice options** returns to the launcher choices without pressing another shortcut.
4. **Live Mic only** starts just the audio transport. Both paths wait for the authenticated receiver's ready message before capture. The transport-start API has no launcher argument or dictation fallback.

This is phone-to-Mac input only. Distant Tap supplies no return audio; read replies on the Mac screen. Mac setup still needs a dedicated virtual audio device, private receiver and correct Skydive input. A saved phone token or VNC connection does not establish those prerequisites. Do not change system audio preferences automatically.

## Mute, Stop and recovery

**Mute phone mic** closes capture, socket and queued frames, retaining only a local muted state. The label is **Phone mic muted · audio disconnected**, never “Skydive muted” or “not listening.” Explicit **Unmute phone mic** checks the route and receiver again without opening Skydive. It does not pause a live socket without frames: the existing receiver's measured no-frame timeout is about 1.51 seconds.

**Stop Live Mic** ends the forwarding session, clears muted/preparation intent and invalidates pending starts. A late ready response, retry, double tap, host change, new screen or reconnect cannot rearm it. A fresh explicit Start is required. Only a link that drops by itself after going live is reopened, for up to a minute, showing **Link dropped · reconnecting, phone mic off**; each attempt repeats the route and receiver checks. A refused token, an interruption, a stopped audio engine or a changed microphone ends it, also during that minute. Stop remains reachable while preparing/connecting, while muted and in the compact status row when using another deck or collapsed controls.

Skydive may still be listening through another microphone or working after phone mute/Stop. Background listening may count toward usage. Use its visible microphone or Stop control on the Mac; the in-deck help explains the distinction. No blind Command-D, Escape sequence, remote mute, or listening-state claim is added.

Observe, known lock, remote-session loss, background, host changes and audio boundaries keep capture off. Existing typed stop diagnostics are shown inside Voice; other decks show a compact Details entry. Generic **Dictate** stays in Keyboard, types text independently and requires an explicit switch from Live Mic.

## Switching from Dictate

A hidden dialog or lock can delay a Dictate request. Opening Voice, Stop, Observe and session changes invalidate that request. If Dictate is already listening, **Cancel Dictate** discards unfinished text. The regular Dictate Stop button still lets an already spoken phrase finish while you stay in Dictate. Starting Live Mic or preparing Skydive revokes unsent text and Live Mic waits for the shared audio session to be released.

The permission prompt alone can temporarily interrupt the foreground check. Losing the active screen during a receiver lookup cancels the start. Switching to Voice never presses Command-D, places text, or starts the mic automatically.

## Layout

The shared labeled mode header uses view width and measured fold geometry. Laptop pose places Voice below the horizontal reserved region. Normal phone layout uses a bounded bottom panel with a scrolling explanation and fixed capture controls. Vertical-fold controls split around the division; Voice occupies the larger clear side. No device, idiom or orientation branch is used.

New controls have at least 44-point targets. The existing laptop key strip now wraps by available width instead of shrinking twelve keys below 44 points, with its height accounted for above the fold and keyboard.

## Acceptance

- Enter from the app icon and saved-Mac setup, including app switching and first use away from home. Saving never asks for microphone permission, starts capture or claims readiness.
- Verify ordinary phone and Duo outer, inner and laptop spaces, actual reserved regions, software keyboard, large Dynamic Type, VoiceOver, hidden controls and pop-up/lock recovery. There must be no new overlay microphone launch buttons and no Stop on a fold, in a scrolling key row or inside pointer-faded chrome.
- Start Skydive once. Double-tap/retry must not toggle its launcher twice. Finish a harmless request and make a follow-up without relaunching.
- Mute for **five seconds**, explicitly Unmute and send a fresh follow-up. Count zero launcher events during Unmute/retry. Compare the existing generated-silence probe with deliberate transport close: the chosen close strategy must stop capture and sender, stay silent for five seconds, and require a fresh authorized handshake on Unmute. No queued phrase may replay. Generated silence alone is not proof of phone mute.
- Stop during pairing lookup, preparation, permission, connection, mute and Unmute. Stop while a dropped link is reconnecting. Double Stop, obsolete callbacks and retries remain terminal until another explicit Start.
- Verify denial, missing virtual device, receiver failure, Tailscale loss, Observe, known/hidden lock, background, interruption, host switch and reconnect. No path may substitute Dictate or infer Skydive state.
- Run physical iPhone Wi-Fi and cellular trials against the intended virtual input and Skydive. Synthetic forwarding tests and simulator screenshots cannot establish real capture, delivery, mute silence or Skydive listening.

The PR validation records which checks actually ran; this list is not a claim of physical-device success.

## Reproduce synthetic forwarding checks

First run the build and simulator tests in AGENTS.md. To enable the integration suites, supply the companion receiver source and its pinned Python requirements; the harness copies the source, binds only loopback ephemeral ports and substitutes a count-only sink. It never contacts an installed receiver or opens an audio device. `uv` needs the pinned packages already cached because the harness runs offline.

```sh
xcodebuild build-for-testing -project DuoRemote.xcodeproj -scheme DuoRemote \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/VoiceDerived \
  CODE_SIGNING_ALLOWED=NO
python3 tools/test_live_mic.py \
  --receiver /path/to/companion/receiver.py \
  --requirements /path/to/companion/requirements.txt \
  --products /tmp/VoiceDerived/Build/Products \
  --simulator YOUR_DISPOSABLE_SIMULATOR_UDID \
  --output /tmp/voice-test-results \
  --render-dir /tmp/voice-source-renders
```

The harness enables all suites, including real `LiveMicrophone.start` forwarding, five-second mute/explicit Unmute, generated-silence comparison and source renders. It records the command, raw test log and result bundle. The Keychain pairing test probes actual platform capability: only `errSecMissingEntitlement` becomes a reported known environment issue; all other errors still fail. A run with that known issue does not verify entitled-device pairing.

Source renders mount the current SessionScreen at 402×874, 466×678 and 669×951 points using the network-free Demo. The laptop render supplies a synthetic 12-point fold via a DEBUG-only preview input. These are UI review artifacts, not app-icon interaction, hardware hinge or physical-device screenshots.

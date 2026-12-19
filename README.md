# FrameLock

Native macOS frame-rate limiter (Swift + SwiftUI). App Sandbox stays off so the event tap and process pacer can work.


<img src="docs/images/window.png" width="440" alt="FrameLock window with a 60 FPS cap, HUD and display-Hz options, and Start cap">


- Default cap is **one app** (pick a game or browser). **Whole Mac** is still there
- **Fn / Globe** always releases, even when another app is focused
- Software pacer for 60 Hz panels, plus **display-refresh lock** when the panel actually offers a lower Hz
- On-screen HUD, menu bar extra, crash watchdog so apps are never left frozen

In **One app** mode FrameLock pauses only the chosen app so it cannot draw extra frames. **Whole Mac** pauses the other GUI apps the same way. Very low caps (under ~15 FPS) make the capped app feel sticky until you tap Fn. Full-screen games that ignore vsync still get their CPU/GPU time sliced; they will not render extra frames while paused.

Run **one** copy of the app. Extra copies each get their own privacy identity and look like FrameLock will not stay Allowed in System Settings.

## Build

Command Line Tools are enough:

```bash
./build.sh
open build/FrameLock.app
```

The script writes `build/FrameLock.app` and ad-hoc signs it with bundle id `com.framelock.app`. It does not install to `~/Applications` and does not delete other copies.

If you have an Apple Developer ID:

```bash
FRAMELOCK_IDENTITY="Developer ID Application: Your Name" ./build.sh
```

If Gatekeeper blocks the app (it is ad-hoc signed, not notarized), check the bottom of **System Settings → Privacy & Security** for a blocked-app notice and click **Open Anyway**. Then:

```bash
xattr -cr build/FrameLock.app
open build/FrameLock.app
```

## Run

1. Open `build/FrameLock.app`.
2. Leave **One app** selected, pick the app to cap, then press **Start cap**. FrameLock does **not** need Accessibility for the cap itself.
3. Tap **Fn** or **Release** to stop. Fn while another app is focused is optional: **Privacy & Security → Input Monitoring**.

## What it does

On a display that can switch refresh rate (ProMotion, many external monitors), FrameLock locks the panel to the highest Hz still at or below your cap and restores it on release or quit. Refresh rate is the whole panel, not one window.

On a 60 Hz-only panel, FrameLock paces the chosen app (or every regular GUI app in Whole Mac mode): each output frame they get about one vsync of runtime, then they are paused until the next slot. WindowServer, the Dock, and FrameLock itself keep running, so the cursor, Fn, and the HUD stay live.

A small `zsh` watchdog continues every paced process if FrameLock is killed.

## License

MIT. Copyright (c) 2026 Nicklarious. See [LICENSE](LICENSE).

## See also

- [SpaceMove](https://github.com/Nicklarious/spacemove) — move Screenshots and leftover Downloads off the internal disk
- [DiscFill](https://github.com/Nicklarious/discfill) — fill a blank disc with music, videos, and other files
- [DataWhy](https://github.com/Nicklarious/datawhy) — names what fills System Data
- [SearchNarrow](https://github.com/Nicklarious/searchnarrow) — understands a search, then narrows it
- [PulseClick](https://github.com/Nicklarious/pulseclick) — auto clicker
- [PulseReplay](https://github.com/Nicklarious/pulsereplay) — record and play back keys and mouse

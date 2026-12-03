# Alpha Camera

An AI camera web app for iPhone. **Alpha** coaches you to the best distance and angle, then picks and explains the best filter, in the style of Doka's "Romy" assistant. No Xcode, no App Store.

**App link:** https://orangelasagna.github.io/ai-camera/

## Install on iPhone

1. Open the app link above in **Safari**. It must be Safari, not Chrome.
2. Tap **Share** (the square with an arrow), then **Add to Home Screen**, then **Add**.
3. Open **Alpha** from your Home Screen, tap **Open camera**, and allow camera access. Allow motion access too when it asks, because that powers the angle guidance.
4. Tap the **gear**, paste your Claude API key, and tap **Test key**.

## How to use it

1. Tap **Coach** (the α button). Alpha boxes your subject and tells you whether to step back or come closer.
2. Tap **Start composing**. Alpha sends one frame to Claude, which plans 2–4 framings and a filter.
3. Pick a framing. Keep the phone still and turn your wrist until the **crosshair sits in the ring**. Alpha zooms by itself.
4. When the border glows, the filter is applied and Alpha explains its choice. Tap the shutter.
5. **iPhone's own camera opens.** Take the photo there and tap **Use Photo**. Alpha finds your subject again in that full-quality photo and applies the framing and filter.
6. Switch framing or filter if you like, then tap **Save to Photos** and choose **Save Images**. The edited photo and the unedited original are both saved.

**Edit from Photos:** tap the photo icon at the top to pick any photo from your library. Alpha suggests crops and a filter, with reasons.

**Instant shutter:** if you'd rather skip the iPhone camera screen, go to Settings → Shutter → Instant. It's faster, but the photo comes from the lower-quality live preview.

## What runs where

| Part | Where | Cost |
|---|---|---|
| Body and object tracking, distance coaching, rings, filters, capture | On the phone (MediaPipe + WebGL) | Free |
| Framings, filter choice and explanations | Claude (Sonnet 5.5 by default) | ~US$0.012 per "Start composing" (Haiku 5.5: ~US$0.0006) |

- **Spend guard:** Alpha tracks the exact tokens Anthropic reports and stops calling Claude at your monthly cap (default US$5, change it in Settings). After that it uses free on-device suggestions.
- **Privacy:** your key and photos stay on the phone. Frames go only to Anthropic when you tap Start composing. MediaPipe's usage telemetry is blocked.
- **Offline:** after the first launch the app and AI models are cached, so it works without signal using on-device suggestions.

## Known iPhone limits (web apps)

- With the default iPhone-camera shutter, photos get iOS's own photo processing at full resolution. The live coaching preview runs at 1280×960 to stay smooth. ProRAW, 48 MP and the Camera Control button aren't available to web apps.
- The rings disappear while iPhone's camera screen is open, so hold your position and shoot straight away.
- Zoom from 1× to 3× is a digital crop. 0.5× switches to the ultra-wide lens when Safari exposes it.
- If the camera appears **sideways** (an iOS 26 Home Screen bug), go to Settings → Camera orientation fix and choose Rotate right or Rotate left.
- If the camera goes black after switching apps, close Alpha fully and reopen it.

## Files

- `index.html`, `styles.css`: UI
- `js/app.js`: camera, render loop, coach flow, capture, gallery, settings
- `js/gl.js`: one-pass WebGL renderer (orientation fix, crop/zoom, filter)
- `js/filters.js`: 13 filters in 4 families (CCD, Film, Street, Clean) and the on-device filter picker
- `js/vision.js`: MediaPipe pose and object detection, distance estimate, scene statistics
- `js/coach.js`: Claude planning with tool use, spend guard, on-device fallback planner
- `sw.js`, `manifest.webmanifest`: offline cache and Home Screen install
- `vendor/mediapipe`: Google MediaPipe Tasks Vision 1.2.3 (Apache-2.0)

# AYK Teleprompter

A teleprompter camera app for iPhone (iOS 18 or later), built with SwiftUI and AVFoundation.

## What it does

- **Text box you can put anywhere.** Tap the move button under the text, then drag the box anywhere, including right under the camera or partly off the edge, and drag the yellow corner to resize. Portrait and horizontal each remember their own spot, so in horizontal you can park the text right beside the lens for a natural eye-line.
- **Horizontal or vertical.** Pick Horizontal 16:9 (camera on your left, charging port on your right) or Vertical 9:16 in Settings. The text and buttons turn to match and the script always scrolls top to bottom as you read it.
- **Text styling with a live preview:** size, font, weight, line spacing, words per line, alignment (left, centre, right, justified), colours, background opacity, corner radius, side padding, top and bottom fade, reading line, mirrored text for glass rigs.
- **Scrolling:** tap the text to start or pause, set the speed with the big + / − buttons under the text, drag the text by hand any time (even while recording). Scrolling can start with the record button or run on its own. Optional **voice pacing** scrolls only while you speak and waits when you stop, in any language, fully on the phone.
- **Scripts:** add, edit, paste, import .txt / .rtf, swipe to delete.
- **Recording:** front and back cameras and every physical rear lens (no digital zoom), up to 4K 60, HEVC or H.264 at an exact bitrate, constant frame rate, SDR (Rec.709) or HDR (HLG), 48 kHz / 24-bit PCM audio with processing off. Recordings are never mirrored; the preview mirror is optional.
- **Camera controls:** exposure, white balance and focus (auto / lock / manual), Lock all, tap to focus, zebras, framing guides, tripod level, audio meter, warnings for heat, storage, battery and low light.
- **Front screen flash** (off by default): lights your face from the screen in low light.
- **Review** each take: watch, keep (Photos or Files), discard, or leave for later. A sidecar .json logs settings, script and prompter events on the video clock.
- **Presets** and full settings as JSON (schema `aykcam/1`) with check, apply, import and export.
- Tap the record button to start and stop, or use the volume buttons, Camera Control, or a Bluetooth page-turner / keyboard.

## Build and install (Mac with Xcode)

1. Install **Xcode 16 or newer** from the Mac App Store (Xcode 26 recommended for iOS 26 phones).
2. Clone this repo and open `AYKTeleprompter.xcodeproj`.
3. Click the project in the sidebar → target **AYKTeleprompter** → **Signing & Capabilities** → pick your **Team** (your Apple ID). If Xcode says the bundle identifier is taken, change the bundle identifier (`com.ahmadkhattak.AYKTeleprompter`) to something unique, such as `com.yourname.AYKTeleprompter`.
4. Plug in the iPhone (or use the same Wi-Fi), choose it as the run destination at the top, and press **Run** (⌘R).
5. First time only, on the iPhone:
   - Settings → Privacy & Security → **Developer Mode** → on (the phone restarts).
   - If asked, Settings → General → VPN & Device Management → trust your developer certificate.

With a free Apple ID the app must be re-installed from Xcode every 7 days; with a paid Apple Developer account it lasts a year (or use TestFlight).

## Project layout

- `Teleprompter/Camera` — capture session, format picking, recording, preview.
- `Teleprompter/Prompter` — the scrolling text (UITextView + display link) and the draggable box.
- `Teleprompter/Views` — main recorder screen, settings, scripts, review / takes.
- `Teleprompter/Models` — settings, scripts, takes storage.

## License

MIT. See [LICENSE](LICENSE).

# AYK Teleprompter

A teleprompter camera app for iPhone (iOS 18 or later), built with SwiftUI and AVFoundation.

## What it does

- **Text box you can put anywhere.** Tap the move button (four arrows), then drag the box anywhere on screen, including right under the camera / Dynamic Island, or partly off the edge. Drag the yellow corner to resize. Portrait, landscape-camera-left and landscape-camera-right each remember their own position, so in landscape you can park the text right beside the lens for a real eye-line. The undo-arrow button resets the box for the current orientation.
- **Text styling:** size, font (SF Pro, rounded, serif, mono), weight, line spacing, alignment, text color, background color and opacity, corner radius, side padding, top and bottom fade, start line, mirrored text for glass prompter rigs. Settings open as a half sheet so you see changes live.
- **Scrolling:** speed with + / − on screen. "Start scrolling with recording" links the text to the record button (with an optional delay); turn it off to start the text yourself with play. Drag or flick the text by hand at any time, even while recording and while it auto-scrolls.
- **Scripts:** add, edit, paste from clipboard, import .txt / .rtf files, swipe to delete.
- **Camera:** front and back, every rear lens (0.5×, 1×, 2× crop, telephoto), pinch to zoom. 4K by default at 24/25/30/60 fps, HEVC or H.264, optional HDR, stabilization off / standard / cinematic. The best matching camera format is picked automatically.
- **Front camera mirroring:** the recorded video is *not* mirrored by default; turn on "Mirror the recorded video" if you want it. The live preview can be mirrored or not separately.
- **Review:** after each take you can watch it, Save (moves it into Photos), Discard, or keep it for Later. Unsaved takes stay in the film button until you deal with them.
- Volume buttons / Camera Control start and stop recording. Tap the camera picture to hide or show the controls. The screen never sleeps on the recording screen.

## Build and install (Mac with Xcode)

1. Install **Xcode 16 or newer** from the Mac App Store (Xcode 26 recommended for iOS 26 phones).
2. Clone this repo and open `AYKTeleprompter.xcodeproj`.
3. Click the project in the sidebar → target **AYKTeleprompter** → **Signing & Capabilities** → pick your **Team** (your Apple ID). If Xcode says the bundle identifier is taken, change `com.ahmadkhattak.AYKTeleprompter` to anything unique.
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

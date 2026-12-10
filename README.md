# Face Blur

Personal iPhone app that blurs faces in photos. Everything runs on the phone: faces are found with
Apple's on-device Vision framework and covered with Core Image. No photo is uploaded anywhere, and
the saved copies carry no location or camera metadata.

v0.2: saves in the original format at the highest quality (JPEG, HEIC, PNG, TIFF; DNG/ProRAW as 16-bit TIFF),
keeping colour space and camera metadata but removing location.
Soft Pixel, Black), oval or rectangle, strength and area sliders, tap a frame to turn it off or on,
Add Area to cover any spot by hand, save one or all to Photos, share.

## Layout

```
project.yml                       XcodeGen project definition (the .xcodeproj is generated in CI)
.github/workflows/build.yml       builds an unsigned .ipa on GitHub's macOS runner
FaceBlur/
  App/FaceBlurApp.swift
  Model/Types.swift               styles, settings, face regions, photo items
  Model/EditorStore.swift         loading, editing, rendering, saving
  Engine/FaceDetector.swift       Vision face detection and photo loading
  Engine/BlurRenderer.swift       the cover effects and masks (Core Image)
  UI/                             ContentView, EditorCanvas, ControlsView
```

## Build (no Mac needed)

1. Push to the `faceblur` branch (it lives in the SmartCameraCoach repository, separate from the camera app).
2. Open the **Actions** tab. "Build unsigned IPA" runs on every push to `faceblur` (or start it with **Run workflow**).
3. When it finishes, download the `FaceBlur-ipa` artifact from the run page and unzip it to get `FaceBlur.ipa`.

## Install on the iPhone (free Apple ID)

1. Connect the iPhone by USB, open Sideloadly on Windows, choose `FaceBlur.ipa`, enter your Apple ID, press Start.
2. On the iPhone: Settings > General > VPN & Device Management, trust your Apple ID's developer profile.
3. Open Face Blur.

A free Apple ID signature lasts 7 days, and up to 3 sideloaded apps can be active. Reinstall weekly.

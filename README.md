# Smart Camera Coach

Personal iPhone 18 Pro Max camera app that suggests settings and angles for beginners.
Spec: https://claude.ai/artifact/T64uPCTQgavCYme9v5L51x

v0.3: live camera, lens selector, shutter, scene analysis, rule-based suggestions
(lens, aperture, shutter, ISO, EV) with Apply and Auto, thirds grid, level line,
RAW option, Arabic/English settings. Not yet: LiDAR depth, scene labels, direction arrows.

## Layout

```
project.yml                     XcodeGen project definition (the .xcodeproj is generated in CI)
.github/workflows/build.yml     builds an unsigned .ipa on GitHub's xcode-27 macOS runner
SmartCameraCoach/
  App/SmartCameraCoachApp.swift
  Camera/CameraManager.swift    session, permission, zoom, capture, manual exposure and aperture
  Camera/CameraPreview.swift    live preview layer
  Analysis/SceneAnalyzer.swift  frame grid, histogram, motion, faces, subject (Vision)
  Analysis/MotionSensor.swift   CoreMotion roll, pitch, shake
  Engine/Tuning.swift           every constant of the engine
  Engine/RuleBasedProvider.swift  the photography rules (v1)
  Engine/CoachModel.swift       glue, smoothing, auto-apply
  UI/                           CameraScreen, SuggestionCard, GridOverlay, LevelIndicator, SettingsView
```

## Build (no Mac needed)

1. Create an empty **public** repository on github.com (public repositories get free macOS build minutes).
   Never commit API keys.
2. Push this folder to it:
   ```
   git remote add origin https://github.com/<you>/SmartCameraCoach.git
   git push -u origin main
   ```
3. Open the repository's **Actions** tab. The "Build unsigned IPA" workflow runs on every push to `main`
   (or start it with **Run workflow**). It takes a few minutes.
4. When it finishes, download the `SmartCameraCoach-ipa` artifact from the run page and unzip it to get
   `SmartCameraCoach.ipa`.

## Install on the iPhone (free Apple ID)

1. On the iPhone: Settings > Privacy & Security > Developer Mode > on, then restart and confirm.
2. On Windows: install iTunes from Apple's website (not the Microsoft Store version), then Sideloadly from
   https://sideloadly.io.
3. Connect the iPhone by USB, open Sideloadly, choose `SmartCameraCoach.ipa`, enter your Apple ID, press Start.
4. On the iPhone: Settings > General > VPN & Device Management, trust your Apple ID's developer profile.
5. Open Camera Coach and allow camera access.

A free Apple ID signature lasts 7 days, and up to 3 sideloaded apps can be active. Reinstall weekly.

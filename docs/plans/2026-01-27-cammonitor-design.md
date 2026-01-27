# CamMonitor Design Document

iPad app for monitoring Sony a6700 video via USB-C.

## Overview

**Problem:** Existing camera monitoring apps suffer from poor video quality, connectivity issues, and cluttered UIs.

**Solution:** A focused, native iPad app that uses USB-C UVC streaming for reliable, low-latency video with professional monitoring tools.

**Core philosophy:** The video feed is the star. Everything else stays out of the way until needed.

## Features

- Full-screen, low-latency video feed via USB-C UVC
- Focus peaking overlay (color-highlighted edges showing focus plane)
- Punch-in zoom (tap-and-hold to magnify area under finger)
- Zebra stripes (diagonal lines on overexposed areas)
- Live histogram (small, semi-transparent corner overlay)
- Framing guides (rule of thirds, 16:9, 4:3, 2.35:1 aspect overlays)

**Not included:** Remote record control (would require unreliable Wi-Fi connection to Sony protocol).

## Target

- Device: iPad with USB-C (iPad Pro, iPad Air, iPad mini 6+)
- OS: iPadOS 17+
- Camera: Sony a6700 in USB Streaming mode (appears as UVC device)

## Video Pipeline

```
Camera (UVC) → AVCaptureSession → Metal Processing → Display
                                        ↓
                              [Focus Peaking]
                              [Zebra Stripes]
                              [Histogram Calc]
```

### USB-C Video Capture

When the Sony a6700 is set to "USB Streaming" mode and connected via USB-C, it appears to iPadOS as a standard UVC (USB Video Class) device. This means:

- No special Sony SDK or protocol needed
- AVFoundation's `AVCaptureDevice` discovers it automatically
- Clean video stream, typically 1080p at 30fps or 60fps

### Implementation Details

1. **Device discovery** - On app launch, scan for external video devices. Show clear message if camera not detected ("Connect camera via USB-C and set to USB Streaming mode").

2. **Capture session** - Configure for lowest latency: no photo output, video only, prefer hardware-accelerated pixel formats (420v/420f).

3. **Metal rendering** - Video frames go directly to Metal textures. All overlays rendered as shader passes.

4. **Frame rate** - Match camera output (30/60fps). Display using CADisplayLink.

**Latency target:** Under 100ms glass-to-glass. USB + Metal pipeline should achieve 50-80ms.

## Image Processing

All processing happens in Metal shaders for real-time performance.

### Focus Peaking

- Sobel filter edge detection on each frame
- Pixels with strong edges (high gradient) are in focus
- Overlay with bright color (red, blue, yellow, or green - user selectable)
- Sensitivity slider controls gradient threshold
- ~0.5ms per frame

### Zebra Stripes

- Check each pixel's luminance against threshold (default: 95% and 100%)
- Pixels above threshold get diagonal stripe pattern overlaid
- Two levels: "warning" (95%) one direction, "clipped" (100%) cross-hatch
- User-adjustable thresholds

### Histogram

- Sample luminance values across frame
- Build 256-bin histogram on GPU
- Render as small graph in corner (default: bottom-left)
- Semi-transparent background, white graph line
- Size: ~120x80 points, tap to enlarge temporarily

### Punch-in Zoom

- Tap and hold anywhere on screen
- Circular magnified area (2x-4x) appears under finger
- Drag to move the loupe around
- Release to dismiss

## UI/UX Design

### Default State

Pure video, edge-to-edge, no UI elements visible.

### Toolbar

- Single tap anywhere reveals bottom toolbar
- Dark semi-transparent bar, ~60pt height
- Auto-hides after 3 seconds of inactivity
- Tap again to manually dismiss

**Toolbar buttons:**

| Icon | Function | Indicator |
|------|----------|-----------|
| Crosshairs | Focus peaking on/off | Colored dot when active |
| Zebra | Zebra stripes on/off | Striped dot when active |
| Chart | Histogram on/off | Shows in corner |
| Grid | Cycle framing guides | Current mode indicator |
| Gear | Settings | Opens settings panel |

### Settings Panel

Slide-up sheet containing:

- Focus peaking color (red/blue/yellow/green)
- Focus peaking sensitivity slider
- Zebra threshold sliders (warning %, clip %)
- Histogram position (corner selection)
- Histogram size (small/medium/large)
- Guide opacity slider

### Status Indicators

- Top-left: small camera connection icon (green=connected, red=disconnected)
- No other persistent UI

### Orientation

Landscape only (both directions). Video fills screen with correct aspect ratio (letterbox if needed).

## Project Structure

```
CamMonitor/
├── App/
│   ├── CamMonitorApp.swift        # App entry point
│   └── ContentView.swift          # Main view container
├── Camera/
│   ├── CameraManager.swift        # AVCaptureSession setup & USB device handling
│   └── CameraPreviewView.swift    # Metal-backed video display
├── Processing/
│   ├── Shaders.metal              # Focus peaking, zebras, histogram shaders
│   ├── MetalRenderer.swift        # Metal pipeline coordinator
│   └── HistogramCalculator.swift  # Histogram data extraction
├── UI/
│   ├── ToolbarView.swift          # Bottom toolbar with toggle buttons
│   ├── SettingsView.swift         # Settings sheet
│   ├── FramingGuideOverlay.swift  # Rule of thirds, aspect ratio guides
│   └── LoupeView.swift            # Punch-in zoom magnifier
├── Models/
│   └── AppSettings.swift          # User preferences (persisted)
└── Resources/
    └── Assets.xcassets            # App icons, toolbar icons
```

## Dependencies

None. Pure Apple frameworks:

- AVFoundation (USB video capture)
- Metal (GPU rendering and image processing)
- SwiftUI (UI)

## Development Phases

1. USB video capture & display (core functionality)
2. Metal rendering pipeline
3. Focus peaking & zebras
4. Histogram
5. UI toolbar & settings
6. Framing guides & punch-in zoom
7. Polish & testing with actual camera

# Roost

A SwiftUI (iOS 27) remote-desktop client for controlling a Mac's built-in Screen Sharing from an iPhone, built for the iPhone Duo.

- `Sources/RoostKit`: RFB 3.889 client with Apple Remote Desktop login (security type 30, 4096-bit Diffie-Hellman), ZRLE/CopyRect/Raw decoding, cursor shapes, pointer, keyboard and clipboard.
- `App/Roost`: the app. Saved Macs (SwiftData, passwords in the Keychain), session view with Control / Scroll / Pan touch modes, pinch zoom, soft and hardware keyboard.
- `App/RoostWidgets`: the Live Activity for a running session, the Connect widget and the Control Center button. `App/Shared` holds what both targets use; the list of Macs reaches the extension through the app group.
- `tools/rfb_test_server.py`: local test server with test credentials.
- `DESIGN.md`: how the app looks and why, with the colour, type and spacing values. `App/Shared/Theme.swift` holds the same values in code.

## Build

    xcodegen generate
    open Roost.xcodeproj

## Test

    swift test
    python3 tools/rfb_test_server.py 5999 &
    ROOST_TEST_SERVER=1 swift test

To compare MetalFX with the plain scaler on rendered text and write the pictures out:

    ROOST_UPSCALE_OUTPUT=/some/folder swift test --filter UpscaleTests

MetricKit reports and a log of each keyframe recovery are kept in the app's Application Support folder. Settings > Help > Share Performance Reports exports them.

## Using it

Touch modes: **Control**: tap clicks, drag click-drags, long-press right-clicks. **Scroll**: drag scrolls. **Pan**: drag moves the zoomed view. Pinch zooms in any mode.

## License

MIT. `docs/hp-protocol-spec.md` is a facts-only description of the High Performance Screen Sharing wire protocol, written for a clean-room implementation; its sources are listed at the top of the file.

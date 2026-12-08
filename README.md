# Roost

A SwiftUI (iOS 27) remote-desktop client for controlling a Mac's built-in Screen Sharing from an iPhone, built for the iPhone Duo.

- `Sources/RoostKit`: RFB 3.889 client with Apple Remote Desktop login (security type 30, 4096-bit Diffie-Hellman), ZRLE/CopyRect/Raw decoding, cursor shapes, pointer, keyboard and clipboard.
- `App/Roost`: the app. Saved Macs (SwiftData, passwords in the Keychain), session view with Control / Scroll / Pan touch modes, pinch zoom, soft and hardware keyboard.
- `tools/rfb_test_server.py`: local test server with test credentials.

## Build

    xcodegen generate
    open Roost.xcodeproj

## Test

    swift test
    python3 tools/rfb_test_server.py 5999 &
    ROOST_TEST_SERVER=1 swift test

## Using it

Touch modes: **Control**: tap clicks, drag click-drags, long-press right-clicks. **Scroll**: drag scrolls. **Pan**: drag moves the zoomed view. Pinch zooms in any mode.

## License

MIT. `docs/hp-protocol-spec.md` is a facts-only description of the High Performance Screen Sharing wire protocol, written for a clean-room implementation; its sources are listed at the top of the file.

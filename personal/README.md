# Personal RustDesk branch

This branch tracks my Android client and the Windows tools I use with it.
The first commit is a source snapshot from the r45 development tree.
It includes changes made after r44 and does not reproduce a particular signed APK.

| Location | Base and purpose |
| --- | --- |
| `../flutter` | RustDesk 1.5.3 (95cca3f6), with the mobile UI, input handling and regression tests |
| `trackpad-fix` | Android input bridge, Java tests and arm64 packaging against the RustDesk 1.5.5 APK |
| `pc44/flutter` | Two replacement Dart files for a separate RustDesk 1.5.5 Windows checkout (c8fcee54) |
| `single-screen` | Windows display layout, privacy cover and connection status |
| `desktop-status` | Windows audio restoration |
| `route-probe/router` | Go client, Windows gateway and route selection tests |

Keep the Windows files separate from the mobile tree. Both targets modify
`flutter/lib/main.dart` and use different native bridges.

## Local setup

- Use Flutter 3.24.5 and generate the matching 1.5.3 bridge files before running
  `flutter test test/input_drag_release_test.dart` in the root Flutter directory.
  The mobile AOT helper is in `flutter-input/build-aot.ps1`. It applies the upstream
  SDK patch, so use a dedicated SDK checkout.
- Set `DISPLAY_HOST` to the Windows Tailscale IPv4 address before the AOT build.
  `DISPLAY_PEER_ID` is optional. Without a configured host, enter an address manually.
  Build defines are visible in the application. Never use them for passwords.
- The Windows gateway and audio helper read `DISPLAY_HOST` and `DISPLAY_PAD`
  from their environment. Use distinct Tailscale IPv4 addresses.
- The Go module expects a Tailscale v1.104.7 source tree at
  `route-probe/tailscale-src`. Run `go test ./...` from `route-probe/router`.
  The Windows overlay script also expects a local Go module cache in
  `route-probe/modules`.
- Bring your own wallpaper previews under `flutter/assets/privacy` and matching
  images in `PrivacyWallpapers` beside the Windows helper. APK packaging also
  requires local Android build tools, the original APK, the arm64 route library
  (`PAD7_ROUTE_CLIENT`) and a local signing key.

Device state, private artwork, signing material and build outputs stay local.
Keep upstream fixes on separate branches based on the current upstream code.

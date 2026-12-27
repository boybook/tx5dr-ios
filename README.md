# TX-5DR for iOS

Connects an iPhone or iPad to a [TX-5DR](https://github.com/boybook/tx-5dr)
station. The app finds or adds stations, signs in, and shows the station's own
Web UI. It needs iOS 17 or later.

## Layout

- `Packages/StationKit`: addresses, certificate pinning, the loopback gateway,
  station API calls and discovery. No UI; its tests run on macOS.
- `TX5DR`: the SwiftUI app and the web view.

## How a station is shown

WebKit gives the microphone, AudioWorklet and wake lock only to secure
contexts, which `http://<LAN address>` is not and `http://127.0.0.1` is. The
page is therefore loaded through `LocalGateway`, a loopback gateway inside the
app. It follows the desktop app's remote gateway (`docs/decisions/desktop-remote-station.md`
in the main repository). Keep these properties:

- A station keeps its gateway port for life, because the page origin and its
  storage depend on it. Each station has its own website data store.
- The gateway accepts only its own web view: loopback Host, own Origin, and a
  random cookie the page cannot read. Other apps share loopback on iOS.
- Nothing is sent before the certificate check. Credentials are sent only after
  the station answered with the instance ID it was saved with.
- Discovery saves only addresses that outlast the current link, never the
  self-assigned one of a USB cable, which the system may prefer.
- An encrypted station is never offered an unencrypted address.
- Entering the background closes every station connection. The station releases
  a transmission when its client's connection closes; a suspended app would
  otherwise leave the radio keyed until the station's timeout.

## Access and sign-in

The verified identity describes access to the station. Authentication off
permits operation, while public viewing allows anonymous read-only access.
Older identities without `allowPublicViewing` do not promise guest access.
The app does not save the access policy or infer the current role from it.

An address scan starts a new address check. After verification, a token scan
only fills the token field for the exact verified origin (scheme, host and
port). It leaves the name, certificate pin and station identity intact.
Address-only or mismatched QR codes keep the scanner open. Credential
validation and storage still happen on save.

Automatic sign-in stores a credential in the Keychain (this device only, while
unlocked). Turning it off leaves the station's own web session intact. **Sign
out** also clears that station's JWT and injection marker using a local blank
page at the same loopback origin, preserving unrelated preferences. An unfinished
sign-out blocks the next open until it is retried. Removing the station deletes
the whole data store.

The station home page can coordinate explicit sign-out through the optional
`stationSession` capability documented in the main project's
`docs/decisions/desktop-remote-station.md`. A web login takes precedence over
in-flight renewal without replacing the saved credential. A renewal replaces
only the original web session. Older web pages can only sign out of the web
session, so use the app's Sign out to stop automatic sign-in too.

## The station's screen

- A page with `viewport-fit=cover` gets the whole window and keeps clear of the safe
  area itself. The app tells it the rest through CSS variables, set by
  `StationPages.applyWindowShape`: `--window-corner-width` and `-height` for what the
  Back button and an iPad's window controls take at the top left, and
  `--window-corner-radii`, `-radius-top` and `-radius-bottom` for the window's corners
  (iOS 26 and later). The variables are described in the Web UI's `index.css`.
- Any other page, such as one of an older station or a plugin page, is kept out of
  what the system draws over, and starts below the Back button. `edge-sampler.js`
  reports the colors along its edges and `EdgeBackdrop` continues them, also for the
  inert page behind an open menu. It runs in its own content world, so pages cannot
  forge them. The colors also decide the status bar's text; a full-window page may
  declare its own with `theme-color`.
- `ImmersiveLayout` works from the window's geometry, never from the device model. The
  safe area need not be symmetric, and corners differ: a closed iPhone Duo has its
  status bar on the right and small corners at the hinge. The Home indicator's
  automatic hiding is the system's default; keep it.
- `WebPageView` lets pages lay themselves out while an iPad window is being resized.
  WebKit would scale a picture of the page until the window rests; see the comment there
  before changing how the web view gets its size.
- The page's own station menu leads back to the station list, through
  `station-bridge.js`, which offers the desktop bridge's `stations` capability.
  The app draws only the standard circular Back button, at the top left of pages the
  station opened, and a Stations button when the page has no such menu or the station is gone.
- Windows opened by a page (logbook, spectrum, plugins) are real windows stacked
  over the main page, which keeps running. Closing one must end its page.
- `page-audio.js` and `StationPages.restoreAudio()` bring back audio that WebKit
  leaves silent after a JavaScript dialog, a call or Siri. To check audio, watch
  `AudioContext.currentTime` advance; `state` is reported late.
- Web links open in the app: leaving it would end the connection.
- `StationConnection.relink()` restores the connections after the app returns, the
  network changes, or the system takes the microphone. It checks the station's
  identity first. In the background the microphone is muted and not ended,
  because the Web UI keeps using the stream it has.

## Develop

```bash
./scripts/test-stationkit.sh
node --test scripts/test-page-audio.mjs scripts/test-station-bridge.mjs
open TX5DR.xcodeproj
```

To run on a device, choose your team under Signing & Capabilities.
User-visible text is in `Localizable.xcstrings`; keep `en`, `zh-Hans` and `ja` complete.

## TestFlight

Use the Release target for `com.tx5dr.ios`. Increment `CURRENT_PROJECT_VERSION`
in both configurations before archiving. Install the Apple Distribution
identity and the TX5DR App Store profile in Xcode. Set `DEVELOPMENT_TEAM` and
`ASC_KEY_PATH` (an App Store Connect API key outside the checkout).
Team keys also need `ASC_ISSUER_ID`. The key ID defaults to the suffix of
`ApiKey_<id>.p8` or `AuthKey_<id>.p8`.

```sh
export TX5DR_RELEASE_DIR="$PWD/build/$(git rev-parse --short HEAD)"
./scripts/test-stationkit.sh
node --test scripts/test-*.mjs
./scripts/testflight.sh archive
./scripts/testflight.sh validate
# Run separately when ready to deliver this exact IPA.
./scripts/testflight.sh upload
```

The script preserves the archive, dSYMs, IPA and checksum. Check the build
number and testing group in App Store Connect after processing. Uploading
does not submit the app for App Store review or create an external beta group.
If delivery is interrupted, check the upload status before trying again.

## License

Licensed under the [GNU General Public License v3.0](LICENSE).

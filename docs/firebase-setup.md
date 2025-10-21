# Firebase configuration

Google flagged the committed `GoogleService-Info.plist` so the real Firebase credentials are no longer stored in the repository. This keeps the keys out of Git while still letting the app load the file at build time.

## Local setup
- Copy `tangle/GoogleService-Info.plist.example` to `tangle/GoogleService-Info.plist`.
- Populate the placeholders with the values from the secure secret store.
- Alternatively, export your Base64 encoded plist as `GOOGLE_SERVICE_INFO_PLIST_BASE64` and run `./scripts/setup_google_services.sh` to materialize the file automatically.
- To create the Base64 payload from a plist you received, run `base64 < GoogleService-Info.plist | tr -d '\n'`.

## CI / automation
1. Store the Base64 encoded contents of the real `GoogleService-Info.plist` in your CI secret store (e.g. `GOOGLE_SERVICE_INFO_PLIST_BASE64`).
2. As part of the build step, run `./scripts/setup_google_services.sh` so the file is recreated in `tangle/GoogleService-Info.plist` before Xcode builds.

## Rotating the keys
- Regenerate the Firebase iOS app keys in the Firebase console.
- Update the secret store with the new plist and rerun the setup script locally and in CI.

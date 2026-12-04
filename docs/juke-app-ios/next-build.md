# Notes for 0.2.0 (202612040001) (from 0.2.0 (202611300002), December 4, 2026) — all done in build 202612040001

- [x] **Bundle ID com.juke.iOS** Build 0.2.0 as `com.juke.iOS` instead of `com.juke.app`, so it uploads to the
      Juke app in App Store Connect.
      Assumption: the test bundles follow it (`com.juke.iOS.tests`, `com.juke.iOS.uitests`), and so do the sign-in
      URL type's name, the identifier registry, `scripts/build_and_run_ios.sh` and the docs.
      Assumption: the `juke-app://` sign-in scheme, the keychain item name and the shared keychain group
      (`com.juke.vibe.shared`) stay as they are; none depends on the bundle ID.
- [x] **Version** 0.2.0 stays; build 202612040001. Same features as 202611300002 (live radio), which was never uploaded.

# MusaicFM 1.5.0 publication

Published on **1 December 2026 at 18:03:22 UTC**, from source commit [`689f5913a8f11c9aafdafd719eaf82951ab448cf`](https://github.com/njsnx/MusaicFM/commit/689f5913a8f11c9aafdafd719eaf82951ab448cf). The release contains **1.5.0 (17)** of both `MusaicFMPreferences.app` and `MusaicFM.saver`, for Apple silicon and macOS 27 or later.

- [Public release and ZIP](https://github.com/njsnx/MusaicFM/releases/tag/v1.5.0)
- [Published Homebrew cask](https://github.com/njsnx/homebrew-tap/blob/3fa3ec9069503c4ed8cf4de40e1c9e5620c39d5f/Casks/musaicfm-modern.rb)
- [Publication verification receipt](publication-verification.json)
- [Apple's accepted notarization log](notary-log.json)
- [Subsequent release-script validation](workflow-validation.txt)

Install with `brew install --cask njsnx/tap/musaicfm-modern`. Homebrew installs the preferences app to Applications and the saver to the user's `Library/Screen Savers` directory. The cask conflicts with the upstream `musaicfm` cask.

## Notarization and recovery

Both bundles were signed with **Developer ID Application: HeyAye LTD (9AV85FH54X)**, with secure timestamps. Apple accepted submission `25e26eca-f7cc-4a3a-a07d-f0fb58cb4f9b`. The original submitted ZIP has SHA-256:

```text
ae897ab5d7716e45c255294a238def36aac1c38ea32706f5815a2e4373fa1dfb
```

The local executor did not have the original notarytool Keychain profile. Publication recovered the already accepted submission using the configured App Store Connect CLI credentials:

```sh
asc notarization list --limit 10 --pretty
asc notarization log --id 25e26eca-f7cc-4a3a-a07d-f0fb58cb4f9b
```

The log command returned a temporary developer-log URL. The log was downloaded without retaining that URL or any credentials. Its `Accepted` status, original archive SHA-256 and ticket coverage for both signed bundle CDHashes were verified before continuing. The app hash is `1353b940c092080f053ab6229451040e6ccfeee8`; the saver hash is `f516413279cdfbdcd593b905f27e286921f43e58`.

The preferences app's ticket was stapled and validated. Gatekeeper assessed the app as **accepted, Notarized Developer ID**. The saver passed strict signature verification and its signed hash is covered by Apple's accepted ticket. The final archive was then packaged and published; stapling changes the ZIP bytes, so its checksum differs from the original submission.

## Public artifact verification

The final `MusaicFM-1.5.0-macOS27.zip` is **1,261,756 bytes**, with SHA-256:

```text
17289526def58b475c0c3df8e9b02fe808c94d5727c4973eec7d3f7e10a77160
```

An independent unauthenticated download returned HTTP 200 and matched that hash. Both downloaded bundles reported **1.5.0 (17)** and passed strict signature verification. The downloaded preferences app's stapled ticket validated successfully. GitHub's release-asset digest and the live cask checksum matched the downloaded bytes.

Homebrew tap, explicit trust of this cask, metadata inspection and fetch completed successfully. The cask was published in tap commit `3fa3ec9069503c4ed8cf4de40e1c9e5620c39d5f`; its Git blob SHA is `84f210c55e099d257be7a79513c89a59e48a5861`.

## Scope and artifact locations

These checks establish signing, accepted notarization, the app's stapled ticket, public download integrity and Homebrew metadata/fetch. Homebrew installation, upgrade and uninstall were not exercised, and the published download did not receive a new runtime check. Earlier live service and screensaver-host behavior is recorded separately in the [final UI and cache checks](../../music-preferences/README.md) and [Apple Music checks](../../apple-music/README.md). Idle activation, lock-screen operation and multiple displays were not separately tested in the final UI pass.

The ZIP remains on GitHub Releases and the generated cask remains in `njsnx/homebrew-tap`. This source repository retains the packaging scripts, cask template and safe receipts; `build/` remains ignored. Keep the `v1.5.0` tag and released ZIP unchanged. Subsequent repository cleanup and release-script changes do not replace or reclassify these published bytes.

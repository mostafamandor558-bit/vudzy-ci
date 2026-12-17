# vudzy-ci

Emulator harness for the Vudzy Android apps. This repository carries the harness only: no app source,
no keystores or signing material, no secrets. Assume everything here is world-readable forever.

The builds it installs are downloaded at run time from public release assets, over plain anonymous
URLs, named one per line in `ci/review-manifest.txt`:

    label|url|sha256|size

`ci/mode.txt` selects the default mode. A non-empty `workflow_dispatch` `mode` input overrides it for
one run. The input is passed as data and rejects values outside letters, digits, `_` and `-`. In `review`
mode, the harness installs each build named in the manifest, verifies its sha256 and byte size, checks
the versionCode and APK hash on the device, opens the app, records the screens and crashes. One app per run.

Evidence (screenshots, ui dumps, logcat) is uploaded as a workflow artifact when the account's
artifact storage allows it; the log itself always carries the numbers as text.

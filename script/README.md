# Scripts

Helper scripts for building the app and regenerating its bundled time zone data. None of them is needed for `swift build` or `swift test`. Run them from the repository root on macOS with the Xcode command line tools; the Python scripts need Python 3.11 or later.

## Build and run

| Script | What it does | Requirements |
| --- | --- | --- |
| `build_and_run.sh` | Builds the app with SwiftPM, assembles `dist/Trailback.app` (bundle identifier `com.trailback.app`, executable `Trailback`, copied from the SwiftPM product `Journey`) with `Info.plist`, `AppIcon.icns` and the resource bundle, signs it ad hoc and opens it. `--release` builds optimised; `--stage-release` and `--stage-debug` only stage a signed bundle under `.build/`; `--logs` and `--telemetry` stream the app's log; `--debug` starts it under `lldb`. | Xcode 16 or later, `codesign` |
| `Info.plist` | The bundle's property list copied by `build_and_run.sh`. | none |
| `AppIcon.icns` | The app icon copied by `build_and_run.sh`. | none |
| `prune_stage_rollbacks.py` | Lists the previous app bundles `build_and_run.sh` keeps under `.build/journey-stage.*` and, with `--apply`, deletes all but the latest three. Called by `build_and_run.sh` after a successful install. | none |

## Time zone data

| Script | What it does | Requirements |
| --- | --- | --- |
| `build_timezone_index.py <public.zip> <output.jtz>` | Builds the indexed time zone boundary file from a timezone-boundary-builder release archive. See `Sources/Journey/Resources/TimeZones/Manifest.json` for the source and its hash. | none |
| `compress_timezone_index.swift <input.jtz> <output.jtz.lzfse>` | Compresses that index into the bundled `WorldTimeZones.jtz.lzfse`. Run with `swift script/compress_timezone_index.swift`. | Swift toolchain |

The time zone boundaries are derived from OpenStreetMap data: © OpenStreetMap contributors, ODbL 1.0. Keep the attribution and the manifest with anything you redistribute.

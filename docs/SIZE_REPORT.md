# Kairo – Dependency & APK size report

Measured on 2026-12-20 from `./scripts/build_release.sh`
(Flutter 3.29.3, `--release --obfuscate --split-debug-info --tree-shake-icons`, R8 + resource shrinking).

## Release artifacts (`dist/`)

| File | Size | Use |
|---|---:|---|
| `kairo-arm64-v8a.apk` | **15.93 MB** | Modern phones (recommended sideload) |
| `kairo-armeabi-v7a.apk` | **13.31 MB** | Older 32-bit phones |
| `kairo-x86_64.apk` | **17.08 MB** | Emulators / x86 Chromebooks |
| `kairo.aab` | 20.62 MB (upload) | Play Store – Play delivers a per-device split (~14–16 MB) |
| `kairo-universal.apk` | 45.59 MB | All three ABIs in one file; only for convenience |

Every per-device APK is under the 20 MB target. The universal APK is larger only because it bundles three copies of the engine; use the split APKs or the AAB.

## What is inside the arm64 APK (uncompressed)

| Part | Size | Note |
|---|---:|---|
| `libflutter.so` (engine) | 11.06 MB | Fixed cost of any Flutter app |
| `libapp.so` (our Dart code, AOT, obfuscated) | 5.24 MB | App + framework widgets used |
| `classes.dex` | 0.51 MB | Kotlin bridge + sqflite, after R8 |
| `NOTICES.Z` | 0.09 MB | Licenses |
| MaterialIcons font | 0.01 MB | Tree-shaken from 1.6 MB |
| Launcher icon, illustrations | ~0 | Vector drawables / CustomPainter, no bitmaps |

## Dependencies

| Package | Version | Kind | Why |
|---|---|---|---|
| `sqflite` | 2.4.2 | runtime | SQLite on the system `libsqlite` (no bundled native SQLite) |
| ↳ `sqflite_android`, `sqflite_common`, `sqflite_platform_interface`, `path`, `synchronized` | – | transitive | Pulled in by sqflite |
| `flutter_lints` | 5.0.0 | dev only | Static analysis |
| `sqflite_common_ffi` | 2.3.6 | dev only | In-memory DB for unit tests |

**Deliberately not used** (each would add size or a server/SDK dependency):

| Need | Instead of | Implemented with |
|---|---|---|
| Gemini API | `google_generative_ai` / Firebase | `dart:io` HttpClient + WebSocket (REST + Live API) |
| State management | Riverpod / Bloc / Provider | `ChangeNotifier` + `InheritedNotifier` |
| Speech-to-text | `speech_to_text` | Android `SpeechRecognizer` via MethodChannel |
| Text-to-speech | `flutter_tts` | Android `TextToSpeech` via MethodChannel |
| Notifications | `flutter_local_notifications` | `AlarmManager` + `NotificationManager` + boot receiver |
| Secure key storage | `flutter_secure_storage` | AndroidKeyStore AES-GCM |
| UUIDs, dates | `uuid`, `intl` | `Random.secure()`, small date helpers |
| Charts, icons, art | `fl_chart`, SVG/PNG assets | `CustomPainter` + vector drawables |

Result: one runtime package; everything else is the Flutter SDK or Android system services.

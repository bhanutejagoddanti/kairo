# Kairo — Smart To-Do AI

An offline-first, AI-assisted task manager for Android, built with Flutter, SQLite and Gemini.
Type or **speak** naturally ("I need to prepare for GATE, complete my Flutter project, and practice coding tomorrow").
Kairo extracts the tasks, deadlines, priorities, estimates, subtasks and dependencies. It then places them into your free time and keeps the plan healthy as things change.

Everything runs **inside the app**. There is no server: the app talks directly to Google's Gemini API with *your* key, pasted in Settings.

---

## Download

| APK | For | Size |
|---|---|---:|
| [**kairo-arm64-v8a.apk**](https://github.com/bhanutejagoddanti/kairo/raw/main/release/kairo-arm64-v8a.apk) | Almost all phones from 2017 on (**pick this one**) | 16.1 MB |
| [kairo-armeabi-v7a.apk](https://github.com/bhanutejagoddanti/kairo/raw/main/release/kairo-armeabi-v7a.apk) | Older 32-bit phones | 13.4 MB |

Requires Android 8.0+. To install, open the downloaded file on your phone and allow "Install unknown apps" for your browser or file manager when asked. Then open **Settings → Gemini AI** in the app and paste your key from [Google AI Studio](https://aistudio.google.com). Checksums are in [`release/SHA256SUMS.txt`](release/SHA256SUMS.txt).

---

## Screenshots

| Home | Assistant | Calendar |
|:---:|:---:|:---:|
| <img src="docs/screenshots/home.png" width="240"> | <img src="docs/screenshots/assistant.png" width="240"> | <img src="docs/screenshots/calendar.png" width="240"> |
| Greeting, today's progress ring, **Plan my day**, quick capture and the next tasks with deadline and estimate. | Plain-language requests become real tasks. The label under each reply shows which Gemini model answered; created tasks appear as chips. | Week strip and day timeline. Tasks are placed in your working hours (shaded) around existing blocks. **Auto-plan** fills free time. |

| Insights | Settings | Onboarding |
|:---:|:---:|:---:|
| <img src="docs/screenshots/insights.png" width="240"> | <img src="docs/screenshots/settings.png" width="240"> | <img src="docs/screenshots/onboarding.png" width="240"> |
| Completion and on-time rates, pending/overdue counts, streak, a completed-per-day chart, estimated vs. actual time and recent activity. | Paste your Gemini API key (encrypted with Android Keystore). Also: model fallback chain, Kairo's voice, working hours, reminders and theme. | Three short intro pages. Notification permission is requested at the end. |

**How it flows**

1. **Capture**: type or tap the mic on Home or Assistant. Without a key, an offline parser still adds tasks ("Call mom tomorrow 5pm 30m high priority").
2. **Understand**: Gemini turns the request into function calls (`create_task`, `generate_schedule`, …). The app validates every argument before anything is written.
3. **Plan**: a deterministic scheduler places the tasks in your free time, respecting dependencies, deadlines, breaks and locked blocks. Big changes and deletions show a confirmation card first.
4. **Remind & recover**: reminders fire before deadlines and blocks. Missed blocks are rescheduled automatically when you reopen the app.
5. **Talk**: with a key, the mic opens a hands-free **voice conversation** (Gemini Live). It listens continuously, replies in a natural voice, and you can interrupt it by talking or tapping the orb.

---

## Features

| Area | What it does |
|---|---|
| **AI assistant** | Natural-language task capture, multi-task extraction, goal breakdown, planning requests, productivity Q&A. Gemini can only call 9 whitelisted functions; Flutter validates and executes them. |
| **Function calling** | `create_task`, `update_task`, `delete_task`, `complete_task`, `get_tasks`, `get_availability`, `generate_schedule`, `reschedule_tasks`, `get_productivity_summary`. |
| **Confirmations** | Deletes and major schedule changes (moving existing blocks, deadline conflicts) appear as cards you approve or cancel. |
| **Structured output** | "Break down with AI" uses `responseSchema` JSON. Every field is re-validated before SQLite. |
| **Scheduler** | Deterministic Dart engine: working-hours windows, breaks, deadlines, dependencies (topological order, cycle detection), long-task chunking, locked blocks, conflict reporting, and a validator that rejects bad plans. |
| **Auto & missed rescheduling** | New tasks with an estimate are auto-placed when conflict-free. Missed blocks are detected on launch/resume, kept in history, and moved to new slots with updated reminders. Locked blocks are never moved silently. |
| **Voice** | Push-to-talk with Android's system `SpeechRecognizer` (prefers on-device), spoken replies via system TTS, mic permission handling, text fallback, and a configurable language tag. |
| **Notifications** | Deadline, start-of-block, overdue and daily-summary reminders using `AlarmManager` (exact if allowed, otherwise battery-friendly inexact). They are restored after reboot and re-synced whenever a task changes. No background service. |
| **Analytics** | Daily/weekly/30-day completion rates, pending/overdue/completed, streak, estimate vs actual (built-in timer), and trend charts drawn with `CustomPainter`. |
| **Offline** | All task, subtask, dependency, calendar, scheduling, reminder and analytics features work offline. Without network or key, the assistant switches to a deterministic quick-add parser (`Call mom tomorrow 5pm 30m !high`). |
| **Design** | Original "ink & iris" design system, light/dark themes, vector logo/adaptive icon, and CustomPainter illustrations. No image or font assets. |

### Screens
Home dashboard · AI Assistant · Task Manager · Smart Calendar (week strip + day timeline) · Task Details · Insights (analytics) · Settings (+ working-hours editor) · Onboarding.

---

## Gemini integration and quota resilience

Gemini is reached over HTTPS (`dart:io`, no SDK package) in this order:

1. **`generateContent`** with the primary model (default `gemini-flash-latest`).
2. **Fallback models** on 429/503/404 (default `gemini-3.5-flash-lite, gemini-flash-lite-latest`). Each model has its own free-tier quota.
3. **Live API** (`BidiGenerateContent` WebSocket, default `gemini-3.8-live`) when the standard endpoints are exhausted. Live models answer in audio, so the app requests an output transcription, uses that text, and speaks it with system TTS. The same function tools are used.

A turn that has already executed a tool is never replayed on another model, so nothing is applied twice.
The API key goes in the `x-goog-api-key` header (never a URL). It is stored with AES-GCM using an **Android Keystore** key and excluded from backups. All models and the mode (Auto / Standard only / Live only) are editable in Settings.

Context sent to Gemini is **compact**: current time/timezone, working hours, up to ~14 relevant tasks (overdue, due soon, keyword matches, high priority), today's schedule, and the last 10 chat turns. The whole database is never sent.

---

## Architecture

```
lib/
  main.dart, app.dart
  core/
    ai/            gemini_client (REST + Live), assistant_engine, tool_declarations,
                   tool_executor (validation + confirmations), validation, quick_parser (offline)
    analytics/     analytics_service
    database/      app_database (schema + migrations), task_repository (all SQL)
    notifications/ reminder_service (SQLite ⇄ AlarmManager)
    platform/      native_bridge (single MethodChannel)
    scheduler/     scheduler (pure Dart engine), schedule_service (DB glue)
    theme/         tokens, app_theme
    utils/         dates, uuid
    voice/         voice_controller
  features/        dashboard, assistant, tasks, calendar, analytics, settings, onboarding, home
  shared/          models, providers (AppState + AppScope), widgets (components, CustomPainter art)
android/app/src/main/kotlin/…/
  MainActivity.kt  speech, TTS, permissions, channel
  Notifier.kt      AlarmManager + NotificationManager + boot restore
  SecureStore.kt   Android Keystore AES-GCM
```

**Database** (SQLite via `sqflite` on Android's system libsqlite): `tasks`, `subtasks`, `task_dependencies`, `schedules` (with history: superseded / missed / done rows are kept), `availability`, `conversations`, `preferences`, `reminders`, `activity_logs`.
It uses UUID keys, foreign keys with cascades, CHECK constraints, indexes, transactions, versioned migrations, and UTC epoch-ms timestamps converted to local time only at the UI/AI boundary.

**State**: one `ChangeNotifier` (`AppState`) exposed through an `InheritedNotifier`, so no Riverpod/Provider dependency is needed.

---

## Setup

All tooling for this project lives in `.toolchain/` inside the project folder: JDK 21, Android SDK, pub cache, Gradle caches and logs. Deleting the folder removes everything. Flutter itself is the SDK already installed at `~/flutter`.

```bash
./scripts/setup_toolchain.sh   # one time: JDK, Android SDK, Gradle into .toolchain/
source env.sh                   # every new shell
flutter test                    # unit + widget tests
./scripts/build_release.sh      # APKs + AAB into dist/
```

Install on a phone (USB debugging on):

```bash
source env.sh && adb install -r dist/kairo-arm64-v8a.apk
```

Then open **Settings → Gemini AI**, paste a key from Google AI Studio, and tap **Test connection**.

### Live AI test (optional)

```bash
GEMINI_API_KEY=your_key flutter test test/integration/gemini_live_test.dart
GEMINI_MODE=live GEMINI_API_KEY=your_key flutter test test/integration/gemini_live_test.dart
```

The key is read from the environment only.

### Release signing

`scripts/make_keystore.sh` creates `android/keystore/release.jks` and `android/key.properties` (both git-ignored). **Back them up.** You need the same key for every future update.

---

## Tests

| Suite | Covers |
|---|---|
| `test/scheduler_test.dart` | Slots, breaks, locked blocks, deadline/priority order, dependencies, chunking, deadline misses, no-slot rollback, cycles, AI order hints, validator |
| `test/parsing_test.dart` | Offline quick-add parser; strict validation of AI fields (titles, enums, ISO dates, ranges, UUIDs) |
| `test/database_test.dart` | Migrations, FK/cascades, UTC storage, executor batch creation with dependencies + auto-schedule, all-or-nothing validation, unknown functions, delete confirmation, locked blocks kept on re-plan, missed-task recovery, analytics |
| `test/app_smoke_test.dart` | Boots the real app on real SQLite and walks onboarding → Home → Tasks → Detail → Assistant (offline) → Calendar → Insights → Settings → dark theme |
| `test/integration/gemini_live_test.dart` | Real Gemini: multi-task extraction → validated rows → scheduled blocks; delete deferred; bad key classified |

See [docs/SIZE_REPORT.md](docs/SIZE_REPORT.md) for dependency choices and measured sizes.

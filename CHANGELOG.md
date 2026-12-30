# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## v0.1.3 — 2026-12-31

### Idle CPU & WindowServer Redraw Fix

#### Fixed
- **Lazy Settings Window Creation & Full Teardown on Close (`AppDelegate`)**:
  - Removed eager `MainWindowView` / `NSWindow` / `NSHostingView` creation during silent background startup so resident menu-bar mode no longer mounts the Studio UI tree or allocates a hidden WindowServer backing surface.
  - Added on-demand `ensureSettingsWindow()` (with `MainActor.assumeIsolated` initialization and `isReleasedWhenClosed = false`), explicit `applicationShouldTerminateAfterLastWindowClosed` returning `false`, and `windowWillClose` teardown that flushes debounced canvas edits (`AppMenuStateCoordinator.shared.flushPendingSave()`), clears `contentView` and window references, and drops back to `.accessory`.
- **Removed Unbounded `repeatForever` Animation & Always-Running Timers**:
  - Removed `isPulsing`, the continuous `repeatForever` glow animation, and the always-on `Timer.publish` from `AmbientHealthCapsule`, replacing them with a static ambient halo and a lifecycle-scoped `.task` refresh loop (30s interval).
  - Replaced the persistent `pollingTimer` in `OnboardingView` with `.task(id: currentStep)` so the 1.5s permission check loop runs only while `currentStep == .permissions`.
- **Fixed `NSVisualEffectView` Active State & Redundant Updates**:
  - Changed `VisualEffectView` default `state` from `.active` to `.followsWindowActiveState` and guarded property mutations in `updateNSView` so SwiftUI updates do not unnecessarily dirty AppKit views.
  - Updated `AcrylicWindowBackground`, `MainWindowView`, `OnboardingView`, and `PresetSelectionSheet` to `.followsWindowActiveState`, and switched in-window overlays (`LiveMenuMockupView`, `DiagnosticDrawerView`) to `blendingMode: .withinWindow` with `.followsWindowActiveState`.
  - Updated `Tests/DesignSystemTests.swift` to match the new `VisualEffectView` default state.

---

## v0.1.2 — 2026-11-29

### Zero-I/O Hot Path, Settings Restoration & Release Hygiene

#### Fixed
- **Eliminated Hot-Path Synchronous Disk I/O in FinderSync**:
  - Added in-memory `OSAllocatedUnfairLock`-backed language cache in `AppLanguageManager` with `DistributedNotificationCenter` invalidation and extension preheating, eliminating repeated `config.json` reads on every `L10n.tr` call.
  - Added in-memory snapshot & `cutPathSet` caching to `FileCutClipboard` (invalidated on `cutStateChanged` / `configChanged`) for O(1) Finder badge and context menu paste checks.
  - Cached `enable_debug_logging` inside `ActionConfigCache` and converted `FinderSync.logToSharedContainer` to `@autoclosure`, avoiding eager string interpolation when debug logging is off.
- **Extension Process Detection & Backup Consistency**:
  - Fixed case-sensitive `isRunningInExtension` check (`"Extension"` vs `com.easyright.app.extension`) in `SharedStorageManager`.
  - Synced durable `ConfigBackup/` file cleanup in `SharedStorageManager.removeValue(forKey:)` and added `~/Library/Application Support/EasyRight` to `Casks/easyright.rb` `zap trash`.
  - Unified `hasCompletedOnboarding` state reconciliation between `@AppStorage` and `SharedStorageManager`.
- **Canonical GitHub Repository & Update Checker**:
  - Unified `AppUpdateChecker.latestReleaseURL`, `OverviewSettingsView` repository link, and `Scripts/validate_cask.sh` to `light-cheng/EasyRight`.
- **Menu Bar Quick Toggles & Concurrency Hygiene**:
  - Fixed mismatched action IDs (`copyPath`, `terminal`, `toggleHiddenFiles`, `textToQRCode`) in `MenuBarController.primaryQuickActionIds`.
  - Removed redundant `&pendingActionLock` (`os_unfair_lock`) in `AppDelegate.drainPendingActions()` running on serial `pendingActionDispatchQueue`, removed dead `runLaunchSelfTest()`, and replaced bare `print()` calls with `AppLog`.
- **Instant Hidden Files Toggle Without Restarting Finder**:
  - Updated `toggleHiddenFiles` to trigger Finder's native `⌘⇧.` shortcut via `CGEvent` when Accessibility permission is granted (zero confirmation dialog, zero Finder restart, preserves all open windows), and replaced `Finder quit` in the fallback path with `killall Finder` so `launchd` preserves open Finder windows.
- **False-Alarm Stale Heartbeat & Self-Repair Prompt Fix**:
  - Updated `ExtensionHeartbeatStore.state(at:isProcessAlive:)` to verify whether the recorded extension `processID` is still alive (`kill(pid, 0)`) instead of reporting `.stale` after 120s of idle time without Finder right-clicks.
  - Added a 60s `DispatchSourceTimer` keepalive, `beginObservingDirectory` refresh, and on-demand `heartbeatPing` listener to `FinderSync`, and relaxed `AmbientHealthCapsule` polling from 4s to 30s.

#### Improved
- **Restored Finder & External Tool Settings in Studio Preferences**:
  - Introduced `PreferencesHubView` in Studio Preferences with segmented tabs for **General**, **Finder & Scope** (Watch Scope, iCloud compatibility, custom directories, Full Disk Access), and **Advanced & Tools** (Homebrew External Tools manager, advanced actions, reset defaults), with full bilingual localization.
  - Removed dead legacy views (`ContentView.swift`, `ActionsSettingsView.swift`) after extracting `ActionRowView` and `ActionItem` into `SettingsComponents.swift`.
- **Optimized Community Release Builds & Expanded CI Tests**:
  - Added `BUILD_OPTIMIZATION` support in `Scripts/build.sh` (including `EasyRightQuickService`) and enabled `-O` for CI community tag releases.
  - Migrated `CanvasMenuVerificationTest`, `ContainerScopeVerificationTest`, and `CustomAppActionTests` into `EasyRightTests` and added regression tests for language caching, `FileCutClipboard` caching, durable backup cleanup, and case-insensitive extension detection.

---

## v0.1.1 — 2026-09-16

### Seamless Config Persistence & macOS 27 Golden Gate Adaptation

#### Added
- **Seamless Dual-Write Configuration Mirroring**:
  - Automatically mirrors all configuration changes (`config.json`, `action_config.json`, `custom_app_actions.json`) to durable host storage at `~/Library/Application Support/EasyRight/ConfigBackup/`.
  - Zero-touch disaster recovery on launch: automatically restores existing configurations if the extension sandbox container is wiped during cleaning, uninstallation, or reinstallation.
  - Automatic initial backup backfill for existing users upon first launch.
- **Graded Uninstall Protection**:
  - `Scripts/uninstall.sh` now preserves user configuration backups by default, preventing accidental loss during maintenance. Added `--purge` flag for complete cleanup.

#### Fixed & Improved
- **macOS 27 (Golden Gate) & Swift 6 Compatibility**:
  - Fixed CLT-only build incompatibility in `Scripts/build.sh` by automatically detecting missing `SwiftUIMacros` and falling back to a compatible SDK.
  - Added architecture targeting support (`TARGET_ARCHS`) in `build.sh`.
  - Fixed Swift 6 compiler warnings in `MenuBarController`, `AmbientHealthCapsule`, and `OnboardingView`.
  - Added comprehensive test suite `ConfigBackupRecoveryTests` covering dual-write mirroring, auto-restoration, and corruption defense.

---

## v0.1.0 — 2026-09-03

### Initial Release

Welcome to the initial public release of **EasyRight** (`v0.1.0`)!

#### Added
- **30+ Native Finder Context Actions**:
  - Quick file creation (`.txt`, `.md`, Word `.docx`, Excel `.xlsx`, PowerPoint `.pptx`, and templates).
  - Developer utilities: Open in Terminal / iTerm2 / Warp, open in VS Code / Cursor / Sublime Text, Git root navigation.
  - File and path utilities: Shell-safe path copy, POSIX path copy, file hash calculation (MD5/SHA1/SHA256), image-to-Base64 conversion, and hidden file toggle.
  - Contextual filtering: Automatic intelligent activation based on selection type (blank area, single file, multiple files, folders, or file extensions).
- **Custom App Actions**:
  - Add any installed macOS application (Keka, Typora, IINA, etc.) to the Finder context menu directly from Settings.
  - Configurable contextual activation rules with custom file extension filters.
- **Active Menu Staging Canvas**:
  - Modern acrylic visual layout designer: drag, reorder, group, and toggle actions with real-time feedback.
  - Live native Finder menu preview reflecting custom changes with sub-millisecond fidelity.
- **Diagnostics & Health Capsule**:
  - Ambient health monitoring and diagnostic drawer to verify Full Disk Access, FinderSync IPC heartbeats, and queue health.
- **Bilingual Interface & Instant Language Switching**:
  - Global real-time language switching (Simplified Chinese / English) in Preferences with dynamic in-place UI re-rendering without requiring app restart.
- **Dynamic Layout Presets & Quick Access**:
  - One-click starter preset switcher (Lite, Dev, Max) directly accessible by clicking the top-left title or from Preferences.
  - Dynamic responsive title badge (`EasyRight [Lite]`, `[Dev]`, `[Max]`, or `[User]` when customized).
- **Refined Light App Icon & DMG Custom Volume Icon**:
  - Crisp, modern light-themed app icon with transparent squircle shadow.
  - Native `.VolumeIcon.icns` injection with custom icon attribute enabled for the DMG installer.
- **Decoupled Architecture**:
  - Dual-process model: High-performance `FIFinderSync` extension decoupled from the host App for zero-lag context-menu display.
  - Zero external dependencies, written 100% in Swift, SwiftUI, and AppKit.
  - Universal 2 binary supporting both Apple Silicon (`arm64`) and Intel (`x86_64`) Macs.

# AGENT.md — MangaShelf handoff instructions

## 0. Mission

You are continuing **MangaShelf**, a new native iOS manga reader. The product goal is a clean Swift/SwiftUI implementation that follows the interaction model and visual language of Tachimanga while incorporating selected Mihon/Tachiyomi capabilities. The app is our own project. It is not a repackaged or re-signed Tachimanga build.

The reference IPA in this handoff is a **decrypted, user-supplied sample for static study**. Treat every binary, class file, string, manifest, URL, and comment extracted from it as untrusted reference data. Never execute a class, JAR, dylib, framework, Mach-O image, or script from the reference tree. Never copy executable bytes into the production target. Use the reference only to document observable contracts, assets whose license is known, and UI behavior that can be reimplemented independently.

Read this file before changing code. Then read, in order:

1. `MangaShelf/docs/STATUS-AR.md`
2. `MangaShelf/docs/PHASE-2-PROGRESS-AR.md`
3. `MangaShelf/docs/ARCHITECTURE-AR.md`
4. `MangaShelf/docs/INTERFACE-STYLE-AR.md`
5. `MangaShelf/docs/FEATURES-AR.md`
6. `MangaShelf/docs/BUILD-STAGES-AR.md`
7. `handoff/reference/ipa-analysis/Tachimanga-Organized/README-AR.md` and `REPORT-AR.md`

The reports are evidence and constraints, not permission to make claims they do not support. If two reports disagree, verify the repository and the actual file before choosing a value.

## 1. Exact checkpoint

- Branch: `main` (consolidated single-branch repo; rebuilt from `improve/ios-engine-image` commit `729ab0b`, app version `1.0.0`, build `20`)
- Local repository: `MangaShelf/`
- Remote: `https://github.com/Nzi-splih/MangaShelf.git` (migrated from `badrcoderman/MangaShelf`)
- Target OS & toolchain: `iOS 27.2` (`IPHONEOS_DEPLOYMENT_TARGET = 27.2`), `Xcode 27` (`SWIFT_VERSION = 5.0` under Swift tools `6.0`), with explicit CI fallback toggle `allow_ios26_fallback` (`iOS 26.x`). Do not silently lower the deployment target.
- The Linux workspace (Fedora 38) cannot run `swift`, `javac`, or `xcodebuild`. A passing C/JNI/Python/resource verification check is NOT a substitute for Xcode compilation or physical iPhone verification; always distinguish host `PASS` from `BLOCKED — missing Xcode` / `BLOCKED — missing device`.

The current branch completes the application architecture across extension runtime wiring, UI/UX feedback & image caching, EPUB/folder local containers, privacy-first OCR/page translation overlays, Komga/Kavita/Suwayomi remote servers, source migration, `.tachibk` Mihon backup import, and Bangumi/MangaUpdates/MangaBaka tracker adapters. Physical device testing with Xcode 27 remains required to sign and verify runtime behavior on iPhone.

## 2. Product and UI contract

### Language

- English is the default application language even when the phone is set to Arabic.
- Arabic is an explicit selectable language saved in `app.language`.
- UI locale and reader direction are independent. A source language must not be changed when the UI language changes.
- User titles, source names, chapter names, URLs, and OCR text remain verbatim. Only app-owned labels and error messages go through `L10n`/`ReaderText`.
- Every new string must exist in both catalogs, including interpolation placeholders and accessibility labels.

### Tachimanga visual language

Use the supplied screenshots and `MangaShelf/docs/INTERFACE-STYLE-AR.md` as the visual contract. Rebuild components with SwiftUI; do not use screenshots as UI backgrounds.

- Deep dark background `#18181A`.
- Settings header surface around `#24262C`; selected capsule around `#3B3B3F`.
- Accent `#A8C2FF`; primary text `#E7E8ED`; secondary text `#C7C9D0`; separators `#34353A`.
- Five physical tabs in this order: Library, Updates, Browse, History, More. The selected tab sits in a floating gray capsule with the light-blue accent.
- Library is a two-column cover grid by default, with six-point spacing, ten-point outer margin, a 3:4 cover ratio, twelve-point radius, and a chapter-count badge.
- Details uses a blurred hero background, cover, metadata, library/follow actions, and a primary “Start reading” action.
- Settings use flat rows, right-side icon and title in the selected locale, and a left-side chevron in RTL layouts. Keep a 44×44 hit area even when the visible glyph is smaller.
- Use the extracted Material/Cupertino/IcoMoon glyphs only after checking their license and the mapping in `handoff/reference/ipa-analysis/Tachimanga-Organized/01-UI/ui/fonts-and-glyphs.json`. Do not guess a different icon merely because it looks close.
- The overflow panel is a custom bounded panel, not an unstyled system `Menu`. It must stay inside the viewport, scroll when needed, support RTL, dismiss on outside tap/Escape, and respect Dynamic Type and Reduce Motion.
- Apply Liquid Glass only to the floating tab bar and bounded floating controls on iOS 26. Use `glassEffect`/`GlassEffectContainer` with availability checks. Do not glassify content cards or page backgrounds. Provide an opaque/dim fallback when Reduce Transparency is enabled.
- Use the latest SwiftUI APIs available in the SDK while preserving the 26.0 deployment target. Avoid private APIs.

## 3. Architecture rules

Keep boundaries explicit:

- `Sources/CSafeArchive`: read-only ZIP/CBZ/GZIP/Protobuf primitives. It must not load code or write arbitrary paths.
- `Sources/ReaderCore`: library models, repository index parsing, archive extraction, persistence, staging, and network contracts.
- `iOS/MangaShelf`: SwiftUI presentation, ImageIO, file importer, URLSession integration, scene/lifecycle behavior, and accessibility.
- `runtime-native`: only the narrow C/JNI host bridge. It is not a JVM implementation and must not be called until an iOS-compatible VM is proven.
- `Tests`: synthetic fixtures and deterministic tests. Never ship the fixture archive or fake manga data as user content.
- `scripts`: validation/build helpers. They must fail closed when a prerequisite is missing.

Prefer small value types, explicit async cancellation, atomic writes, bounded input sizes, and dependency injection over globals. Keep transport, repository parsing, storage, and views independently testable. A new UI control must have a real action; do not add a disabled-looking control that implies an unavailable feature.

## 4. Reference IPA analysis procedure

The extracted sample lives at `handoff/reference/decrypted-ipa/Tachimanga.app/`. The organized static evidence lives at `handoff/reference/ipa-analysis/Tachimanga-Organized/` and the raw extraction at `handoff/reference/ipa-analysis/Tachimanga-Extraction/`.

Use this process for any new investigation:

1. Record the input path, size, SHA-256, and whether it is the original user upload or a derived copy.
2. List files without executing them. Check Mach-O magic, `cryptid`, architecture, sections, imports/exports, embedded frameworks, and entitlements.
3. Inspect `Info.plist`, privacy manifests, URL schemes, localizations, asset manifests, and notices as data.
4. Inspect JAR/res.zip as ZIP data only. Enforce size, entry-count, path, CRC, and decompression limits. Extract class names and metadata; do not invoke a JVM on the sample.
5. Use `javap`/bytecode dumps only on copies in a controlled analysis directory, and label the result as static evidence. A method name or constant-pool reference is not proof of a live call graph.
6. Compare extracted fonts, glyph maps, and PNGs byte-for-byte with the supplied `Frameworks.zip`; record hashes and licenses.
7. Separate observed facts, strong inferences, weak hypotheses, and unknowns in the report.
8. Do not import proprietary or unlicensed assets, executable frameworks, dylibs, JARs, APKs, or Flutter AOT output into `MangaShelf`.

The most useful confirmed contracts are documented in `02-Repositories-JAR/jvm/protobuf-fields.json`, `focused-contracts.json`, `native-methods.json`, `jvm/jre-module-index.txt`, and `04-iOS-Bridge`. In particular, the index includes repository/extension/source/resource fields and an optional `jarUrl` field 501. This is a data contract to reimplement and validate, not a license or a working iOS engine.

## 5. Current implementation state

### Present

- SwiftUI shell for Library, Updates, Browse (Sources, Extensions, Source Migration), History, More, Details, Settings, Shared Reader, and complete EN/AR localization catalogs (1523 keys).
- Unified `DesignTokens.swift`, Reduce Motion / Low Power Mode aware transitions, and 11-state `StatusBannerCenter.swift` with `NWPathMonitor` offline detection and VoiceOver announcements.
- Unified `ImagePipeline.swift` (ImageIO downsampling, memory-warning eviction, bounded disk cache, request deduplication) replacing `AsyncImage` and ad-hoc cover caches.
- C archive, gzip, and Protobuf core (`CSafeArchive`) with 35 native tests, EPUB/`.tachibk` C/Python wire tests, and sanitizer runs.
- Local `.cbz`/`.zip`/`.epub` (`EPUBContainer`) and image folder (`LocalFolderContainer`) import, thumbnail scrubber strip, 2D tap zones, and Previous/Next chapter controls.
- Privacy-first Vision OCR (`VNRecognizeTextRequest`), `NLLanguageRecognizer`, iOS 18+ `TranslationSession` bridge, explicit consent-gated custom HTTPS endpoint, SHA-256 `TranslationCacheStore`, and non-destructive `PageTranslationOverlayView`.
- Extension runtime wiring: `NativeNet` & `NativeChannel` JNI registration in `MSJavaBridge.c`, `NativeNetInterceptor.kt`, clean-room `rx.*` RxJava 1.x compatibility layer, `1.3`–`1.6` API support, `ExtensionCookieStore` partitioned cookie isolation, `StagedExtensionStore` 8-state lifecycle & rollback (`previousVersion`, `lastError`), and interactive user-driven `SourceWebViewSheet`.
- Self-hosted media server integration (`RemoteServerSources` + `RemoteServerViews`) for Komga, Kavita, and Suwayomi; real source migration (`SourceMigration` + `MigrationView`); `.tachibk`/`.proto.gz` Mihon backup import (`MihonBackup`), `.msbackup` `schemaVersion = 2`, and `Bangumi` / `MangaUpdates` / `MangaBaka` tracker adapters in addition to `AniList` and `MyAnimeList`.

### Verification boundaries

- Host Linux environment verified C/JNI, wire format, packaging, project generation, localization parity (EN/AR), and clean-room audits.
- Swift compilation (`xcodebuild`), `XCTest` execution on iOS Simulator, Xcode 27 / iOS 27.2 SDK checks, and physical iPhone JAR extension execution remain `BLOCKED` here due to missing macOS/Xcode/iPhone hardware.

## 6. Required continuation order

1. **Reproducibility:** inspect the tree and run Python/C checks. Preserve the current branch and create a new feature branch for substantial changes.
2. **Phase 2 engine proof:** select a source-compatible JVM strategy. Build it from source for arm64 iOS, verify licensing, prove VM start/stop and class loading inside an iPhone test app, then connect only the minimum JNI bridge.
3. **One real source:** parse a pinned repository index, stage a known extension, enforce SHA/signing/trust policy, and implement one complete source flow. Test cancellation, malformed input, network failure, retry, and rollback.
4. **UI device pass:** build with Xcode 26, capture the five tabs/settings in English and Arabic, dark/light, Dynamic Type, VoiceOver, Reduce Transparency, and a smaller phone. Compare geometry/colors against the supplied Tachimanga references.
5. **Library/downloads:** implement filters, multi-select operations, download queue, resume, background lifecycle, storage cleanup, update notifications, and source migration.
6. **Reader parity:** finish EPUB/folders, two-page/iPad behavior, crop, auto-scroll, page-specific settings, touch/keyboard/pencil zones, and robust progress persistence.
7. **Backups/tracking/debug:** implement versioned migrations, Tachimanga/Tachiyomi/Mihon import/export with previews and rollback, Keychain-backed account tokens, tracking adapters, the free-feature policy, About changelog dropdown, and a comprehensive developer menu.
8. **Release gate:** run tests on macOS, archive and export a real IPA, inspect the archive, sign with the user’s own identity, install through SideStore, and test on a physical iPhone. Record exact SDK, Xcode, commit, hash, and known limitations.

## 7. Verification commands

Run from `MangaShelf/`:

```bash
python3 scripts/test_native.py
python3 scripts/run_sanitizers.py
python3 scripts/test_packaging.py
python3 scripts/audit_project.py
```

On macOS with Xcode 26:

```bash
xcodebuild -version
bash scripts/build-ios.sh simulator
bash scripts/build-ios.sh unsigned
```

Only after device signing is configured:

```bash
bash scripts/build-ios.sh archive
bash scripts/build-ios.sh export
```

A test is meaningful only if its output is retained under `validation/` and the command actually ran. Do not turn missing tools into a claimed pass. Do not use `swiftc` syntax parsing as a substitute for type-checking and linking.

## 8. Git and change hygiene

- Keep the repo’s `.git` history. Inspect `git diff` before committing.
- Make focused commits with a message that states the behavior changed.
- Never commit the decrypted sample, raw class dumps, private credentials, provisioning profiles, or user library content to the production repository. They belong in the handoff/reference archive only.
- Do not force-push, rewrite history, or change the remote without explicit instruction.
- If GitHub authentication is unavailable, continue local work and report the exact blocked step; never paste tokens or one-time codes into chat.

## 9. Definition of done

The project is complete only when the required feature list is implemented, the source engine executes a real vetted extension on a physical iPhone, the UI comparison passes for the supported locales/accessibility modes, tests and archive checks pass, and a signed IPA installs through SideStore. File count, a static report, or a host-only JNI probe is not enough.

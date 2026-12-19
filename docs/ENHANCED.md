# Enhanced branch

This branch tracks upstream `develop` (migration base `c3a4a0e`). It includes the
reader, speech controls, WebDAV synchronization, search, bookshelf and a catalog
manager. The default build starts with a local Chinese classics index and supports
Wikisource and user-provided OPDS catalogs. Existing library data stays in the
application data directory.

## Catalogs and accounts

OPDS manifests are data only. The store checks the endpoint, type, version,
identity and size before adding an entry. Updating a manifest cannot silently
move an existing catalog to another host. Uninstalling a catalog removes its
entry from the search configuration.

`SourceExtensions.register` is an optional startup hook for trusted, compiled
code. The two optional roles are a personalized catalog and a discovery feed.
A provider supplies its identity, a site factory implementing `AccountSite`
and an application transport. A registration is immutable for the process.
Remote catalog files cannot register code or access this transport. The main
entry point does not register any provider. Account, cache and host permission
preferences are local and excluded from settings backup.

## Development

Install the Flutter version in `.github/flutter-version`. From the project root run

```sh
flutter pub get --enforce-lockfile
flutter gen-l10n
dart run build_runner build --delete-conflicting-outputs
node --test assets/foliate-js/test/*.test.mjs
flutter analyze --no-pub --no-fatal-infos --no-fatal-warnings
flutter test --no-pub
python3 scripts/test_verify_distribution.py
python3 scripts/verify_distribution.py --tracked
```

After changing reader JavaScript, rebuild the checked-in bundle in
`assets/foliate-js` with `npm ci` and `npm run build`. On macOS with Xcode,
run `flutter test --no-pub --dart-define=ANX_WEBKIT_QA=true test/book_player/reader_webkit_test.dart`
to exercise a real WebKit instance with synthetic books.

## Preview packages

Pushes to `enhanced` run the four jobs in `.github/workflows/enhanced.yml`.
Download the individual artifacts from the Actions run. Each job inspects its
package or the signed app before upload. Artifacts expire after 14 days.
The workflow requires no release credentials and creates no GitHub Release.

- macOS delivers an ad hoc signed DMG without notarization.
- iOS delivers an unsigned IPA that requires signing for the target device.
- Windows delivers a portable x64 ZIP without Authenticode signing.
- Android delivers a release-mode APK with a separate preview ID and a runner
  debug certificate. Builds on different runners may need a fresh installation.
  Back up preview data before uninstalling. Normal release builds keep the
  existing signing configuration.

The scanner detects selected file types, local overlays and common credential
formats. Review changes and generated files before distribution. A clean scan
cannot rule out all secrets or replace functional testing on target hardware.

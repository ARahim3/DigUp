# DigUp launcher on macOS

Continue on the main branch of ronraisch/DigUp. The goal is a single keyboard launcher with fast local actions and multimodal file retrieval on a 16 GB MacBook Air. Preserve the upstream CLI, media index and search quality. Keep changes on the fork.

## Build and run

Use Apple silicon, macOS 14+, Swift 6.2 or later, git and CMake or uv. Xcode 26 is required for release icons. Development builds can use standalone Swift with the macOS 15.2 SDK and the bundled icns. Quit any running upstream copy before testing. Both builds use the same bundle identifier and default data directory. To keep tests separate, run from the repository root with a temporary profile and a small folder of disposable sample files.

```bash
if [ -d /Applications/Xcode.app ]; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
./build.sh
swift test
demo="$(mktemp -d)"
mkdir "$demo/files"
printf 'A blue sailboat in Haifa' > "$demo/files/sample.txt"
build.noindex/DigUp.app/Contents/MacOS/DigUp \
  -defaultsSuite "org.digup.launcher.test.$$" -roots "$demo/files" \
  -indexDir "$demo/index.noindex" -modelsDir "$demo/models"
```

For ordinary use run the built app without these launch arguments. A development build is ad-hoc signed by default. Upstream Homebrew and release downloads do not contain this launcher. Review upstream updates manually. The fork does not start Sparkle.

## What changed

- Merged ARahim3/DigUp#58 (9ebe6a73) into dc2651ad. Apps.swift ranks app names and aliases with AppSearch. App discovery is asynchronous at startup and on panel open, throttled to five minutes.
- SearchPanel.swift routes calculations and conversions locally. Return copies and closes. Command-C copies. QuickTools.swift handles precedence, percent as division by 100, trig in radians, units, pace and keyboard mapping. Use decimal points, explicit operators and US volumes. A single measurement picks a default target, including imperial to metric. Foreign amounts default to the currency of the Mac’s Region setting. Use explicit targets to override these defaults. Bare pounds mean weight, and GBP or British pounds mean currency.
- Launcher.swift loads a fixed Frankfurter daily EUR table on a completed currency query, at most once per 24 hours after success. The query stays local. Dated stale cache is shown on failure. General settings can disable online rates and the filename fallback. Settings links use macOS-specific identifiers.
- The filename fallback uses the existing watcher for up to 256 recently changed paths in selected folders, kept in memory. Local Spotlight also supplies exact names and partial names of three or more letters or digits, including outside selected folders. Up to six extra rows, two-second timeout. Keyboard correction offers alternate spelling for apps, settings and names. Keep original text for semantic queries.
- No prewarming on panel open. Keyword search starts immediately. Startup counts run on the indexing queue. FTS ranks passages before generating highlights for the selected files. Independent filename lookup waits 135 ms. Semantic work starts after 20 ms for ordinary queries, 230 ms for short or numeric prefixes and 735 ms for app matches or a non-code keyword miss during initial app discovery. The active index loads its vectors in parallel with worker startup. The text worker uses the first query to initialize its pipelines. The native startup patch skips array formatting for logs and preallocates vocabulary tables. Exact app titles and settings skip inference. Command-O searches in the full window. The worker and vector matrix leave after 60 seconds idle. Up to 16 recent query embeddings stay in memory for repeat queries. Ranking always runs on the current index.
- Startup builds a small optional SQLite expression index on vector presence, segment ID and kind. The schema version is unchanged. Without the lookup the same queries work with a table scan. Keep the equality predicates in Searcher in sync with the indexed expression. Slow searches log queue, ranking and filter times. First-pass indexing defaults to AC power. Existing explicit preferences and incremental indexing remain intact.

- Drag the magnifier, empty field or header padding to reposition the hotkey panel. Double-click the magnifier to reset. Saved offsets are per display and result expansion stays inside the visible frame.

## Verification to continue

The local macOS 15.6.1 build passed 147 tests with both model files, including reference vectors. Use -debugOffscreen YES -debugQuery test -debugBenchmark "first|second" -debugQuit YES with disposable queries to log keyword and hybrid result readiness. This measures data availability before drawing. Add -debugBenchmarkGap 66 to exercise the 60-second idle exit between queries. Check the latest [CI run](https://github.com/ronraisch/DigUp/actions/workflows/ci.yml) for full build and tests. Run the steps below on a Mac before treating this as a tested daily launcher. Repeat measurements after each build. Process energy alone cannot establish battery life.

1. Build and launch the test profile. Use Shift-Command-Space before changing any system shortcuts. Confirm fast Return on saf, vsc, כרום, בירםצק and settings keyboard. Verify battery, Wi-Fi and privacy panes on the installed OS. Check app launching when already running and keyboard navigation as later results arrive.
2. Test sqrt(81)+2^3, 72 kg to lbs, 5:20 min/km to km/h, 100 USD to ILS, cached offline rates and invalid expressions. Verify Return and Command-C. Test rapid edits, Escape and reopening while a request is pending.
3. Create a uniquely named file and folder outside the sample root in a Spotlight-indexed location. After macOS indexes them, verify exact lookup, opening and Finder reveal. Turn off the General toggle and check they disappear after a fresh query. Verify normal files, images, code mode, Quick Look and the full search window.
4. Compare upstream dc2651ad and the fork with the same frozen corpus on the same machine. Use Activity Monitor for the app and helpers together. Record idle and peak memory, energy impact over matching idle intervals, actual battery decline over repeated unplugged runs at fixed brightness, and median and p95 time to first result for cold and warm queries. Separate bulk indexing from idle. Check that a calculator or quick launch from cold never starts an encoder and it exits about a minute after semantic use. Never publish raw query logs or filenames.
5. Once satisfied, disable only Show Spotlight search in System Settings → Keyboard → Keyboard Shortcuts → Spotlight, then assign Command-Space in DigUp → Settings → General. Leave Spotlight indexing enabled. Revert by restoring Shift-Command-Space in DigUp and re-enabling the macOS shortcut.

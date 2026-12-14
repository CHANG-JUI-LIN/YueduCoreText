# AGENTS.md

Rules for coding agents working in this repository. The contribution process, the dependency boundary between targets and licensing are in `CONTRIBUTING.md`; this file does not repeat them.

## Project

YueduCoreText is an iOS 17+ and macOS 14+ Swift package (tools 6.0) that lays out HTML/CSS chapters into pages with Core Text. It has two products:

- `YueduCoreText`: the HTML/CSS layout engine (`Sources/YueduCoreText/`: `Engine`, `HTMLCSS`, `Layout`, `Rendering`, `Interaction`, `PublicAPI`).
- `YueduCoreTextTypography`: CJK typography and vertical-writing utilities, independent of the engine.

The Yuedu Reader app is the main consumer and depends on a released version.

## Build and test

Tests run on an iOS Simulator; on macOS the package is only built (the tests use UIKit). Address the simulator by UUID (`xcrun simctl list devices available`):

```sh
export YUEDU_TEST_DESTINATION='platform=iOS Simulator,id=<simulator-uuid>'
xcodebuild -scheme YueduCoreText-Package -destination "$YUEDU_TEST_DESTINATION" -parallel-testing-enabled NO test
(cd Examples/StandaloneConsumer && xcodebuild -scheme YueduCoreTextConsumer -destination "$YUEDU_TEST_DESTINATION" -parallel-testing-enabled NO test)
xcodebuild build -scheme YueduCoreText-Package -destination 'generic/platform=iOS' -configuration Release CODE_SIGNING_ALLOWED=NO
xcodebuild build -scheme YueduCoreText-Package -destination 'generic/platform=macOS' -configuration Release CODE_SIGNING_ALLOWED=NO
```

- CI (`.github/workflows/ci.yml`) runs all four. Before a change is done, the directly related tests pass (`-only-testing:<test target>/<suite>`). A public API change also passes the standalone consumer.
- `xcodebuild test` can sit idle for minutes after its verdict. Only `** TEST SUCCEEDED **`, `** TEST FAILED **` or `** BUILD FAILED **` is a result. An `xcodebuild` that exits without one (a simulator that no longer exists, for example) did not run the tests: report its error.
- `Sources/YueduCoreTextTypography/VerticalOrientationTable.swift` is generated: change `scripts/vertical_orientation.py`, never the table. `python3 scripts/vertical_orientation.py --check` proves the committed table is what the script generates from the Unicode data file; it does not read the manifest. It downloads the Unicode data file unless given `--source`.

## Rules

- Sources build for iOS and macOS. They spell UIKit/AppKit types through the `Platform*` aliases in `Sources/YueduCoreTextTypography/PlatformTypes.swift`; where the two frameworks spell an operation differently, the code calls the helper in `PlatformShims.swift` or `Rendering/PlatformGraphics.swift`, whose iOS branch is the UIKit call itself. Both are public: the app bridges its own drawing through them.
- Vertical typography preserves UTF-16 offsets: consumers store reading positions as character offsets.
- Performance claims need the reproducible before/after measurements `CONTRIBUTING.md` lists. Fixtures, issues and performance metadata never contain book text, book or chapter titles, URLs, personal data or copyrighted books.
- Internal algorithm tests may use `@testable`. The standalone consumer and the public utility tests use only the public API.

## Releases

- Versions follow `CONTRIBUTING.md` (semantic versioning; during 0.x a minor version may change public API, with migration notes). Tags are bare versions (`0.30.1`, not `v0.30.1`).
- A release commit adds its `CHANGELOG.md` entry: `## [x.y.z] - YYYY-MM-DD` with `###` sections such as `Added`, `Changed`, `Fixed` and `Migration`. A removed or changed public API says so (**Breaking:**) and how to migrate.
- The three READMEs (`README.md`, `README.zh-Hant.md`, `README.zh-Hans.md`) change together.

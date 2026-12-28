# Contributing to Reddle

Start with a small, reproducible problem. For a new workflow or a large UI change, open an issue describing the review task first. Use the fictitious Fernway project for screenshots and examples. Report security issues [privately](SECURITY.md).

## Build and test

Use macOS 26 or later, Xcode 26 or later with Swift 6.2 or newer, and Python 3.9 or newer. The app uses Apple frameworks and the system SQLite library. No package manager or cloud account is needed for the Mac build.

Run these from the project root. Build first because the link tests launch the debug CLI.

```sh
swift build
swift test
python3 e2e/test_worktrees.py
python3 e2e/test_phone.py
scripts/package.sh
python3 e2e/test_install.py
scripts/ios.sh
```

The worktree tests use temporary Git repositories. The phone tests run a local server with stand-ins for Tailscale and launchctl. The installer tests use disposable directories. The iPhone simulator build needs the iOS SDK and no signing team.

Run `python3 e2e/test_app.py` in a logged-in Mac desktop session to exercise the actual window, keyboard, drawing, playback and accessibility behaviour. The debug driver uses separate libraries and clipboards. Pass a substring such as `video` to select tests, or set `JOBS=2` to reduce parallelism.

### Try the iPhone simulator

In a terminal, start a test server with a fresh copy of the sample project.

```sh
(
  set -e
  REDDLE_HOME="$(mktemp -d)"
  export REDDLE_HOME
  .build/debug/reddle import demo/fernway.json
  .build/debug/reddle serve --local --port 41781
)
```

Run the iPhone target in Xcode and enter `http://127.0.0.1:41781`. Local mode lets other programs on the Mac access the test library. Stop it with Control-C. For a physical device, follow the [iPhone setup](README.md#review-on-your-iphone).

## Project layout

| Directory | Responsibility |
| --- | --- |
| `Sources/ReddleCore` | SQLite, review model, media, drawing and handoffs |
| `Sources/reddle` | Command line, agent skills and local phone service |
| `Sources/ReddleApp` | Mac window, canvas and controls |
| `Sources/ReddleLink` | Phone connection, offline files and queued edits |
| `ios` | iPhone app and Xcode project |
| `skill/reddle` | Instructions installed for coding agents |
| `Tests`, `e2e` | Swift tests and integration tests |

The sample captures are checked in. To rebuild them, run `python3 demo/make.py` with Google Chrome and FFmpeg installed. Run `e2e/make-clip.sh` to recreate the synthetic playback fixture with FFmpeg. Neither is required to run the tests.

## Sending changes

Keep pull requests focused, describe what changes for a reviewer and include the relevant test results. Add a regression test when fixing a bug. Leave out private files, generated builds and signing material. Only contribute work you have permission to share under the [project license](LICENSE).

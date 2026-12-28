# Reddle

A Mac app for reviewing every screen and state of an app or website, and a command that gives your notes to AI agents.

An agent adds the screenshots and recordings. You go through them one by one or on a map, draw on them and write notes. The agent picks the notes up, fixes the work and attaches a new capture. You see before and after side by side, and accept the fix or send it back.

![The Screen view with a note](docs/images/screen.png)

![The map of the same project](docs/images/map.png)

## Try a review

You'll need macOS 26 or later and Xcode 26 or later with Swift 6.2 or newer. From the source directory, run the demo without installing anything into Applications or your agent settings.

```sh
scripts/demo.sh
```

Open **Confirm and pay** in the fictional Fernway project. Circle the Pay button and write “Show the total on the button.” Press Return to save. Open **Hand off** to see what you can share with an agent. The demo keeps changes in `.build/fernway`, separate from your usual review library.

## Install from source

```sh
scripts/install.sh --dry-run
scripts/install.sh
```

This builds and locally signs the Mac app, installs it in `/Applications` and links the `reddle` command into `~/.local/bin`. Add that directory to your PATH if needed. To install under your account, run `APP_DIR="$HOME/Applications" scripts/install.sh`. You can also run `scripts/package.sh` to build only, leaving the app in `dist/Reddle.app`.

Agent skills are optional. [Read the skill](skill/reddle/SKILL.md), then choose the agents you use.

```sh
reddle skill install --codex
reddle skill install --claude
reddle skill install --gemini
```

Use `scripts/install.sh --skills` to install the app and all three integrations in one step. Reddle leaves edited skills and older copies without an installation receipt alone. Updating the app restarts its phone service if it's already running.

## Review

Ask any agent that has the skill: "Capture every state of the checkout flow and put it in Reddle."

- **Go through screens** with the arrow keys or the strip at the bottom. `G` says a screen looks good and moves on.
- **Draw** with the tools on the left, then type. Return closes the note. Everything is saved while you type.
- **See the whole thing** by pressing `M` for the map. You can draw there too, and click an arrow or a flow name to write about the step or the flow.
- **Review video** the same way, whether it is a whole flow or one animation in a game. Pause and draw on the frame. Hold Shift and drag on the timeline to write about a stretch, or press `⇧N` to write about the whole clip. You can slow it down to a quarter, loop it, step through it frame by frame, and turn on its sound.
- **Compare** with `C` when a screen has an older capture. Videos play together.
- **Hand over your notes** in one of two ways. Tell the agent "pick up my Reddle notes", or use Hand off to copy a prompt or export a file. You can send everything, only what changed since last time, or the notes you tick.
- **Check fixes** from the notes panel, under Resolved.
- **Clear your notes** on one screen or in the whole project from the `…` menu in the notes panel. It asks first, and `⌘Z` brings them back. Notes that agents wrote stay.

- **Manage projects** from the bottom of the `⌘O` list. Rename or delete projects and versions, and see how much space they take. Delete a flow or a screen by right-clicking it. It asks first, `⌘Z` brings it back, and so does "Put back" under Deleted. Screens that agents archived are there too.
- **Free the space** with "Delete for good" under Deleted. That also removes the item from Reddle's backups, so nobody can bring it back.

Help > Keyboard shortcuts has the rest.

## Review on your iPhone

The iPhone app opens the same projects from your Mac. You can go through screens, draw, write, check fixes, step through videos, use the map and copy a prompt for an agent. It reaches your Mac through [Tailscale](https://tailscale.com), so it also works away from home.

1. Install Tailscale on the Mac and the iPhone, and sign in to the same account on both. HTTPS Certificates has to be on in the [DNS settings](https://login.tailscale.com/admin/dns) of your tailnet.
2. In Reddle on the Mac, choose File > Connect iPhone and turn it on. In a terminal, `reddle phone on` does the same.
3. Open `ios/Reddle.xcodeproj` in Xcode. Select your signing team, choose a unique bundle identifier and run the app on an iPhone with iOS 26 or later. For a development archive, `BUNDLE_ID=com.example.myreddle scripts/ios.sh TEAM` uses your own identifier and team ID. Keep the resulting `dist/Reddle.ipa` private.
4. Scan the code on the Mac with the app.

The Mac has to be on and awake. When it is not, you can go on with everything the phone already has, and "Download this version" gets the rest beforehand. What you do is kept on the phone and sent when the Mac is back. If a note was changed on both sides, both texts stay.

The connection starts off. Access is tied to the Mac owner's Tailscale identity. Any device signed in as that owner could connect. Use `reddle phone off` or **Turn off** in the same window to close it. See [Privacy and access](PRIVACY.md) before enabling this on a shared Mac.

## The command

Agents use `reddle`, and so can you. `reddle help` lists everything.

```sh
reddle import review.json                      # a whole set of screens, flows and arrows
reddle add pay.png -p Acme -v 2.4.0 --flow Checkout --title Pay --state declined
reddle pickup -p Acme --changed                # new notes, with marked-up images
reddle resolve n4 -m 'Button now says Pay $504' --after pay-new.png
reddle tidy -p Acme                            # archive what is done
reddle deleted                                 # what is deleted or archived, and how much space it takes
```

### Several branches or worktrees at once

Every version remembers the branch and worktree it came from, and the app shows the branch next to the version name.

- Give each branch its own version, such as "2.5 dark-mode". If an agent adds to a version from another worktree, Reddle stops it and suggests a name. `--join` adds anyway, for work that moved to another worktree. A new worktree on the same branch just carries on.
- `reddle pickup` takes the notes for the worktree the agent is in. If notes are only waiting for other work, it says which, and picks up nothing.
- None of this needs git. Without it Reddle remembers the project folder, mentions when two folders add to one version, and never stops anything.

`reddle sql` reads and changes the database directly, and makes a backup before it changes anything.

## Privacy

Reddle stores your library in `~/.reddle`. Use `reddle where` to see the active paths. Direct access to this folder can expose every project. For a sandboxed agent, approve only the commands it needs.

The app processes captures on your Mac. When you use an external agent, its provider may receive review text, paths, images and video frames. Your iPhone also keeps offline copies of work you open there. [Read about privacy and access](PRIVACY.md) before sharing sensitive material.

## Uninstall

Turn off the iPhone connection if you enabled it, then quit the Mac app. Run the following from the source directory, with the same `APP_DIR` and `BIN_DIR` overrides you used when installing.

```sh
scripts/uninstall.sh --dry-run
scripts/uninstall.sh
```

This removes the app and CLI link. Add `--skills` to remove unmodified skills installed by Reddle. To remove just the Codex skill, run `reddle skill uninstall --codex` before uninstalling the app. Your review library stays in place.

## Development

See [Contributing](CONTRIBUTING.md) for builds, tests, the simulator and a guide to the source. Report vulnerabilities using [the security policy](SECURITY.md).

Reddle was developed with help from AI coding and design tools. The app icon was created with an image generator. The demo uses fictional data, generated screens and recordings. You can use the Mac app and CLI without an AI account.

## License

[MIT](LICENSE). If you distribute a fork, please distinguish it from the original Reddle project.

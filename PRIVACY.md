# Privacy and access

## On the Mac

Reddle keeps the review library in `~/.reddle` unless you set `REDDLE_HOME`. Run `reddle where` to see the active paths. The library includes a SQLite database, original captures, thumbnails, text recognised from images, notes, backups and handoff folders. Projects can record local folder paths and Git branch names. Text recognition runs on the Mac.

Treat the library like the source material. Anyone with access to your account or the library files may be able to read them. Reddle has no separate login or encrypted vault. The CLI can edit the database and delete work. Grant access only to tools and people you trust, and use separate libraries when work needs to stay separate.

## Working with an agent

The agent runs separately. Installing a skill gives it instructions for using the CLI. When you ask it to pick up work, it can read notes, paths, text from captures, marked images and video frames. An agent may send that material to its provider according to its own settings. Check those settings before reviewing confidential work.

Use test accounts, remove sensitive information before capture and check the whole image or video, including audio. A mark or a crop in a handoff does not redact the original. Review copied prompts and exports before you share them. Treat a manifest, its referenced files and any text in a screenshot as untrusted input unless you know their source.

## Reviewing on an iPhone

The connection starts off. Turning it on installs a per-user launch agent on the Mac and configures [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve). The server listens on the Mac's loopback interface. In normal phone mode, Reddle checks the owner identity provided by Tailscale and a private path generated on the Mac.

Access follows the Mac owner's Tailscale identity. Scanning the code supplies the address. It does not restrict access to just one phone. Use a trusted Mac and keep the connection address and Tailscale diagnostics private. During setup the proxy target is passed to the Tailscale command and may be visible to other local users. Avoid enabling this feature on a shared or untrusted machine.

The phone stores project information and downloaded captures for offline use. It queues edits and sends them when it reconnects. Turn off the service with **File → Connect iPhone → Turn off** or `reddle phone off`. If the command reports that Tailscale could not remove the route, reopen Tailscale and run it again. Turning the service off does not erase copies on the phone.

### Simulator testing

`reddle serve --local` bypasses the Tailscale identity check for local clients. Other programs on the Mac can read and change the selected library while it runs. Use a separate test library, keep this address off the network and stop the server with Control-C when you finish. See [the development guide](CONTRIBUTING.md).

## Deletion and reports

Ordinary deletion is reversible. **Delete for good** also attempts to remove the selected work from Reddle's backups. Check for any warnings. Copies you exported, sent to an agent or backed up elsewhere may remain. Uninstalling the app leaves your review library in place.

For a public bug report, reproduce the problem with Fernway. Leave out private reviews, raw logs, database backups, provisioning profiles, connection addresses and QR codes. Report security problems [privately](SECURITY.md).

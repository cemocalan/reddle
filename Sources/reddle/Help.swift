let help = """
reddle: put screens in front of a reviewer, and pick up what they say about them.

LOOK
  status                            projects, versions and what is waiting
  tree [-p P] [-v V]                flows, screens and links with their ids
  show <id>                         everything about one project, version, flow, screen, link, note or handoff
  notes [-p P] [-v V] [--pending] [--changed] [--status S] [--screen s1] [--flow F]
                                    list notes. --pending: open or in progress. --changed: since the last handoff

ADD SCREENS
  import <manifest.json | ->        a whole review from one file (see: reddle help manifest)
  add <file>... -p P -v V [--flow F] [--chain]
      one file also takes:          [--title T] [--state S] [--key K] [--desc D] [--device D] [--source path] [--before old.png]
                                    [--elements elements.json] [--tags a,b]
  after <screen> <file>             add a new capture. The previous one becomes "before"
  new project|version|flow <name>   [-p P] [-v V] [--desc D]. For a version, --from <version> copies its structure
  new step|decision <title>         a flow chart node with no picture. -p P -v V [--flow F]
  link <screen> <screen> [--label "tap Continue"]
  unlink <screen> <screen>
  A version remembers the git worktree and branch it came from. Adding to it from another worktree stops and suggests a
  name of your own. --join adds anyway, for when you carry on the same work. Without git nothing is stopped.

WORK ON NOTES
  pickup [-p P] [-v V] [--changed] [--flow F] [--screen s1] [--limit N] [--claim] [n1 n2 ...]
                                    write the notes with marked-up images to a folder and print them. Default: all open notes
                                    for the worktree you are in. It says so when notes are for other work
  claim <note>...                   tell the reviewer you are on it
  resolve <note>... -m "what you changed" [--after new.png]
  reply <note> -m "question or comment"
  reopen <note> [-m "why"]
  note <screen> -m "text" [--box x,y,w,h | --point x,y] [--time 1.2 [--until 1.6]]
                                    leave a note yourself, in fractions of the capture from 0 to 1. On a video, --time is a
                                    moment in seconds, --until makes it a stretch, and neither means the whole video

ORGANISE
  edit <id> field=value ...         rename or change anything: title, name, state, desc, source, device, tags, flow, sort, x, y, label
  move <screen>... [--flow F] [--after s1 | --before s1]
  archive <id>...                   hide. restore <id>... brings it back
  tidy [-p P] [-v V] [--screens]    archive closed notes. --screens: also screens that look good and have no notes left
  rm <id>... --yes                  delete. A flow takes its screens along, and the last version its project. restore <id> brings it back
                                    --forever: also from every backup and from disk, for good. Without --yes it lists what would go.
                                    Links, notes and captures are always gone for good, with a backup made first
  deleted                           what is deleted or archived, with ids and disk space. The user sees the same under Manage projects

DATA
  sql "select ..." [--write]        run SQL directly. --write makes a backup first. Tables: reddle sql schema
  backup [list | restore <file>]
  gc [--yes]                        remove files and handoffs that neither the data nor a backup uses
  open [id]                         show it in the app
  phone [on [--port N] | off]       let the user's iPhone in over Tailscale, and show the code to scan
  serve [--port N] [--local]        --local lets in programs on this Mac without Tailscale. Set REDDLE_HOME for tests
  skill [install | uninstall] [--claude] [--codex] [--gemini]
  where                             paths Reddle uses, and the worktree it sees you in

Anywhere: --json for machine-readable output, --as <name> to sign as an agent.
-p and -v take a name or an id. Screens take an id (s12), or a key together with -p and -v.
"""

let manifestHelp = """
A manifest describes a version. Import it again after changes: screens are matched by key, a changed image becomes the
new "after", and notes stay where they are. Paths are relative to the manifest. Only "title" (or "key") is required per screen.

{
  "project": "Acme",
  "version": "2.4.0",
  "flows": [
    {
      "name": "Sign up",
      "chain": true,
      "screens": [
        { "key": "signup-email", "title": "Email", "capture": "shots/email.png",
          "device": "iPhone 17", "source": "app/signup/Email.tsx" },
        { "key": "signup-email-error", "title": "Email", "state": "error", "capture": "shots/email-error.png",
          "before": "old/email-error.png" },
        { "key": "has-account", "kind": "decision", "title": "Already registered?",
          "links": [ { "to": "login", "label": "yes" }, { "to": "signup-code", "label": "no" } ] },
        { "key": "signup-code", "title": "Code", "capture": "shots/code.mp4" }
      ]
    }
  ],
  "screens": [ { "key": "login", "title": "Log in", "capture": "shots/login.png" } ],
  "links": [ { "from": "signup-code", "to": "login", "label": "code expired" } ]
}

"chain": true links the screens of a flow in order.
"kind" is "screen" (default), "step" or "decision". Steps and decisions show on the map without a picture.
"elements" tells Reddle what is where, so a note can name the component under it. Coordinates are fractions, 0 to 1:
  "elements": [ { "label": "Continue button", "source": "app/signup/Email.tsx:42", "selector": "[data-testid=continue]",
                  "x": 0.05, "y": 0.88, "w": 0.9, "h": 0.06 } ]
"""

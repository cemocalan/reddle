let schemaVersion: Int64 = 5

/// Changes that came from the phone, so one that is sent twice is done once. `note_id` is the note a change made.
let arrivedSQL = """
CREATE TABLE arrived (
  id TEXT PRIMARY KEY,
  note_id INTEGER REFERENCES note(id) ON DELETE SET NULL,
  problem TEXT,
  created_at INTEGER NOT NULL
);
"""

public let schemaSQL = """
-- project, version, flow and screen: deleted_at is set with archived_at when something was deleted. Until it is put back or
-- deleted for good, its slug, key or version name carries "~deleted-<id>", so the name is free to use again.
CREATE TABLE project (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  slug TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  sort REAL NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, archived_at INTEGER, deleted_at INTEGER
);
CREATE TABLE version (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  sort REAL NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, archived_at INTEGER, deleted_at INTEGER,
  places TEXT NOT NULL DEFAULT '[]',
  UNIQUE (project_id, name)
);
CREATE TABLE flow (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL REFERENCES version(id) ON DELETE CASCADE,
  key TEXT NOT NULL,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  sort REAL NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, archived_at INTEGER, deleted_at INTEGER,
  UNIQUE (version_id, key)
);
CREATE TABLE screen (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL REFERENCES version(id) ON DELETE CASCADE,
  flow_id INTEGER REFERENCES flow(id) ON DELETE SET NULL,
  key TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'screen' CHECK (kind IN ('screen','step','decision')),
  title TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  device TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL DEFAULT '',
  tags TEXT NOT NULL DEFAULT '[]',
  sort REAL NOT NULL DEFAULT 0,
  x REAL, y REAL,
  verdict TEXT NOT NULL DEFAULT 'unreviewed' CHECK (verdict IN ('unreviewed','good','needs_work')),
  verdict_at INTEGER,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, archived_at INTEGER, deleted_at INTEGER,
  UNIQUE (version_id, key)
);
CREATE TABLE capture (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  screen_id INTEGER NOT NULL REFERENCES screen(id) ON DELETE CASCADE,
  kind TEXT NOT NULL CHECK (kind IN ('image','video')),
  file TEXT NOT NULL,
  label TEXT NOT NULL DEFAULT '',
  width INTEGER NOT NULL DEFAULT 0,
  height INTEGER NOT NULL DEFAULT 0,
  duration REAL,
  sha TEXT NOT NULL,
  elements TEXT NOT NULL DEFAULT '[]',
  ocr TEXT,
  sort REAL NOT NULL DEFAULT 0,
  author TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL, archived_at INTEGER
);
CREATE TABLE link (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL REFERENCES version(id) ON DELETE CASCADE,
  from_id INTEGER NOT NULL REFERENCES screen(id) ON DELETE CASCADE,
  to_id INTEGER NOT NULL REFERENCES screen(id) ON DELETE CASCADE,
  label TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, archived_at INTEGER,
  UNIQUE (from_id, to_id, label)
);
CREATE TABLE note (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL REFERENCES version(id) ON DELETE CASCADE,
  target TEXT NOT NULL DEFAULT 'screen' CHECK (target IN ('screen','flow','link','version')),
  screen_id INTEGER REFERENCES screen(id) ON DELETE CASCADE,
  flow_id INTEGER REFERENCES flow(id) ON DELETE CASCADE,
  link_id INTEGER REFERENCES link(id) ON DELETE CASCADE,
  capture_id INTEGER REFERENCES capture(id) ON DELETE SET NULL,
  fix_capture_id INTEGER REFERENCES capture(id) ON DELETE SET NULL,
  body TEXT NOT NULL DEFAULT '',
  marks TEXT NOT NULL DEFAULT '[]',
  time REAL,
  time_end REAL,
  time_mark REAL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','in_progress','resolved','closed')),
  author TEXT NOT NULL DEFAULT 'reviewer',
  assignee TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  reviewer_at INTEGER NOT NULL,
  handed_off_at INTEGER,
  archived_at INTEGER
);
CREATE TABLE reply (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  note_id INTEGER NOT NULL REFERENCES note(id) ON DELETE CASCADE,
  author TEXT NOT NULL,
  body TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE TABLE handoff (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  version_id INTEGER NOT NULL REFERENCES version(id) ON DELETE CASCADE,
  scope TEXT NOT NULL,
  note_ids TEXT NOT NULL,
  dir TEXT NOT NULL,
  author TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL
);
CREATE TABLE setting (key TEXT PRIMARY KEY, value TEXT NOT NULL);
\(arrivedSQL)
CREATE INDEX screen_version ON screen(version_id, sort);
CREATE INDEX capture_screen ON capture(screen_id, sort);
CREATE INDEX note_version ON note(version_id, status);
CREATE INDEX note_screen ON note(screen_id);
CREATE INDEX reply_note ON reply(note_id);
"""

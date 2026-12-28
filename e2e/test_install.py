"""Exercise the packaged app, CLI link and skill lifecycle in a disposable home."""
from hashlib import sha256
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = ROOT / "dist/Reddle.app"


class Installation(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="Reddle installer ")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.apps = self.home / "Test Applications"
        self.app = self.apps / "Reddle.app"
        self.bin = self.home / "Local bin"
        self.link = self.bin / "reddle"
        self.skills = [self.home / name / "reddle" for name in
                       (".claude/skills", ".codex/skills", ".gemini/config/skills", ".gemini/skills")]
        self.env = dict(os.environ, HOME=str(self.home), CFFIXED_USER_HOME=str(self.home),
                        APP_DIR=str(self.apps), BIN_DIR=str(self.bin), REDDLE_HOME=str(self.home / ".reddle"))
        self.scripts = self.home / "scripts"
        self.scripts.mkdir()
        for name in ("install.sh", "install-common.sh", "uninstall.sh"):
            shutil.copy(ROOT / "scripts" / name, self.scripts)
        # Reuse the real signed package instead of rebuilding it for every case.
        self.assertTrue(BUNDLE.is_dir(), "Run scripts/package.sh first")
        (self.home / "dist").symlink_to(BUNDLE.parent)
        package = self.scripts / "package.sh"
        package.write_text("#!/bin/bash\ntest -x dist/Reddle.app/Contents/Helpers/reddle\n")
        package.chmod(0o755)

    def command(self, *args, success=True):
        r = subprocess.run(args, env=self.env, cwd=self.home, text=True, capture_output=True, timeout=30)
        self.assertEqual(r.returncode == 0, success, (args, r.stdout, r.stderr))
        return r.stdout + r.stderr

    def install(self, *args, **kwargs):
        return self.command(self.scripts / "install.sh", *args, **kwargs)

    def uninstall(self, *args, **kwargs):
        return self.command(self.scripts / "uninstall.sh", *args, **kwargs)

    def test_preview_install_update_and_remove(self):
        library = self.home / ".reddle"
        library.mkdir()
        saved = library / "review"
        saved.write_text("keep me")
        self.install("--dry-run", "--skills")
        self.assertFalse(self.app.exists() or self.link.is_symlink() or any(p.exists() for p in self.skills))
        self.install()
        self.assertTrue(self.link.is_symlink())
        self.assertEqual(self.link.resolve(), (self.app / "Contents/Helpers/reddle").resolve())
        self.assertEqual((self.app / "Contents/Resources/LICENSE").read_bytes(), (ROOT / "LICENSE").read_bytes())
        self.assertIn("name: reddle", self.command(self.link, "skill"))
        self.assertFalse(any(p.exists() for p in self.skills))
        self.install("--no-skills")
        self.uninstall("--dry-run")
        self.assertTrue(self.link.exists())
        self.uninstall()
        self.uninstall()
        self.assertFalse(self.app.exists() or self.link.is_symlink())
        self.assertEqual(saved.read_text(), "keep me")

    def test_preserve_custom_skills(self):
        self.install("--skills")
        source = (ROOT / "skill/reddle/SKILL.md").read_bytes()
        for directory in self.skills:
            self.assertEqual((directory / "SKILL.md").read_bytes(), source)
        custom = self.skills[0] / "SKILL.md"
        custom.write_text("---\nname: reddle\n---\nMy changes")
        extra = self.skills[1] / "notes"
        extra.write_text("keep me")
        self.assertIn("Kept", self.command(self.link, "skill", "install"))
        self.uninstall("--skills")
        self.assertIn("My changes", custom.read_text())
        self.assertEqual(extra.read_text(), "keep me")
        self.assertFalse((self.skills[1] / "SKILL.md").exists())
        self.assertFalse(any(p.exists() for p in self.skills[2:]))

    def test_selected_agents_and_symlinks(self):
        self.install()
        self.command(self.link, "skill", "install", "--codex")
        self.assertEqual([d.exists() for d in self.skills], [False, True, False, False])
        self.command(self.link, "skill", "uninstall", "--codex")
        self.assertFalse(self.skills[1].exists())
        other = self.home / "custom"
        other.mkdir()
        (other / "SKILL.md").write_text("name: reddle")
        self.skills[1].symlink_to(other)
        for action in ("install", "uninstall"):
            self.command(self.link, "skill", action, "--codex")
            self.assertTrue(self.skills[1].is_symlink())
            self.assertEqual((other / "SKILL.md").read_text(), "name: reddle")
        self.command(self.link, "skill", "uninstall", "--codex=true", success=False)

    def test_only_managed_skills_update(self):
        self.install()
        old = b"---\nname: reddle\n---\nOld text"
        managed, legacy = self.skills[:2]
        for folder in (managed, legacy):
            folder.mkdir(parents=True)
            (folder / "SKILL.md").write_bytes(old)
        (managed / ".reddle-sha256").write_text(sha256(old).hexdigest())
        self.command(self.link, "skill", "install", "--claude", "--codex")
        self.assertEqual((managed / "SKILL.md").read_bytes(), (ROOT / "skill/reddle/SKILL.md").read_bytes())
        self.assertEqual((legacy / "SKILL.md").read_bytes(), old)
        self.command(self.link, "skill", "uninstall")
        self.assertFalse(managed.exists())
        self.assertEqual((legacy / "SKILL.md").read_bytes(), old)

    def test_foreign_app_and_command_are_untouched(self):
        self.bin.mkdir()
        self.link.write_text("different CLI")
        self.install(success=False)
        self.uninstall(success=False)
        self.assertEqual(self.link.read_text(), "different CLI")
        self.link.unlink()
        self.link.symlink_to(self.home / "other/Reddle.app/Contents/Helpers/reddle")
        self.install(success=False)
        self.uninstall(success=False)
        self.assertTrue(self.link.is_symlink())
        self.link.unlink()
        self.app.mkdir(parents=True)
        self.install(success=False)
        self.uninstall(success=False)
        self.assertTrue(self.app.exists())
        self.app.rmdir()
        self.app.symlink_to(BUNDLE)
        self.install(success=False)
        self.uninstall(success=False)
        self.assertTrue(self.app.is_symlink())

    def test_stop_phone_before_removing_the_app(self):
        self.install()
        path = self.home / "Library/LaunchAgents/app.reddle.phone.plist"
        path.parent.mkdir(parents=True)
        path.write_bytes(plistlib.dumps({"ProgramArguments": [str(self.link.resolve()), "serve"]}))
        self.assertIn("phone off", self.uninstall(success=False))
        self.assertTrue(self.link.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)

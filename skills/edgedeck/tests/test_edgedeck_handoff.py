import contextlib, importlib.util, io, json, os, re, tempfile, unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "scripts/edgedeck-handoff.py"
spec = importlib.util.spec_from_file_location("handoff", SCRIPT)
h = importlib.util.module_from_spec(spec)
spec.loader.exec_module(h)


def run(*args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        h.main([str(a) for a in args])
    return out.getvalue()


class HandoffTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.store = self.root / "store"
        self.page = self.root / "page.html"
        self.page.write_text("<html></html>")

    def items(self):
        return json.loads(run("list", "--store-dir", self.store, "--json"))

    def pin(self, target, *extra):
        return json.loads(run("pin", target, "--store-dir", self.store, "--json", *extra))

    def test_classify(self):
        self.assertEqual(h.classify("https://example.com"), "webURL")
        self.assertEqual(h.classify(str(self.page)), "localHTML")
        self.assertEqual(h.classify(str(self.root)), "folderLink")
        self.assertEqual(h.classify("hello there"), "textSnippet")

    def test_pin_html_schema(self):
        it = self.pin(str(self.page), "--agent", "tester", "--note", "n", "--width", "5000")
        self.assertTrue(re.fullmatch(r"[0-9A-F-]{36}", it["id"]))
        self.assertEqual(it["kind"], "localHTML")
        self.assertEqual(it["preferredWidth"], 1200)
        self.assertEqual(it["side"], "left")
        self.assertEqual(it["copyCount"], 0)
        self.assertEqual(it["readAccessDirectory"], str(self.page.resolve().parent))
        self.assertRegex(it["createdAt"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        self.assertEqual(it["handoff"]["sourceAgent"], "tester")
        self.assertEqual(it["handoff"]["summaryNote"], "n")
        mode = (self.store / "pinned-workbenches.json").stat().st_mode & 0o777
        self.assertEqual(mode, 0o600)
        self.assertEqual([p.name for p in self.store.iterdir() if p.name.startswith(".")], [])

    def test_dedupe_preserves_identity(self):
        a = self.pin(str(self.page), "--note", "one")
        b = self.pin(str(self.page), "--note", "two")
        self.assertEqual(a["id"], b["id"])
        self.assertEqual(a["createdAt"], b["createdAt"])
        self.assertEqual(len(self.items()), 1)
        self.assertEqual(self.items()[0]["handoff"]["summaryNote"], "two")
        self.pin(str(self.page), "--side", "right")
        self.assertEqual(len(self.items()), 2)

    def test_folder_symlink_and_unpin(self):
        d = self.root / "proj"
        d.mkdir()
        it = self.pin(str(d))
        link = Path(it["managedSymlinkPath"])
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.parent, self.store / "PinnedLinks")
        self.assertTrue(link.name.startswith(it["id"].lower() + "-"))
        run("unpin", it["id"], "--store-dir", self.store)
        self.assertFalse(link.is_symlink())
        self.assertTrue(d.exists())
        self.assertEqual(self.items(), [])

    def test_text_and_web(self):
        t = self.pin("just a note", "--kind", "text")
        self.assertEqual((t["kind"], t["groupTag"]), ("textSnippet", "snippet"))
        w = self.pin("https://Example.com/x#frag", "--group", "ai")
        self.assertEqual((w["target"], w["groupTag"]), ("https://example.com/x", "ai"))

    def test_install_skill(self):
        home, bin_dir = self.root / "home", self.root / "bin"
        run("install-skill", "--home", home, "--bin-dir", bin_dir)
        for rel in (".agents/skills", ".gemini/config/skills", ".codex/skills", ".claude/skills"):
            self.assertTrue((home / rel / "edgedeck").is_symlink())
        wrapper = bin_dir / "edgedeck-pin"
        self.assertEqual(wrapper.stat().st_mode & 0o777, 0o755)
        self.assertIn("python3 -B", wrapper.read_text())

    def test_managed_install_migrates_legacy_checkout_link_and_launcher(self):
        home = self.root / "home"
        link = home / ".codex/skills/edgedeck"
        link.parent.mkdir(parents=True)
        link.symlink_to(h.SKILL_DIR)
        wrapper = home / ".local/bin/edgedeck-pin"
        wrapper.parent.mkdir(parents=True)
        wrapper.write_text(h.legacy_launcher(h.SKILL_DIR))
        managed = home / "Library/Application Support/EdgeDeck/AgentSkills"

        result = run("install-skill", "--home", home, "--target", "codex", "--managed")
        self.assertIn("Launch or restart", result)
        self.assertEqual(Path(os.readlink(link)), managed / "current")
        self.assertIn(str(managed / "current/scripts/edgedeck-handoff.py"), wrapper.read_text())
        self.assertTrue((managed / "enabled").is_file())
        self.assertFalse((home / ".claude/skills/edgedeck").exists())

        custom = self.root / "Bot Runtime/skills"
        run("install-skill", "--home", home, "--skill-dir", custom)
        self.assertEqual(Path(os.readlink(custom / "edgedeck")), managed / "current")

    def test_managed_install_preserves_an_independent_skill_or_launcher(self):
        home = self.root / "home"
        foreign = self.root / "foreign"
        foreign.mkdir()
        link = home / ".codex/skills/edgedeck"
        link.parent.mkdir(parents=True)
        link.symlink_to(foreign)
        args = ("install-skill", "--home", home, "--target", "codex", "--managed")
        with self.assertRaisesRegex(SystemExit, "preserved existing skill link"):
            run(*args)
        self.assertEqual(link.resolve(), foreign)
        self.assertFalse((home / "Library/Application Support/EdgeDeck/AgentSkills/enabled").exists())

        link.unlink()
        link.mkdir()
        (link / "SKILL.md").write_text("owner's skill")
        with self.assertRaisesRegex(SystemExit, "preserved existing skill"):
            run(*args)
        self.assertEqual((link / "SKILL.md").read_text(), "owner's skill")

        (link / "SKILL.md").unlink()
        link.rmdir()
        wrapper = home / ".local/bin/edgedeck-pin"
        wrapper.parent.mkdir(parents=True)
        wrapper.write_text("owner's launcher")
        with self.assertRaisesRegex(SystemExit, "preserved existing CLI"):
            run(*args)
        self.assertEqual(wrapper.read_text(), "owner's launcher")
        self.assertFalse(link.exists())


if __name__ == "__main__":
    unittest.main()

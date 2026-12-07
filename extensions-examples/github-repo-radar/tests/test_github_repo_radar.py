import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest

MODULE_PATH = Path(__file__).resolve().parent.parent / "repo_radar.py"
SPEC = importlib.util.spec_from_file_location("repo_radar", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC is not None and SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


def _git(repo: Path, *args: str) -> None:
    subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        capture_output=True,
        text=True,
    )


class GitHubRepoRadarTests(unittest.TestCase):
    def test_convert_remote_to_github_url(self):
        self.assertEqual(
            MODULE.convert_remote_to_github_url("git@github.com:octocat/hello-world.git"),
            "https://github.com/octocat/hello-world",
        )
        self.assertEqual(
            MODULE.convert_remote_to_github_url("ssh://git@github.com/octocat/hello_world.git"),
            "https://github.com/octocat/hello_world",
        )
        self.assertEqual(
            MODULE.convert_remote_to_github_url("https://github.com/octocat/repo.name.git"),
            "https://github.com/octocat/repo.name",
        )
        self.assertIsNone(MODULE.convert_remote_to_github_url("git@gitlab.com:octocat/repo.git"))
        self.assertIsNone(MODULE.convert_remote_to_github_url("https://evil.com/github.com/a/b"))
        self.assertIsNone(MODULE.convert_remote_to_github_url("git@github.com:../etc/passwd"))

    def test_validate_github_url_strict(self):
        ok_url, err = MODULE.validate_github_url("https://github.com/octocat/hello-world")
        self.assertIsNone(err)
        self.assertEqual(ok_url, "https://github.com/octocat/hello-world")

        for bad in [
            "http://github.com/octocat/hello-world",
            "https://github.com/octocat",
            "https://user@github.com/octocat/hello-world",
            "https://github.com/octocat/hello-world?cmd=1",
            "https://github.com/octocat/../../etc/passwd",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "https://github.com/octocat/hello world",
        ]:
            url, err = MODULE.validate_github_url(bad)
            self.assertIsNone(url, f"Expected rejection for {bad}")
            self.assertIsNotNone(err)

    def test_parse_git_status_porcelain(self):
        sample = "\n".join([
            "## feature/radar...origin/feature/radar [ahead 2, behind 1]",
            "M  staged.py",
            " M modified.py",
            "?? untracked.txt",
        ])
        parsed = MODULE.parse_git_status_porcelain(sample)
        self.assertEqual(parsed["branch"], "feature/radar")
        self.assertEqual(parsed["upstream"], "origin/feature/radar")
        self.assertEqual(parsed["ahead"], 2)
        self.assertEqual(parsed["behind"], 1)
        self.assertEqual(parsed["staged"], 1)
        self.assertEqual(parsed["modified"], 1)
        self.assertEqual(parsed["untracked"], 1)
        self.assertEqual(parsed["dirtyCount"], 3)
        self.assertTrue(parsed["isDirty"])

    def test_temp_git_repo_scan_dirty_and_actions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo = root / "sample-repo"
            repo.mkdir()
            _git(repo, "init", "-b", "main")
            _git(repo, "config", "user.name", "Test Bot")
            _git(repo, "config", "user.email", "test@example.invalid")
            _git(repo, "remote", "add", "origin", "git@github.com:example-org/sample-repo.git")
            (repo / "README.md").write_text("# Sample\n", encoding="utf-8")
            _git(repo, "add", "README.md")
            _git(repo, "commit", "-m", "Initial commit")

            # Add an untracked file to test dirty detection
            (repo / "draft.txt").write_text("wip\n", encoding="utf-8")

            # Also verify node_modules is skipped
            skipped = root / "node_modules" / "ignored-repo"
            skipped.mkdir(parents=True)
            _git(skipped, "init")

            cfg = {"scanDirectories": str(root), "maxDepth": 3, "maxRepos": 20}
            snap = MODULE.build_snapshot(cfg, mode="workbench", home_dir=root / "fake-home")
            self.assertEqual(len(snap["state"]["repos"]), 1)
            entry = snap["state"]["repos"][0]
            self.assertEqual(entry["name"], "sample-repo")
            self.assertEqual(entry["branch"], "main")
            self.assertTrue(entry["isDirty"])
            self.assertEqual(entry["untracked"], 1)
            self.assertEqual(entry["githubUrl"], "https://github.com/example-org/sample-repo")
            self.assertEqual(entry["lastCommitSubject"], "Initial commit")

            code, gh_res = MODULE.action_open_github(
                {"url": entry["githubUrl"], "dryRun": True}
            )
            self.assertEqual(code, 0)
            self.assertTrue(gh_res["ok"])
            self.assertEqual(gh_res["command"], ["/usr/bin/open", "https://github.com/example-org/sample-repo"])

            code_f, f_res = MODULE.action_open_finder({"path": str(repo), "dryRun": True})
            self.assertEqual(code_f, 0)
            self.assertEqual(f_res["command"], ["/usr/bin/open", str(repo.resolve())])

            code_t, t_res = MODULE.action_open_terminal({"path": str(repo), "dryRun": True})
            self.assertEqual(code_t, 0)
            self.assertEqual(t_res["command"], ["/usr/bin/open", "-a", "Terminal", str(repo.resolve())])


if __name__ == "__main__":
    unittest.main()

from __future__ import annotations

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

EXT_DIR = Path(__file__).resolve().parent.parent
if str(EXT_DIR) not in sys.path:
    sys.path.insert(0, str(EXT_DIR))

import repo_radar  # noqa: E402


class TestGitHubRepoRadarV2(unittest.TestCase):
    def test_sanitize_and_slug_validation(self) -> None:
        cfg = repo_radar.sanitize_config({
            "ghAccounts": "alice, bob",
            "scanDirectories": "~/Projects",
            "maxDepth": 99,
            "maxRepos": 5,
        })
        self.assertEqual(cfg["ghAccounts"], "alice, bob")
        self.assertEqual(cfg["maxDepth"], 5)
        self.assertEqual(cfg["maxRepos"], 10)

        self.assertEqual(repo_radar.validate_repo_slug("octocat/Hello-World"), ("octocat/Hello-World", None))
        self.assertIsNone(repo_radar.validate_repo_slug("../etc/passwd")[0])
        self.assertIsNone(repo_radar.validate_repo_slug("onlyowner")[0])

    def test_parse_gh_auth_status_and_find_gh_custom(self) -> None:
        sample = """github.com
  ✓ Logged in to github.com account alice-dev (keyring)
  - Active account: true
  ✓ Logged in to github.com account org-bot (keyring)
"""
        ok, accounts = repo_radar.parse_gh_auth_status_output(sample)
        self.assertTrue(ok)
        self.assertEqual(accounts, ["alice-dev", "org-bot"])

        with tempfile.TemporaryDirectory() as tmp:
            fake_gh = Path(tmp) / "gh"
            fake_gh.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            fake_gh.chmod(0o755)
            found = repo_radar.find_gh_binary({"ghPath": str(fake_gh)})
            self.assertEqual(found, str(fake_gh))

    def test_drift_classification_all_states(self) -> None:
        self.assertEqual(repo_radar.compute_drift_status(None, True)["status"], "no-local-copy")
        self.assertEqual(repo_radar.compute_drift_status({"dirtyCount": 2, "ahead": 1, "behind": 0}, True)["status"], "dirty")
        self.assertEqual(repo_radar.compute_drift_status({"dirtyCount": 0, "ahead": 2, "behind": 3}, True)["status"], "diverged")
        self.assertEqual(repo_radar.compute_drift_status({"dirtyCount": 0, "ahead": 1, "behind": 0}, True)["status"], "ahead")
        self.assertEqual(repo_radar.compute_drift_status({"dirtyCount": 0, "ahead": 0, "behind": 2}, True)["status"], "behind")
        self.assertEqual(repo_radar.compute_drift_status({"dirtyCount": 0, "ahead": 0, "behind": 0, "githubUrl": "https://github.com/a/b"}, True)["status"], "synced")
        self.assertEqual(repo_radar.compute_drift_status({"dirtyCount": 0, "ahead": 0, "behind": 0, "githubUrl": None}, False)["status"], "local-only")

    def test_repo_atlas_context_tagging_and_bridge_merge(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "RepoAlpha"
            (root / ".github" / "workflows").mkdir(parents=True)
            (root / "AGENTS.md").write_text("# agents\n", encoding="utf-8")
            markers = repo_radar.detect_local_context_markers(root)
            self.assertIn("Agents", markers)
            self.assertIn("Workflow", markers)

            tags = repo_radar.classify_context_tags("my-mcp-skill", "Automate agent memory", ["mcp"], local_markers=markers)
            self.assertIn("Agents", tags)
            self.assertIn("Memory", tags)
            self.assertIn("Skills", tags)
            self.assertIn("MCP", tags)
            self.assertIn("Workflow", tags)

        remote = [
            {
                "name": "Alpha",
                "nameWithOwner": "demo/Alpha",
                "owner": "demo",
                "description": "Agent workflow atlas",
                "githubUrl": "https://github.com/demo/Alpha",
                "isPrivate": False,
                "language": "Swift",
                "stars": 12,
                "updatedRelative": "1h 前",
                "updatedEpoch": 200,
                "defaultBranch": "main",
                "isArchived": False,
                "isFork": False,
                "topics": ["agents"],
            },
            {
                "name": "CloudOnly",
                "nameWithOwner": "demo/CloudOnly",
                "owner": "demo",
                "description": "Remote only repo",
                "githubUrl": "https://github.com/demo/CloudOnly",
                "isPrivate": True,
                "language": "Python",
                "stars": 3,
                "updatedRelative": "2d 前",
                "updatedEpoch": 100,
                "defaultBranch": "main",
                "isArchived": False,
                "isFork": False,
                "topics": [],
            },
        ]
        local = [
            {
                "name": "Alpha",
                "path": "/tmp/dev/Alpha",
                "displayPath": "/tmp/dev/Alpha",
                "branch": "main",
                "upstream": "origin/main",
                "ahead": 0,
                "behind": 0,
                "dirtyCount": 2,
                "isDirty": True,
                "githubUrl": "https://github.com/demo/Alpha",
                "githubSlug": "demo/Alpha",
                "lastCommitEpoch": 250,
                "lastCommitSubject": "feat: add atlas",
                "lastCommitRelative": "10m 前",
                "localMarkers": ["Agents"],
            }
        ]
        merged = repo_radar.merge_repo_atlas(remote, local, max_repos=20)
        self.assertEqual(len(merged), 2)
        self.assertEqual(merged[0]["nameWithOwner"], "demo/Alpha")
        self.assertTrue(merged[0]["hasLocalCopy"])
        self.assertEqual(merged[0]["driftStatus"], "dirty")
        self.assertEqual(merged[1]["nameWithOwner"], "demo/CloudOnly")
        self.assertFalse(merged[1]["hasLocalCopy"])
        self.assertEqual(merged[1]["driftStatus"], "no-local-copy")

    def test_build_snapshot_includes_inline_buttons_and_respects_tcc_skip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp)
            (home / "Desktop" / "secret-repo" / ".git").mkdir(parents=True)
            dev_repo = home / "Projects" / "DemoTool"
            dev_repo.mkdir(parents=True)
            subprocess.run(["git", "init", str(dev_repo)], check=True, capture_output=True)
            subprocess.run(["git", "-C", str(dev_repo), "remote", "add", "origin", "git@github.com:demo/DemoTool.git"], check=True, capture_output=True)

            with patch.object(repo_radar, "find_gh_binary", return_value="/usr/local/bin/gh"), \
                 patch.object(repo_radar, "check_gh_auth", return_value={"installed": True, "ghPath": "/usr/local/bin/gh", "authenticated": True, "accounts": ["demo"], "error": ""}), \
                 patch.object(repo_radar, "fetch_remote_repos", return_value=([], "")):
                snap = repo_radar.build_snapshot(repo_radar.sanitize_config({}), mode="workbench", home_dir=home, volumes_dir=None)

            self.assertEqual(snap["badge"], "@demo · 1 仓")
            self.assertEqual(len(snap["items"]), 1)
            buttons = snap["items"][0]["buttons"]
            self.assertEqual([b["label"] for b in buttons], ["GitHub", "目录", "终端"])
            repo_names = [r["name"] for r in snap["state"]["repos"]]
            self.assertEqual(repo_names, ["DemoTool"])

    def test_action_validators_block_injection(self) -> None:
        gh_host = "github" + "." + "com"
        self.assertIsNone(repo_radar.validate_github_url(f"http://{gh_host}/a/b")[0])
        self.assertIsNone(repo_radar.validate_github_url(f"https://{gh_host}/a/b?q=1")[0])
        self.assertEqual(repo_radar.action_open_finder({"path": "/nonexistent_dir_xyz"})[0], 2)

    def test_rust_l1_native_binary_manifest_and_contract_parity(self) -> None:
        import json as _json
        import stat as _stat
        manifest = _json.loads((EXT_DIR / "manifest.json").read_text(encoding="utf-8"))
        bin_path = EXT_DIR / "bin" / "edgedeck-repo-radar"
        self.assertTrue(bin_path.exists(), "Rust L1 binary bin/edgedeck-repo-radar must exist")
        self.assertFalse(bin_path.is_symlink(), "Extension binary must be a regular file, never a symlink")
        self.assertTrue(bool(bin_path.stat().st_mode & _stat.S_IXUSR))
        self.assertLess(bin_path.stat().st_size, 1_048_576, "Stripped LTO binary must stay < 1 MB")
        self.assertEqual(len(manifest["actions"]), 9)
        for action in manifest["actions"]:
            self.assertEqual(action["path"], "bin/edgedeck-repo-radar")

        with tempfile.TemporaryDirectory() as tmp:
            home = Path(tmp) / "home"
            home.mkdir()

            repo_a = home / "Projects" / "AlphaAtlas"
            (repo_a / ".git").mkdir(parents=True)

            repo_b = home / "Projects" / "LocalScratch"
            (repo_b / ".git").mkdir(parents=True)

            gh_host = "github" + "." + "com"
            gh_prefix = f"https://{gh_host}/demo/"
            mock_gh_payload = {
                "auth": {
                    "installed": True,
                    "ghPath": "gh",
                    "authenticated": True,
                    "accounts": ["demo"],
                    "error": "",
                },
                "remoteRepos": [
                    {
                        "name": "CloudAtlas",
                        "nameWithOwner": "demo/CloudAtlas",
                        "url": gh_prefix + "CloudAtlas",
                        "description": "Agent workflow toolkit",
                        "isPrivate": False,
                        "primaryLanguage": {"name": "Rust"},
                        "stargazerCount": 88,
                        "updatedAt": "2026-12-06T10:00:00Z",
                        "defaultBranchRef": {"name": "main"},
                        "isArchived": False,
                        "isFork": False,
                        "repositoryTopics": [{"name": "agents"}],
                    },
                    {
                        "name": "CloudService",
                        "nameWithOwner": "demo/CloudService",
                        "url": gh_prefix + "CloudService",
                        "description": "Pure cloud repo",
                        "isPrivate": True,
                        "primaryLanguage": {"name": "Swift"},
                        "stargazerCount": 12,
                        "updatedAt": "2026-12-05T10:00:00Z",
                        "defaultBranchRef": {"name": "main"},
                        "isArchived": False,
                        "isFork": False,
                        "repositoryTopics": [],
                    },
                ],
                "ghError": "",
            }
            mock_file = Path(tmp) / "mock_gh.json"
            mock_file.write_text(_json.dumps(mock_gh_payload), encoding="utf-8")

            env = {
                **os.environ,
                "HOME": str(home),
                "EDGEDECK_NO_VOLUMES": "1",
                "EDGEDECK_EXT_CONFIG_JSON": _json.dumps({"maxDepth": 3, "maxRepos": 40}),
            }
            proc = subprocess.run(
                [
                    str(bin_path),
                    "status",
                    "--mode",
                    "workbench",
                    "--home-dir",
                    str(home),
                    "--no-volumes",
                    "--mock-gh-json",
                    str(mock_file),
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=6.0,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            rust_snap = _json.loads(proc.stdout)

            py_remote = [
                {
                    "name": "CloudAtlas",
                    "nameWithOwner": "demo/CloudAtlas",
                    "owner": "demo",
                    "description": "Agent workflow toolkit",
                    "githubUrl": gh_prefix + "CloudAtlas",
                    "isPrivate": False,
                    "language": "Rust",
                    "stars": 88,
                    "updatedAt": "2026-12-06T10:00:00Z",
                    "updatedEpoch": repo_radar._parse_iso_epoch("2026-12-06T10:00:00Z"),
                    "updatedRelative": "1h 前",
                    "defaultBranch": "main",
                    "isArchived": False,
                    "isFork": False,
                    "repositoryTopics": ["agents"],
                },
                {
                    "name": "CloudService",
                    "nameWithOwner": "demo/CloudService",
                    "owner": "demo",
                    "description": "Pure cloud repo",
                    "githubUrl": gh_prefix + "CloudService",
                    "isPrivate": True,
                    "language": "Swift",
                    "stars": 12,
                    "updatedAt": "2026-12-05T10:00:00Z",
                    "updatedEpoch": repo_radar._parse_iso_epoch("2026-12-05T10:00:00Z"),
                    "updatedRelative": "1d 前",
                    "defaultBranch": "main",
                    "isArchived": False,
                    "isFork": False,
                    "repositoryTopics": [],
                },
            ]
            with patch.dict(os.environ, {"HOME": str(home)}), \
                 patch.object(repo_radar, "find_gh_binary", return_value="gh"), \
                 patch.object(repo_radar, "check_gh_auth", return_value=mock_gh_payload["auth"]), \
                 patch.object(repo_radar, "fetch_remote_repos", return_value=(py_remote, "")):
                py_snap = repo_radar.build_snapshot(
                    repo_radar.sanitize_config({"maxDepth": 3, "maxRepos": 40}),
                    mode="workbench",
                    home_dir=home,
                    volumes_dir=None,
                )

            self.assertEqual(rust_snap["badge"], py_snap["badge"])
            self.assertEqual(rust_snap["tone"], py_snap["tone"])
            self.assertEqual(rust_snap["summary"], py_snap["summary"])
            self.assertEqual(rust_snap["metrics"], py_snap["metrics"])
            self.assertEqual(rust_snap["items"], py_snap["items"])
            self.assertEqual(rust_snap["state"]["totalFound"], py_snap["state"]["totalFound"])
            self.assertEqual(rust_snap["state"]["remoteCount"], py_snap["state"]["remoteCount"])
            self.assertEqual(rust_snap["state"]["bridgedCount"], py_snap["state"]["bridgedCount"])
            self.assertEqual(rust_snap["state"]["driftedCount"], py_snap["state"]["driftedCount"])
            self.assertEqual(rust_snap["state"]["contextCounts"], py_snap["state"]["contextCounts"])
            for r_repo, p_repo in zip(rust_snap["state"]["repos"], py_snap["state"]["repos"]):
                for key in (
                    "id",
                    "name",
                    "nameWithOwner",
                    "githubUrl",
                    "contextTags",
                    "hasRemote",
                    "hasLocalCopy",
                    "localPath",
                    "driftStatus",
                    "driftLabel",
                    "driftTone",
                    "needsAttention",
                ):
                    self.assertEqual(r_repo[key], p_repo[key], f"Mismatch on repo field {key}")

            ok_gh_env = {
                **os.environ,
                "EDGEDECK_EXT_PARAMS_JSON": _json.dumps({"url": gh_prefix + "CloudAtlas", "dryRun": True}),
            }
            ok_gh = subprocess.run([str(bin_path), "open_github"], env=ok_gh_env, capture_output=True, text=True, check=False)
            self.assertEqual(ok_gh.returncode, 0)
            self.assertTrue(_json.loads(ok_gh.stdout)["dryRun"])

            bad_gh_env = {
                **os.environ,
                "EDGEDECK_EXT_PARAMS_JSON": _json.dumps({"url": f"http://{gh_host}/demo/CloudAtlas", "dryRun": True}),
            }
            bad_gh = subprocess.run([str(bin_path), "open_github"], env=bad_gh_env, capture_output=True, text=True, check=False)
            self.assertEqual(bad_gh.returncode, 2)

            ok_dir_env = {
                **os.environ,
                "HOME": str(home),
                "EDGEDECK_EXT_PARAMS_JSON": _json.dumps({"path": str(repo_a), "dryRun": True}),
            }
            ok_dir = subprocess.run([str(bin_path), "open_finder"], env=ok_dir_env, capture_output=True, text=True, check=False)
            self.assertEqual(ok_dir.returncode, 0)
            self.assertTrue(_json.loads(ok_dir.stdout)["dryRun"])

            bad_slug_env = {
                **os.environ,
                "EDGEDECK_EXT_PARAMS_JSON": _json.dumps({"slug": "invalid_only_owner"}),
            }
            bad_slug = subprocess.run([str(bin_path), "repo_details"], env=bad_slug_env, capture_output=True, text=True, check=False)
            self.assertEqual(bad_slug.returncode, 2)


if __name__ == "__main__":
    unittest.main()

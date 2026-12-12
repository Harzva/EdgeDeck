"""Offline GitHub Releases tests. A write may succeed even if its response is lost."""
import hashlib
import sys
import unittest
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import publish_release as p

TAG = "v0.9.5"
COMMIT = "a" * 40
REF = {"type": "commit", "sha": COMMIT}
FILES = {"EdgeDeck-0.9.5.zip": b"zip", "EdgeDeck-0.9.5.dmg": b"dmg",
         "SHA256SUMS.txt": b"sums", "appcast.xml": b"feed"}


class GitHub:
    def __init__(self):
        self.ref = self.release = None
        self.assets = {}
        self.writes = []

    def __call__(self, method, path, data=None):
        url = urlsplit(path)
        route = url.path
        if method == "GET":
            if route == "/git/ref/tags/" + TAG:
                if not self.ref:
                    raise p.APIError(404)
                return {"object": self.ref}
            if route == "/git/tags/" + "b" * 40:
                return {"object": REF}
            if route == "/releases":
                return [self.release.copy()] if self.release else []
            if route == "/releases/1":
                return self.release.copy()
            if route == "/releases/1/assets":
                return list(self.assets.values())
        self.writes.append((method, path))
        if method == "POST" and route == "/releases":
            if self.release or data["draft"] is not True:
                raise AssertionError("Expected a single draft")
            self.release = {"id": 1, **data}
            return self.release.copy()
        if method == "POST" and route == "/releases/1/assets":
            name = parse_qs(url.query)["name"][0]
            if name in self.assets:
                raise AssertionError("Duplicate upload")
            self.assets[name] = {"id": len(self.assets) + 1, "name": name, "state": "uploaded",
                                 "size": len(data), "digest": "sha256:" + hashlib.sha256(data).hexdigest()}
            return self.assets[name].copy()
        if method == "DELETE" and route == "/releases/assets/99":
            del self.assets["appcast.xml"]
            return None
        if method == "PATCH" and route == "/releases/1":
            if set(self.assets) != set(FILES) or data["draft"] is not False:
                raise AssertionError("Premature publication")
            self.release.update(data)
            self.ref = REF
            return self.release.copy()
        raise AssertionError((method, path))


class PublishTests(unittest.TestCase):
    def setUp(self):
        self.api = GitHub()
        patcher = mock.patch.object(p.time, "sleep")
        self.sleep = patcher.start()
        self.addCleanup(patcher.stop)

    def publish(self, api=None, **kwargs):
        p.publish(api or self.api, TAG, COMMIT, False, FILES, **kwargs)

    def draft(self):
        self.api.release = {"id": 1, "tag_name": TAG, "target_commitish": COMMIT,
                            "draft": True, "prerelease": False}

    def test_create_500_before_write(self):
        def api(method, path, data=None):
            if method == "POST" and path == "/releases" and not self.sleep.called:
                raise p.APIError(500)
            return self.api(method, path, data)

        self.publish(api)
        self.assertTrue(self.sleep.called)
        self.assertFalse(self.api.release["draft"])

    def test_lost_response_after_each_write_and_rerun(self):
        for suffix, error in [("/releases", p.APIError(500)), (".dmg", p.APIError(502)),
                              ("/releases/1", TimeoutError())]:
            def api(method, path, data=None):
                result = self.api(method, path, data)
                if method in ("POST", "PATCH") and path.endswith(suffix):
                    raise error
                return result

            with self.subTest(suffix=suffix):
                self.api = GitHub()
                self.sleep.reset_mock()
                self.publish(api)
                self.assertTrue(self.sleep.called)
                self.assertFalse(self.api.release["draft"])
                self.assertEqual(list(self.api.assets), list(FILES))
                self.assertEqual(len(self.api.writes), 6)
                self.publish()
                self.assertEqual(len(self.api.writes), 6)

    def test_resume_partial_draft_with_empty_starter_and_annotated_tag(self):
        self.draft()
        self.api.ref = {"type": "tag", "sha": "b" * 40}
        name = next(iter(FILES))
        self.api("POST", "/releases/1/assets?name=" + name, FILES[name])
        self.api.assets["appcast.xml"] = {"id": 99, "name": "appcast.xml",
                                          "state": "starter", "size": 0, "digest": None}
        self.publish(require_tag=True)
        self.assertIn(("DELETE", "/releases/assets/99"), self.api.writes)
        self.assertFalse(self.api.release["draft"])
        self.assertEqual(self.api.assets["appcast.xml"]["state"], "uploaded")

    def test_digest_conflict_keeps_original(self):
        self.draft()
        name = next(iter(FILES))
        self.api("POST", "/releases/1/assets?name=" + name, b"bad")
        self.api.writes.clear()
        with self.assertRaises(RuntimeError):
            self.publish()
        self.assertEqual(self.api.writes, [])

    def test_moved_or_deleted_tag(self):
        for ref in ({"type": "commit", "sha": "c" * 40}, None):
            with self.subTest(ref=ref), self.assertRaises(RuntimeError):
                self.api.ref = ref
                self.publish(require_tag=True)
        self.assertEqual(self.api.writes, [])

    def test_wrong_draft_target(self):
        self.draft()
        self.api.release["target_commitish"] = "c" * 40
        with self.assertRaises(RuntimeError):
            self.publish()
        self.assertEqual(self.api.writes, [])

    def test_incomplete_readback_is_reconciled_before_publishing(self):
        def api(method, path, data=None):
            result = self.api(method, path, data)
            if (method == "GET" and "/assets?" in path and len(result) == 4
                    and not self.sleep.called):
                return result[:-1]
            return result

        self.publish(api)
        self.sleep.assert_called_once()
        self.assertEqual(len(self.api.writes), 6)
        self.assertFalse(self.api.release["draft"])

    def test_tag_changed_during_upload_leaves_draft_private(self):
        def api(method, path, data=None):
            result = self.api(method, path, data)
            if method == "POST" and path.endswith("appcast.xml"):
                self.api.ref = {"type": "commit", "sha": "f" * 40}
            return result

        with self.assertRaises(RuntimeError):
            self.publish(api)
        self.assertTrue(self.api.release["draft"])
        self.assertNotIn(("PATCH", "/releases/1"), self.api.writes)
        self.sleep.assert_not_called()

    def test_rate_limit_exceeding_budget_does_not_spin(self):
        api = mock.Mock(side_effect=p.APIError(429, headers={"Retry-After": "600"}))
        with self.assertRaises(RuntimeError):
            self.publish(api)
        api.assert_called_once()
        self.sleep.assert_not_called()

    def test_missing_digest_does_not_trigger_clobber(self):
        self.draft()
        name = "appcast.xml"
        self.api("POST", "/releases/1/assets?name=" + name, FILES[name])
        self.api.assets[name].pop("digest")
        self.api.writes.clear()
        with self.assertRaises(RuntimeError):
            self.publish()
        self.assertFalse(self.api.writes)

    def test_prerelease_channel_is_preserved(self):
        p.publish(self.api, TAG, COMMIT, True, FILES)
        self.assertTrue(self.api.release["prerelease"])
        self.api.writes.clear()
        with self.assertRaises(RuntimeError):
            self.publish()
        self.assertEqual(self.api.writes, [])

    def test_failed_lookup_never_creates_release(self):
        for code in (403, 500):
            def api(method, path, data=None):
                if method == "GET" and path.startswith("/releases"):
                    raise p.APIError(code)
                return self.api(method, path, data)

            self.sleep.reset_mock()
            with self.subTest(code=code), self.assertRaises(RuntimeError):
                self.publish(api)
            self.assertEqual(self.api.writes, [])
            self.assertEqual(self.sleep.called, code == 500)
            self.assertEqual(self.sleep.call_count, 4 if code == 500 else 0)


if __name__ == "__main__":
    unittest.main()

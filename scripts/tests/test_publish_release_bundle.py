"""Exercise the build/publish boundary without credentials or GitHub access."""
import base64
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import publish_release as p


class BundleTests(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.folder = Path(root.name)
        self.inputs = (self.folder, "example/EdgeDeck", "0.9.5", 35)
        signature = base64.b64encode(bytes(64)).decode()
        self.feed = f"""<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel><item>
            <sparkle:version>35</sparkle:version>
            <sparkle:shortVersionString>0.9.5</sparkle:shortVersionString>
            <enclosure length="3" sparkle:edSignature="{signature}"
              url="https://github.com/example/EdgeDeck/releases/download/v0.9.5/EdgeDeck-0.9.5.zip"/>
          </item></channel></rss>"""
        (self.folder / "appcast.xml").write_text(self.feed)
        (self.folder / "EdgeDeck-0.9.5.zip").write_bytes(b"zip")
        (self.folder / "EdgeDeck-0.9.5.dmg").write_bytes(b"dmg")

    def test_recover_exact_files_and_reject_replaced_bundle(self):
        (self.folder / "unrelated").write_text("never upload")
        prepared = p.bundle(*self.inputs, prepare=True)
        digest = p.sha(prepared["SHA256SUMS.txt"])
        self.assertEqual(list(prepared), ["EdgeDeck-0.9.5.zip", "EdgeDeck-0.9.5.dmg",
                                          "SHA256SUMS.txt", "appcast.xml"])
        self.assertEqual(p.bundle(*self.inputs, expected_sha=digest), prepared)
        (self.folder / "EdgeDeck-0.9.5.dmg").write_bytes(b"new")
        with self.assertRaises(RuntimeError):
            p.bundle(*self.inputs, expected_sha=digest)
        # Even a self-consistent replacement must not pass the original build pin.
        p.bundle(*self.inputs, prepare=True)
        with self.assertRaises(RuntimeError):
            p.bundle(*self.inputs, expected_sha=digest)

    def test_bad_feed_cannot_create_manifest(self):
        for field in ["sparkle:edSignature", "/v0.9.5/", "35", "length"]:
            with self.subTest(field=field), self.assertRaises(RuntimeError):
                (self.folder / "appcast.xml").write_text(self.feed.replace(field, "invalid"))
                p.bundle(*self.inputs, prepare=True)
        self.assertFalse((self.folder / "SHA256SUMS.txt").exists())

    def test_missing_or_changed_manifest_never_recreated_during_recovery(self):
        data = p.bundle(*self.inputs, prepare=True)
        digest = p.sha(data["SHA256SUMS.txt"])
        manifest = self.folder / "SHA256SUMS.txt"
        manifest.write_text("wrong")
        with self.assertRaises(RuntimeError):
            p.bundle(*self.inputs, expected_sha=digest)
        self.assertEqual(manifest.read_text(), "wrong")
        manifest.unlink()
        with self.assertRaises(FileNotFoundError):
            p.bundle(*self.inputs, expected_sha=digest)
        self.assertFalse(manifest.exists())


class TransportTests(unittest.TestCase):
    def test_rate_limits_and_permanent_errors(self):
        self.assertEqual(p.APIError(429, headers={"Retry-After": "30"}).retry_delay(), 30)
        with patch.object(p.time, "time", return_value=100):
            headers = {"X-RateLimit-Remaining": "0", "X-RateLimit-Reset": "120"}
            self.assertGreaterEqual(p.APIError(403, headers=headers).retry_delay(), 20)
        for status in (401, 403, 404, 422):
            with self.subTest(status=status), self.assertRaises(p.APIError):
                p.APIError(status).retry_delay()

    @patch("publish_release.http.client.HTTPSConnection")
    def test_upload_binary_and_redact_error_body(self, connect):
        api = p.github("example/EdgeDeck", "dummy")
        response = connect.return_value.getresponse.return_value
        response.status = 201
        response.read.return_value = b'{"id":1}'
        path = "/releases/1/assets?name=release.zip"
        self.assertEqual(api("POST", path, b"zip"), {"id": 1})
        self.assertEqual(connect.call_args.args[0], "uploads.github.com")
        req = connect.return_value.request.call_args
        self.assertEqual(req.args[1], "/repos/example/EdgeDeck" + path)
        self.assertEqual(req.kwargs["body"], b"zip")
        response.status = 500
        response.read.return_value = b"private diagnostic"
        response.getheader.return_value = "req-id"
        with self.assertRaises(p.APIError) as caught:
            api("POST", "/releases", {"draft": True})
        self.assertEqual(connect.call_args.args[0], "api.github.com")
        self.assertIn("req-id", str(caught.exception))
        self.assertNotIn("private", str(caught.exception))
        self.assertNotIn("dummy", str(caught.exception))

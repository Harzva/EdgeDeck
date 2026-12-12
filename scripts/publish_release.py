#!/usr/bin/env python3
"""Prepare or resume the signed EdgeDeck release from a single Actions build."""

import argparse
import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import random
import re
import socket
import ssl
import sys
import time
from urllib.parse import quote
import xml.etree.ElementTree as ET


SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
ATTEMPTS = 5


def sha(data):
    return hashlib.sha256(data).hexdigest()


def bundle(directory, repo, version, build, *, prepare=False, expected_sha=None):
    """Only the build job generates the manifest. Publish checks its pinned hash."""
    archive = f"EdgeDeck-{version}.zip"
    dmg = f"EdgeDeck-{version}.dmg"
    files = {}
    for name in (archive, dmg, "appcast.xml"):
        path = directory / name
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise RuntimeError(f"Missing or invalid {name}")
        files[name] = path.read_bytes()

    sums = "".join(f"{sha(data)}  {name}\n" for name, data in files.items()).encode()
    manifest = directory / "SHA256SUMS.txt"
    if manifest.is_symlink() or (not prepare and (
            sha(sums) != expected_sha or manifest.read_bytes() != sums)):
        raise RuntimeError("Release files do not match the build's SHA256SUMS.txt")

    items = ET.fromstring(files["appcast.xml"]).findall("./channel/item")
    if len(items) != 1 or len(items[0].findall("enclosure")) != 1:
        raise RuntimeError("Expected a single Sparkle update and enclosure")
    item = items[0]
    enc = item.find("enclosure")
    url = f"https://github.com/{repo}/releases/download/v{version}/{archive}"
    if (item.findtext(SPARKLE + "version") != str(build)
            or item.findtext(SPARKLE + "shortVersionString") != version
            or enc.get("url") != url or enc.get("length") != str(len(files[archive]))
            or len(base64.b64decode(enc.get(SPARKLE + "edSignature", ""), validate=True)) != 64):
        raise RuntimeError("Invalid Sparkle version, download URL, length or signature field")
    if prepare:
        manifest.write_bytes(sums)
    # The update feed must never point at an archive still being uploaded.
    return {archive: files[archive], dmg: files[dmg], manifest.name: sums,
            "appcast.xml": files["appcast.xml"]}


class APIError(RuntimeError):
    def __init__(self, status, context="", headers=None, duplicate=False):
        super().__init__(f"{context} HTTP {status}".strip())
        self.status = status
        self.headers = headers or {}
        self.duplicate = duplicate

    def retry_delay(self):
        retry = self.headers.get("Retry-After", "")
        if retry.isdigit() and self.status in (403, 429, 503):
            return int(retry)
        if self.status in (403, 429) and self.headers.get("X-RateLimit-Remaining") == "0":
            reset = self.headers.get("X-RateLimit-Reset", "")
            return max(1, int(reset) - int(time.time()) + 1) if reset.isdigit() else 60
        if self.status == 429:
            return 60
        if self.status == 408 or 500 <= self.status < 600 or self.duplicate:
            return 0
        raise self


class PendingRelease(RuntimeError):
    """A successful write is not yet reflected in a subsequent read."""


def github(repo, token):
    if not token:
        raise RuntimeError("Missing GH_TOKEN")

    def request(method, path, data=None):
        # Keep credentials on the two GitHub hosts. Never follow redirects.
        upload = isinstance(data, bytes)
        host = "uploads.github.com" if upload else "api.github.com"
        conn = http.client.HTTPSConnection(host, timeout=180 if upload else 30)
        headers = {"User-Agent": "EdgeDeck-release", "Accept": "application/vnd.github+json",
                   "Authorization": f"Bearer {token}"}
        if data is not None:
            if upload:
                headers["Content-Type"] = "application/octet-stream"
            else:
                headers["Content-Type"] = "application/json"
                data = json.dumps(data).encode()
        try:
            conn.request(method, f"/repos/{repo}{path}", body=data, headers=headers)
            response = conn.getresponse()
            raw = response.read()
            if not 200 <= response.status < 300:
                request_id = response.getheader("X-GitHub-Request-Id", "-")
                raise APIError(response.status, f"{method} {path} (request {request_id})",
                               response.headers, response.status == 422 and b"already_exists" in raw)
            if response.status == 204:
                return None
            try:
                return json.loads(raw)
            except (ValueError, UnicodeError) as error:
                raise PendingRelease(f"Invalid JSON after {method} {path}") from error
        finally:
            conn.close()
    return request


def pages(api, path):
    page = 1
    while True:
        entries = api("GET", f"{path}?per_page=100&page={page}")
        if not isinstance(entries, list):
            raise RuntimeError(f"Unexpected response listing {path}")
        yield from entries
        if len(entries) < 100:
            return
        page += 1


def check_tag(api, tag, commit, required):
    try:
        obj = api("GET", f"/git/ref/tags/{tag}")["object"]
    except APIError as error:
        if error.status == 404 and not required:
            return False
        raise
    while obj["type"] == "tag":  # annotated tags point to tag objects
        obj = api("GET", "/git/tags/" + obj["sha"])["object"]
    if obj["type"] != "commit" or obj["sha"] != commit:
        raise RuntimeError(f"{tag} does not point to the tested commit {commit}")
    return True


def check_release(release, tag, commit, prerelease, tagged):
    if release["tag_name"] != tag or release["prerelease"] != prerelease:
        raise RuntimeError(f"Release tag or prerelease flag conflicts with {tag}")
    if not tagged and (not release["draft"] or release["target_commitish"] != commit):
        raise RuntimeError(f"Cannot establish the target commit of {tag}")


def pending_assets(api, path, files):
    """Inspect every existing asset before making any changes."""
    pending = dict.fromkeys(files)
    seen = set()
    for asset in pages(api, path + "/assets"):
        name = asset["name"]
        if name not in files:
            continue
        if name in seen:
            raise RuntimeError(f"Multiple assets named {name}")
        seen.add(name)
        if asset["state"] == "starter" and asset["size"] == 0:
            pending[name] = asset["id"]
        elif (asset["state"] == "uploaded" and asset["size"] == len(files[name])
              and asset.get("digest") == "sha256:" + sha(files[name])):
            del pending[name]
        else:
            raise RuntimeError(f"Refusing to overwrite conflicting or unverified asset {name}")
    return pending


def reconcile(api, tag, commit, prerelease, files, require_tag):
    tagged = check_tag(api, tag, commit, require_tag)
    # GET /releases/tags/{tag} can miss drafts left behind by a lost response.
    matches = [r for r in pages(api, "/releases") if r["tag_name"] == tag]
    if len(matches) > 1:
        raise RuntimeError(f"Multiple releases for {tag}; resolve the drafts manually")
    if matches:
        release = matches[0]
    else:
        print(f"Creating draft for {tag} at {commit}", flush=True)
        release = api("POST", "/releases", {
            "tag_name": tag, "target_commitish": commit, "name": "EdgeDeck " + tag,
            "draft": True, "prerelease": prerelease, "generate_release_notes": True,
        })
    check_release(release, tag, commit, prerelease, tagged)
    path = f"/releases/{release['id']}"
    pending = pending_assets(api, path, files)
    for name, placeholder in pending.items():
        if placeholder is not None:  # GitHub can leave an empty starter on 502
            api("DELETE", f"/releases/assets/{placeholder}")
        print(f"Uploading {name}", flush=True)
        api("POST", f"{path}/assets?name={quote(name)}", files[name])

    if pending and pending_assets(api, path, files):
        raise PendingRelease(f"Asset verification incomplete for {tag}")
    if release["draft"]:
        # Re-read before making the draft public. Its target may have changed.
        current = api("GET", path)
        tagged = check_tag(api, tag, commit, tagged or require_tag)
        check_release(current, tag, commit, prerelease, tagged)
        if current["draft"]:
            api("PATCH", path, {"draft": False, "prerelease": prerelease,
                                "target_commitish": commit})
        final = api("GET", path)
        check_tag(api, tag, commit, True)
        check_release(final, tag, commit, prerelease, True)
        if final["draft"] or pending_assets(api, path, files):
            raise PendingRelease(f"Published state not confirmed for {tag}")
    print(f"Verified {tag} at {commit} with {len(files)} matching assets.")


def publish(api, tag, commit, prerelease, files, require_tag=False):
    # Retry the reconciliation, never blindly replay an ambiguous POST/PATCH.
    for attempt in range(1, ATTEMPTS + 1):
        try:
            return reconcile(api, tag, commit, prerelease, files, require_tag)
        except (APIError, PendingRelease, TimeoutError, ConnectionError, socket.gaierror, ssl.SSLEOFError,
                http.client.IncompleteRead, http.client.BadStatusLine) as error:
            minimum = error.retry_delay() if isinstance(error, APIError) else 0
            if attempt == ATTEMPTS or minimum > 120:
                raise RuntimeError(f"{tag}: stopping after attempt {attempt} ({error}); "
                                   "re-run the failed publish job when GitHub is available") from error
            delay = max(minimum, 2 ** attempt) + random.random()
            print(f"{tag} attempt {attempt}/{ATTEMPTS}: {type(error).__name__} {error}; "
                  f"checking GitHub again in {delay:.1f}s", file=sys.stderr, flush=True)
            time.sleep(delay)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("prepare", "publish"))
    args = parser.parse_args()
    manifest = json.loads(Path("packaging/release-version.json").read_text())
    version, build = manifest["version"], manifest["build"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.-]+)?", version):
        raise RuntimeError("Invalid release version")
    repo = os.environ["GITHUB_REPOSITORY"]
    files = bundle(Path("dist"), repo, version, build, prepare=args.mode == "prepare",
                   expected_sha=os.environ.get("EXPECTED_SUMS_SHA256"))
    if args.mode == "prepare":
        sums = files["SHA256SUMS.txt"]
        print(sums.decode(), end="")
        if "GITHUB_OUTPUT" in os.environ:
            with open(os.environ["GITHUB_OUTPUT"], "a") as output:
                print(f"sums_sha256={sha(sums)}", file=output)
        return

    commit = os.environ["RELEASE_COMMIT"]
    channel = os.environ["RELEASE_PRERELEASE"]
    if not re.fullmatch("[0-9a-f]{40}", commit) or channel not in ("true", "false"):
        raise RuntimeError("Invalid build commit or prerelease flag")
    if "-" in version and channel != "true":
        raise RuntimeError("A prerelease cannot be published as stable")
    tag_required = os.environ.get("GITHUB_EVENT_NAME") == "push" or os.environ.get("GITHUB_REF_TYPE") == "tag"
    publish(github(repo, os.environ["GH_TOKEN"]), "v" + version, commit,
            channel == "true", files, require_tag=tag_required)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, KeyError, ET.ParseError) as error:
        sys.exit(f"EdgeDeck release failed: {error}")

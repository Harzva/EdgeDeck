#!/usr/bin/env python3
"""Pin AI-agent deliverables to the EdgeDeck dock store (stdlib only)."""
import argparse, json, os, re, shlex, stat, sys, tempfile, uuid
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlparse

SKILL_DIR = Path(__file__).resolve().parent.parent
KINDS = {"web": "webURL", "html": "localHTML", "app": "application", "cli": "cliAgent",
         "file": "fileLink", "folder": "folderLink", "text": "textSnippet"}
GROUPS = {"webURL": "web", "localHTML": "web", "application": "app", "cliAgent": "cli",
          "fileLink": "file", "folderLink": "file", "textSnippet": "snippet"}
LINK_KINDS = ("fileLink", "folderLink")
AGENT_ENV = [("ANTIGRAVITY_AGENT", "antigravity"), ("CODEX_HOME", "codex"),
             ("CLAUDECODE", "claude-code"), ("CLAUDE_CODE_ENTRYPOINT", "claude-code"),
             ("KIMI_SESSION_ID", "kimi-code"), ("GEMINI_CLI", "gemini")]
SESSION_ENV = ["EDGEDECK_SESSION_ID", "CODEX_SESSION_ID", "CLAUDE_SESSION_ID", "AGY_CONVERSATION_ID"]
SKILL_HOMES = [("agents", ".agents/skills"), ("gemini", ".gemini/config/skills"),
               ("codex", ".codex/skills"), ("claude", ".claude/skills")]


def now_iso():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def default_store():
    return Path.home() / "Library/Application Support/EdgeDeck"


def classify(target):
    if re.match(r"^https?://", target, re.I):
        return "webURL"
    p = Path(target).expanduser()
    if p.is_dir():
        return "application" if p.suffix == ".app" else "folderLink"
    if p.is_file():
        if p.suffix.lower() in (".html", ".htm"):
            return "localHTML"
        return "cliAgent" if os.access(p, os.X_OK) and not p.suffix else "fileLink"
    return "textSnippet"


def canonical(kind, target):
    if kind == "textSnippet":
        return target
    if kind == "webURL":
        u = urlparse(target.strip())
        return u._replace(netloc=u.netloc.lower(), fragment="").geturl()
    return str(Path(target).expanduser().resolve())


def detect_project():
    cwd = Path.cwd()
    for d in [cwd, *cwd.parents]:
        if (d / ".git").exists():
            return d
    return cwd


def load(store):
    f = store / "pinned-workbenches.json"
    return json.loads(f.read_text("utf-8")) if f.exists() else []


def save(store, items):
    store.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=store, prefix=".pinned-", suffix=".tmp")
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(items, fh, indent=2, ensure_ascii=False)
    os.chmod(tmp, 0o600)
    os.replace(tmp, store / "pinned-workbenches.json")


def make_symlink(store, uid, target):
    links = store / "PinnedLinks"
    links.mkdir(parents=True, exist_ok=True)
    leaf = re.sub(r"[^A-Za-z0-9._-]+", "-", Path(target).name).strip("-.") or "item"
    link = links / f"{uid.lower()}-{leaf}"
    if link.is_symlink():
        link.unlink()
    link.symlink_to(target)
    return str(link)


def cmd_pin(a):
    store = Path(a.store_dir) if a.store_dir else default_store()
    kind = KINDS[a.kind] if a.kind != "auto" else classify(a.target)
    target = canonical(kind, a.target)
    if kind != "textSnippet" and kind != "webURL" and not Path(target).exists():
        sys.exit(f"error: path does not exist: {target}")
    items = load(store)
    proj = detect_project()
    handoff = {"sourceAgent": a.agent or next((n for k, n in AGENT_ENV if os.environ.get(k)), "unknown"),
               "handedOffAt": now_iso()}
    sid = a.session or next((os.environ[k] for k in SESSION_ENV if os.environ.get(k)), None)
    for key, val in (("sessionID", sid), ("projectName", a.project or proj.name),
                     ("projectPath", str(proj)), ("summaryNote", a.note)):
        if val:
            handoff[key] = val
    old = next((i for i in items if (i["side"], i["kind"], i["target"]) == (a.side, kind, target)), None)
    item = old or {"id": str(uuid.uuid4()).upper(), "createdAt": now_iso(), "copyCount": 0}
    item.update(kind=kind, target=target, side=a.side, handoff=handoff,
                title=a.title or (old or {}).get("title") or (Path(target).name if kind != "textSnippet" and kind != "webURL" else (urlparse(target).netloc or target[:40])),
                preferredWidth=max(420, min(1200, a.width if a.width else (old or {}).get("preferredWidth", 780))),
                groupTag=GROUPS[kind] if a.group == "auto" else a.group)
    if kind == "localHTML":
        item["readAccessDirectory"] = str(Path(target).parent)
    if kind in LINK_KINDS:
        item["managedSymlinkPath"] = make_symlink(store, item["id"], target)
    if not old:
        items.append(item)
    save(store, items)
    print(json.dumps(item, indent=2) if a.json else f"pinned {item['kind']} {item['title']!r} on {item['side']} ({item['id']})")


def cmd_list(a):
    store = Path(a.store_dir) if a.store_dir else default_store()
    items = [i for i in load(store) if not a.side or i["side"] == a.side]
    if a.json:
        print(json.dumps(items, indent=2))
    for i in ([] if a.json else items):
        print(f"{i['id']}  {i['side']:<5} {i['kind']:<12} {i['title']}  ->  {i['target']}")


def cmd_unpin(a):
    store = Path(a.store_dir) if a.store_dir else default_store()
    items, keep, removed = load(store), [], 0
    for i in items:
        hit = (a.target.upper() == i["id"] or a.target == i["target"]) and (not a.side or i["side"] == a.side)
        if not hit:
            keep.append(i)
            continue
        removed += 1
        link = i.get("managedSymlinkPath")
        if link and Path(link).is_symlink() and (store / "PinnedLinks").resolve() == Path(link).parent.resolve():
            Path(link).unlink()
    save(store, keep)
    print(f"unpinned {removed} item(s)")


def launcher(skill):
    script = shlex.quote(str(skill / "scripts/edgedeck-handoff.py"))
    return f'#!/bin/sh\nexec python3 -B {script} "$@"\n'


def legacy_launcher(skill):
    return f'#!/bin/sh\nexec python3 -B "{skill / "scripts/edgedeck-handoff.py"}" "$@"\n'


def link_destination(link):
    return Path(os.path.abspath(link.parent / os.readlink(link)))


def update_link(link, destination):
    link.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=link.parent, prefix=".edgedeck-install-") as temp:
        staged = Path(temp) / "skill"
        staged.symlink_to(destination, target_is_directory=True)
        os.replace(staged, link)


def write_launcher(wrapper, contents):
    wrapper.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=wrapper.parent, prefix=".edgedeck-install-") as temp:
        staged = Path(temp) / "edgedeck-pin"
        staged.write_text(contents, encoding="utf-8")
        staged.chmod(0o755)
        os.replace(staged, wrapper)


def cmd_install(a):
    home = (Path(a.home).expanduser() if a.home else Path.home()).resolve()
    managed_root = home / "Library/Application Support/EdgeDeck/AgentSkills"
    marker = managed_root / "enabled"
    managed = a.managed or marker.is_file()
    skill = managed_root / "current" if managed else SKILL_DIR
    if a.skill_dir:
        links = [Path(a.skill_dir).expanduser().absolute() / "edgedeck"]
    else:
        links = [home / rel / "edgedeck" for name, rel in SKILL_HOMES if a.target in ("all", name)]
    bin_dir = Path(a.bin_dir).expanduser().absolute() if a.bin_dir else home / ".local/bin"
    wrapper = bin_dir / "edgedeck-pin"
    contents = launcher(skill)

    for link in links:
        if link.is_symlink():
            if link_destination(link) not in (skill, SKILL_DIR):
                sys.exit(f"error: preserved existing skill link at {link}")
        elif link.exists():
            sys.exit(f"error: preserved existing skill at {link}")

    if wrapper.is_symlink():
        sys.exit(f"error: preserved existing CLI at {wrapper}")
    prior = None
    if wrapper.exists():
        if not wrapper.is_file() or wrapper.stat().st_size > 4096:
            sys.exit(f"error: preserved existing CLI at {wrapper}")
        with wrapper.open("rb") as file:
            prior = file.read(4097)
        if prior not in (contents.encode(), launcher(SKILL_DIR).encode(), legacy_launcher(SKILL_DIR).encode()):
            sys.exit(f"error: preserved existing CLI at {wrapper}")

    if managed:
        if managed_root.is_symlink() or (managed_root.exists() and not managed_root.is_dir()):
            sys.exit(f"error: preserved existing managed path at {managed_root}")
        if marker.is_symlink() or (marker.exists() and not marker.is_file()):
            sys.exit(f"error: preserved existing activation path at {marker}")
        managed_root.mkdir(mode=0o700, parents=True, exist_ok=True)
        marker.touch(mode=0o600, exist_ok=True)

    for link in links:
        if not link.is_symlink() or link_destination(link) != skill:
            update_link(link, skill)
            print(f"linked {link}")
    if prior != contents.encode() or not os.access(wrapper, os.X_OK):
        write_launcher(wrapper, contents)
        print(f"wrote {wrapper}")
    if managed and not (skill / "SKILL.md").is_file():
        print("Managed skill enabled. Launch or restart the bundled EdgeDeck app to publish it.")


def build_parser():
    p = argparse.ArgumentParser(prog="edgedeck-pin")
    sub = p.add_subparsers(dest="cmd", required=True)
    store = argparse.ArgumentParser(add_help=False)
    store.add_argument("--store-dir")
    s = sub.add_parser("pin", parents=[store])
    s.add_argument("target")
    s.add_argument("--title")
    s.add_argument("--kind", default="auto", choices=["auto", *KINDS])
    s.add_argument("--side", default="left", choices=["left", "right", "top"])
    s.add_argument("--group", default="auto", choices=["auto", "web", "app", "file", "ai", "cli", "snippet"])
    s.add_argument("--width", type=int)
    for f in ("agent", "session", "project", "note"):
        s.add_argument("--" + f)
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_pin)
    s = sub.add_parser("list", parents=[store])
    s.add_argument("--side", choices=["left", "right", "top"])
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=cmd_list)
    s = sub.add_parser("unpin", parents=[store])
    s.add_argument("target")
    s.add_argument("--side", choices=["left", "right", "top"])
    s.set_defaults(fn=cmd_unpin)
    s = sub.add_parser("install-skill")
    locations = s.add_mutually_exclusive_group()
    locations.add_argument("--target", default="all", choices=["all", "agents", "gemini", "codex", "claude"])
    locations.add_argument("--skill-dir", help="install to a custom host's skills directory")
    s.add_argument("--managed", action="store_true", help="enable upgrades from the installed EdgeDeck app")
    s.add_argument("--home")
    s.add_argument("--bin-dir")
    s.set_defaults(fn=cmd_install)
    return p


def main(argv=None):
    a = build_parser().parse_args(argv)
    a.fn(a)


if __name__ == "__main__":
    main()

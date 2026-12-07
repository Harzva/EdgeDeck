"""Exercise EdgeDeck grants and the local MCP and CLI contracts."""

import hashlib
import json
import os
from pathlib import Path
import runpy
import socket
import stat
import subprocess
import sys
import tempfile
from threading import Thread
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "edgedeck-ag-set.py"
BRIDGE = runpy.run_path(str(SCRIPT))


class EdgeDeckAGSetBridgeTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="edg-ag-")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.client = "edge-test"

    def test_grants_are_private_and_recreating_revokes_the_old_credential(self):
        self.assertEqual(BRIDGE["grant"](self.root, self.client), {
            "ok": True, "client": self.client, "created": True,
        })
        self.assertFalse(BRIDGE["grant"](self.root, self.client)["created"])
        path = BRIDGE["grant_file"](self.root, self.client)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(path.parent.stat().st_mode), 0o700)
        before = BRIDGE["read_credential"](path)
        self.assertTrue(BRIDGE["revoke"](self.root, self.client)["revoked"])
        self.assertFalse(BRIDGE["revoke"](self.root, self.client)["revoked"])
        with self.assertRaises(ValueError):
            BRIDGE["grant"](self.root, "../invalid")
        BRIDGE["grant"](self.root, self.client)
        self.assertNotEqual(BRIDGE["read_credential"](path), before)
        path.chmod(0o644)
        with self.assertRaises(PermissionError):
            BRIDGE["read_credential"](path)

    def test_recording_scope_is_opt_in_and_bound_to_the_current_credential(self):
        BRIDGE["grant"](self.root, self.client)
        key = BRIDGE["grant_file"](self.root, self.client)
        scope = key.parent.parent / "recording-clients" / (self.client + ".json")
        self.assertFalse(scope.exists())

        result = self.command(
            "grant", self.client,
            "--record-app", "local.example.TestWindow",
            "--record-app", "local.example.OtherWindow",
            "--record-app", "local.example.TestWindow",
        )
        allowed = ["local.example.OtherWindow", "local.example.TestWindow"]
        self.assertEqual(json.loads(result.stdout), {"ok": True, "client": self.client, "created": False, "recordApps": allowed})
        self.assertEqual(stat.S_IMODE(scope.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(scope.parent.stat().st_mode), 0o700)
        digest = hashlib.sha256(key.read_bytes()).hexdigest()
        self.assertEqual(json.loads(scope.read_text()), {"credentialHash": digest, "bundles": allowed})

        BRIDGE["grant"](self.root, self.client, record_apps=["local.example.TestWindow"])
        self.assertEqual(json.loads(scope.read_text())["bundles"], ["local.example.TestWindow"])
        BRIDGE["grant"](self.root, self.client)
        self.assertEqual(json.loads(scope.read_text())["credentialHash"], digest)

        BRIDGE["revoke"](self.root, self.client)
        BRIDGE["grant"](self.root, self.client)
        self.assertNotEqual(json.loads(scope.read_text())["credentialHash"], hashlib.sha256(key.read_bytes()).hexdigest())

    def test_invalid_recording_scope_does_not_create_a_grant(self):
        with self.assertRaises(ValueError):
            BRIDGE["grant"](self.root, self.client, record_apps=["*"])
        self.assertFalse((self.root / "AGSet").exists())

    def test_mcp_uses_the_grant_and_returns_the_apps_structured_receipt(self):
        BRIDGE["grant"](self.root, self.client)
        path = BRIDGE["grant_file"](self.root, self.client)
        expected = {"protocolVersion": "0.1", "ok": True, "result": {"targets": []}}
        requests = []

        def respond(listener):
            stream, _ = listener.accept()
            with stream, stream.makefile("rb") as file:
                requests.append(json.load(file))
                stream.sendall(json.dumps(expected).encode())

        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
            listener.bind(str(path.parent.parent / "s"))
            listener.listen()
            listener.settimeout(4)
            server = Thread(target=respond, args=(listener,))
            server.start()
            try:
                response = self.call_mcp([
                    {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
                    {"method": "notifications/initialized"},
                    {"id": 2, "method": "tools/list"},
                    {"id": 3, "method": "tools/call", "params": {
                        "name": "ag_set_catalog", "arguments": {"protocolVersion": "0.1"},
                    }},
                ])
            finally:
                server.join()

        self.assertEqual(len(response), 3)
        self.assertEqual(response[0]["result"]["protocolVersion"], "2025-06-18")
        tools = response[1]["result"]["tools"]
        self.assertEqual([tool["name"] for tool in tools], [
            "ag_set_catalog", "ag_set_read", "ag_set_propose", "ag_set_apply", "ag_set_status",
            "edgedeck_recording_list_windows", "edgedeck_recording_start",
            "edgedeck_recording_status", "edgedeck_recording_stop",
            "edgedeck_actions_catalog", "edgedeck_actions_invoke", "edgedeck_workflow_save",
            "edgedeck_workflow_list", "edgedeck_workflow_get", "edgedeck_workflow_run", "edgedeck_workflow_status",
        ])
        self.assertEqual(
            [tool["annotations"]["readOnlyHint"] for tool in tools],
            [True, True, False, False, True, True, False, True, False, True, False, False, True, True, False, True],
        )
        self.assertIn("expectedRevision", tools[2]["inputSchema"]["required"])
        self.assertIn("snapshot", tools[3]["outputSchema"]["$defs"])
        self.assertEqual(tools[6]["inputSchema"]["required"], ["requestId", "bundleId", "durationSeconds"])
        self.assertEqual(tools[6]["inputSchema"]["properties"]["durationSeconds"]["maximum"], 3600)
        self.assertEqual(response[2]["result"]["structuredContent"], expected)
        self.assertFalse(response[2]["result"]["isError"])
        self.assertEqual(requests, [{
            "client": self.client,
            "credential": BRIDGE["read_credential"](path),
            "operation": "catalog",
            "arguments": {"protocolVersion": "0.1"},
        }])

    def test_recording_mcp_and_cli_preserve_the_app_receipt_and_authorization_error(self):
        BRIDGE["grant"](self.root, self.client)
        key = BRIDGE["grant_file"](self.root, self.client)
        requests = []
        recording_id = "6d2fa560-c479-4aac-8f49-71f171fff108"
        success = {"ok": True, "result": {"recordingId": recording_id, "state": "recording"}}
        denied = {"ok": False, "error": {"code": "RECORDING_NOT_AUTHORIZED", "message": "Recording grant required."}}
        start_arguments = {
            "requestId": "bbd243d7-ead9-4aaa-8e0b-c73d209128b2",
            "bundleId": "local.example.TestWindow",
            "windowId": 42,
            "durationSeconds": 20,
            "crop": {"x": 16, "y": 32, "width": 320, "height": 180},
        }

        def respond(listener):
            for payload in (success, denied):
                stream, _ = listener.accept()
                with stream, stream.makefile("rb") as file:
                    requests.append(json.load(file))
                    stream.sendall(json.dumps(payload).encode())

        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
            listener.bind(str(key.parent.parent / "s"))
            listener.listen()
            listener.settimeout(4)
            server = Thread(target=respond, args=(listener,))
            server.start()
            try:
                response = self.call_mcp([
                    {"id": 1, "method": "tools/call", "params": {
                        "name": "edgedeck_recording_start", "arguments": start_arguments,
                    }},
                ])
                self.assertEqual(response[0]["result"]["structuredContent"], success)
                self.assertFalse(response[0]["result"]["isError"])
                cli = self.command("call", "recording.stop", json.dumps({"recordingId": recording_id}), check=False)
                self.assertEqual(cli.returncode, 1)
                self.assertEqual(json.loads(cli.stdout), denied)
            finally:
                server.join()
        self.assertEqual(
            [(request["operation"], request["arguments"]) for request in requests],
            [("recording.start", start_arguments), ("recording.stop", {"recordingId": recording_id})],
        )

    def test_mcp_reports_missing_grants_and_rejects_unknown_tools(self):
        response = self.call_mcp([
            {"id": 1, "method": "tools/call", "params": {"name": "ag_set_catalog"}},
            {"id": 2, "method": "tools/call", "params": {"name": "shell"}},
        ])
        self.assertTrue(response[0]["result"]["isError"])
        self.assertEqual(response[0]["result"]["structuredContent"]["error"]["code"], "UNAVAILABLE")
        self.assertEqual(response[1]["error"]["code"], -32602)

    def test_workflow_schema_describes_saved_modes_and_step_references(self):
        tools = {tool["name"]: tool for tool in BRIDGE["tools_list"]()}
        save = tools["edgedeck_workflow_save"]
        definition = save["inputSchema"]["properties"]["workflow"]
        self.assertEqual(definition["properties"]["mode"]["enum"], ["dynamic", "static"])
        steps = definition["properties"]["steps"]
        self.assertEqual(steps["maxItems"], 24)
        self.assertEqual(steps["items"]["required"], ["id", "action", "args"])
        self.assertIn("$step", steps["items"]["properties"]["args"]["description"])
        self.assertFalse(save["annotations"]["idempotentHint"])
        run = tools["edgedeck_workflow_run"]
        self.assertEqual(run["inputSchema"]["required"], ["workflowId", "requestId"])
        self.assertTrue(run["annotations"]["idempotentHint"])

    def test_workflow_mcp_and_cli_preserve_arguments_and_plain_receipts(self):
        BRIDGE["grant"](self.root, self.client)
        key = BRIDGE["grant_file"](self.root, self.client)
        definition = {
            "workflowId": "record-and-pin",
            "title": "Record and pin",
            "mode": "dynamic",
            "inputs": {"duration": 20, "bundle": "local.example.TestWindow"},
            "steps": [
                {"id": "record", "action": "recording.start", "args": {
                    "bundleId": {"$input": "bundle"}, "durationSeconds": {"$input": "duration"},
                }},
                {"id": "saved", "action": "recording.wait", "args": {
                    "recordingId": {"$step": "record", "path": "recordingId"},
                }},
                {"id": "pin", "action": "dock.pin", "fixed": True, "args": {
                    "filePath": {"$step": "saved", "path": "videoPath"}, "side": "left",
                }},
            ],
        }
        revision = "aaaee9ae-f5e8-4c1c-ab18-991477aff50e"
        save = {"workflow": definition, "expectedRevision": revision}
        run = {
            "workflowId": definition["workflowId"], "requestId": "0be51305-fea1-4527-8c64-61072fff9970",
            "overrides": {"duration": 10},
        }
        lookup = {"runId": "ed4e233e-48ca-4877-92f8-a64c880147bb"}
        saved = {"ok": True, "result": {"workflow": definition, "revision": revision}}
        running = {"ok": True, "result": {**lookup, "state": "running"}}
        unavailable = {"ok": False, "error": {"code": "UNAVAILABLE", "message": "Run is not available."}}
        requests = []

        def respond(listener):
            for payload in (saved, running, unavailable):
                stream, _ = listener.accept()
                with stream, stream.makefile("rb") as file:
                    requests.append(json.load(file))
                    stream.sendall(json.dumps(payload).encode())

        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
            listener.bind(str(key.parent.parent / "s"))
            listener.listen()
            listener.settimeout(4)
            server = Thread(target=respond, args=(listener,))
            server.start()
            try:
                response = self.call_mcp([
                    {"id": 1, "method": "tools/call", "params": {
                        "name": "edgedeck_workflow_save", "arguments": save,
                    }},
                ])
                self.assertEqual(response[0]["result"]["structuredContent"], saved)
                self.assertFalse(response[0]["result"]["isError"])
                cli = self.command("call", "workflow.run", json.dumps(run))
                self.assertEqual(json.loads(cli.stdout), running)
                cli = self.command("call", "workflow.status", json.dumps(lookup), check=False)
                self.assertEqual(cli.returncode, 1)
                self.assertEqual(json.loads(cli.stdout), unavailable)
            finally:
                server.join()
        self.assertEqual(
            [(request["operation"], request["arguments"]) for request in requests],
            [("workflow.save", save), ("workflow.run", run), ("workflow.status", lookup)],
        )

    def call_mcp(self, requests):
        process = self.command(
            "mcp",
            input="".join(json.dumps({"jsonrpc": "2.0", **request}) + "\n" for request in requests),
        )
        self.assertEqual(process.stderr, "")
        return [json.loads(line) for line in process.stdout.splitlines()]

    def command(self, *arguments, input=None, check=True):
        return subprocess.run(
            [sys.executable, "-B", str(SCRIPT), "--support-dir", str(self.root), "--client", self.client, *arguments],
            input=input, capture_output=True, text=True, check=check, timeout=8,
        )


if __name__ == "__main__":
    unittest.main()

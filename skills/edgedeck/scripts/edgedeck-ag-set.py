#!/usr/bin/env python3
"""Call EdgeDeck's local actions, workflows, and settings through the CLI or stdio MCP."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
import sys
import tempfile
import time


AG_SET_VERSION = "0.1"
MAX_REQUEST = 128 * 1024
MAX_RESPONSE = 512 * 1024
MAX_RECORDING_SCOPE = 16_384
CLIENT_NAME = re.compile(r"[a-z0-9][a-z0-9-]{0,62}\Z")
TOKEN = re.compile(rb"[0-9a-f]{64}\Z")
BUNDLE_ID_PATTERN = r"^[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+$"
DEFAULT_CLIENT = "edgedeck-bot"
MCP_VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26")
OPERATIONS = {
    "catalog": "Discover EdgeDeck settings, allowed values, and confirmation requirements.",
    "read": "Read an EdgeDeck setting, its revision, and activation state.",
    "propose": "Propose a change against the revision returned by a read.",
    "apply": "Apply an EdgeDeck setting proposal by its original ID.",
    "status": "Check a proposal and retrieve its saved setting snapshot when available.",
}
UUID_SCHEMA = {"type": "string", "format": "uuid"}
BUNDLE_ID_SCHEMA = {"type": "string", "pattern": BUNDLE_ID_PATTERN, "maxLength": 255}
RECORDING_OPERATIONS = {
    "recording.list_windows": (
        "List windows of an already running app permitted by this EdgeDeck recording grant.",
        {"bundleId": BUNDLE_ID_SCHEMA},
        ["bundleId"],
    ),
    "recording.start": (
        "Record a granted app window for the requested duration. Reuse requestId if the response times out.",
        {
            "requestId": UUID_SCHEMA,
            "bundleId": BUNDLE_ID_SCHEMA,
            "windowId": {"type": "integer", "minimum": 1, "maximum": 4294967295},
            "durationSeconds": {"type": "integer", "minimum": 1, "maximum": 3600},
            "crop": {
                "type": "object",
                "properties": {
                    "x": {"type": "number", "minimum": 0},
                    "y": {"type": "number", "minimum": 0},
                    "width": {"type": "number", "minimum": 16},
                    "height": {"type": "number", "minimum": 16},
                },
                "required": ["x", "y", "width", "height"],
                "additionalProperties": False,
                "description": "Optional crop rectangle in points relative to the top left of the window.",
            },
            "capturesSystemAudio": {
                "type": "boolean",
                "default": False,
                "description": "Include audio emitted by the authorized application.",
            },
            "pinSide": {"type": "string", "enum": ["left", "right", "top"]},
        },
        ["requestId", "bundleId", "durationSeconds"],
    ),
    "recording.status": (
        "Check the recording state and retrieve its saved file when ready.",
        {"recordingId": UUID_SCHEMA},
        ["recordingId"],
    ),
    "recording.stop": (
        "Stop the current recording for this client and finalize the video. Check status if the response times out.",
        {"recordingId": UUID_SCHEMA},
        ["recordingId"],
    ),
}
WORKFLOW_NAME_SCHEMA = {"type": "string", "pattern": r"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,79}$"}
ACTION_ID_SCHEMA = {"type": "string", "minLength": 1}
WORKFLOW_INPUTS_SCHEMA = {
    "type": "object",
    "propertyNames": WORKFLOW_NAME_SCHEMA,
    "maxProperties": 32,
}
WORKFLOW_DEFINITION_SCHEMA = {
    "type": "object",
    "properties": {
        "workflowId": WORKFLOW_NAME_SCHEMA,
        "title": {"type": "string", "minLength": 1, "maxLength": 160},
        "mode": {
            "type": "string", "enum": ["dynamic", "static"],
            "description": "A static workflow cannot be edited or run with input overrides.",
        },
        "inputs": WORKFLOW_INPUTS_SCHEMA,
        "steps": {
            "type": "array", "minItems": 1, "maxItems": 24,
            "items": {
                "type": "object",
                "properties": {
                    "id": WORKFLOW_NAME_SCHEMA,
                    "action": ACTION_ID_SCHEMA,
                    "args": {
                        "type": "object",
                        "description": (
                            'Action arguments may refer to an input using {"$input":"name"} or an earlier step using '
                            '{"$step":"stepId","path":"a.b"}. An empty path selects the whole step output.'
                        ),
                    },
                    "fixed": {
                        "type": "boolean",
                        "description": "Keep this step unchanged when editing the workflow.",
                    },
                },
                "required": ["id", "action", "args"],
                "additionalProperties": False,
            },
        },
    },
    "required": ["workflowId", "title", "mode", "inputs", "steps"],
    "additionalProperties": False,
}
WORKFLOW_OPERATIONS = {
    "actions.catalog": (
        "Discover the EdgeDeck actions available to this client and their input and output schemas.",
        {}, [],
    ),
    "actions.invoke": (
        "Call one EdgeDeck action using its catalog ID and arguments.",
        {"action": ACTION_ID_SCHEMA, "args": {"type": "object"}},
        ["action", "args"],
    ),
    "workflow.save": (
        "Save a reusable EdgeDeck workflow. Supply the current expectedRevision when updating.",
        {"workflow": WORKFLOW_DEFINITION_SCHEMA, "expectedRevision": UUID_SCHEMA},
        ["workflow"],
    ),
    "workflow.list": (
        "List this client's saved EdgeDeck workflows.",
        {}, [],
    ),
    "workflow.get": (
        "Read a saved EdgeDeck workflow and its current revision before editing or running it.",
        {"workflowId": WORKFLOW_NAME_SCHEMA},
        ["workflowId"],
    ),
    "workflow.run": (
        "Start a saved EdgeDeck workflow and return its run ID. Reuse requestId after a timeout.",
        {"workflowId": WORKFLOW_NAME_SCHEMA, "requestId": UUID_SCHEMA, "overrides": WORKFLOW_INPUTS_SCHEMA},
        ["workflowId", "requestId"],
    ),
    "workflow.status": (
        "Check a workflow run and retrieve its step outcomes and available outputs.",
        {"runId": UUID_SCHEMA},
        ["runId"],
    ),
}
LOCAL_OPERATIONS = {**RECORDING_OPERATIONS, **WORKFLOW_OPERATIONS}
READ_ONLY_LOCAL_OPERATIONS = {
    "recording.list_windows", "recording.status", "actions.catalog",
    "workflow.list", "workflow.get", "workflow.status",
}
LOCAL_OUTPUT_SCHEMA = {
    "type": "object",
    "oneOf": [
        {
            "properties": {"ok": {"const": True}, "result": {"type": "object"}},
            "required": ["ok", "result"],
            "additionalProperties": False,
        },
        {
            "properties": {
                "ok": {"const": False},
                "error": {
                    "type": "object",
                    "properties": {"code": {"type": "string"}, "message": {"type": "string"}},
                    "required": ["code", "message"],
                    "additionalProperties": False,
                },
            },
            "required": ["ok", "error"],
            "additionalProperties": False,
        },
    ],
}
MCP_OPERATIONS = {
    **{"ag_set_" + operation: operation for operation in OPERATIONS},
    **{"edgedeck_" + operation.replace(".", "_"): operation for operation in LOCAL_OPERATIONS},
}


def private_dir(path, *, create=False):
    if create:
        try:
            path.mkdir(mode=0o700)
        except FileExistsError:
            pass
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o700:
        raise PermissionError("The AG Set directory must be owned by the current user with mode 0700.")
    return path


def grant_file(support, client, *, create=False):
    if not CLIENT_NAME.fullmatch(client):
        raise ValueError("Use 1–63 lowercase letters, digits, or hyphens, starting with a letter or digit.")
    if create:
        support.mkdir(parents=True, exist_ok=True)
    directory = private_dir(support / "AGSet", create=create)
    clients = private_dir(directory / "clients", create=create)
    return clients / (client + ".key")


def read_credential(path):
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(path, flags), "rb") as file:
        info = os.fstat(file.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o600:
            raise PermissionError("The grant file must be owned by the current user with mode 0600.")
        token = file.read(65)
    if not TOKEN.fullmatch(token):
        raise ValueError("The grant file is invalid.")
    return token.decode("ascii")


def get_or_create_credential(path):
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
    try:
        descriptor = os.open(path, flags, 0o600)
    except FileExistsError:
        return read_credential(path), False
    token = secrets.token_hex(32)
    try:
        with os.fdopen(descriptor, "w", encoding="ascii") as file:
            file.write(token)
            file.flush()
            os.fsync(file.fileno())
    except OSError:
        path.unlink(missing_ok=True)
        raise
    return token, True


def save_recording_scope(credential_path, client, token, bundles):
    directory = private_dir(credential_path.parent.parent / "recording-clients", create=True)
    scope = {
        "credentialHash": hashlib.sha256(token.encode("ascii")).hexdigest(),
        "bundles": bundles,
    }
    staged_path = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=directory, delete=False) as staged:
            staged_path = Path(staged.name)
            os.fchmod(staged.fileno(), 0o600)
            json.dump(scope, staged, separators=(",", ":"))
            staged.flush()
            os.fsync(staged.fileno())
        os.replace(staged_path, directory / (client + ".json"))
    finally:
        if staged_path is not None:
            staged_path.unlink(missing_ok=True)


def grant(support, client, *, record_apps=()):
    bundles = sorted(set(record_apps))
    if len(bundles) > 64 or any(
        len(bundle) > 255 or not re.fullmatch(BUNDLE_ID_PATTERN, bundle) for bundle in bundles
    ):
        raise ValueError("Provide up to 64 exact macOS app bundle identifiers.")
    if bundles:
        # A SHA-256 digest always occupies 64 ASCII characters.
        size = len(json.dumps({"credentialHash": "0" * 64, "bundles": bundles}, separators=(",", ":")))
        if size > MAX_RECORDING_SCOPE:
            raise ValueError("The recording grant is too large.")
    path = grant_file(support, client, create=True)
    token, created = get_or_create_credential(path)
    result = {"ok": True, "client": client, "created": created}
    if bundles:
        save_recording_scope(path, client, token, bundles)
        result["recordApps"] = bundles
    return result


def revoke(support, client):
    try:
        path = grant_file(support, client)
        read_credential(path)
        # Recording scope is tied to the old token, so a recreated grant will
        # never inherit it. Leaving the marker avoids deleting a newer scope.
        path.unlink()
    except FileNotFoundError:
        return {"ok": True, "client": client, "revoked": False}
    return {"ok": True, "client": client, "revoked": True}


def failure(code, message, *, versioned=True):
    payload = {"ok": False, "error": {"code": code, "message": message}}
    if versioned:
        payload["protocolVersion"] = AG_SET_VERSION
    return payload


def call(support, client, operation, arguments):
    versioned = operation not in LOCAL_OPERATIONS
    if not isinstance(arguments, dict):
        return failure("INVALID_REQUEST", "Tool arguments must be a JSON object.", versioned=versioned)
    try:
        path = grant_file(support, client)
        token = read_credential(path)
    except (OSError, ValueError):
        return failure("UNAVAILABLE", "No active grant for this EdgeDeck client.", versioned=versioned)
    try:
        message = json.dumps({
            "client": client, "credential": token, "operation": operation, "arguments": arguments,
        }, separators=(",", ":"), allow_nan=False).encode("utf-8")
    except (ValueError, RecursionError):
        return failure("INVALID_REQUEST", "Invalid JSON arguments.", versioned=versioned)
    if len(message) > MAX_REQUEST:
        return failure("INVALID_REQUEST", "EdgeDeck request is too large.", versioned=versioned)

    timeout = 5 if versioned else 30
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.settimeout(timeout)
            connection.connect(str(path.parent.parent / "s"))
            connection.sendall(message)
            connection.shutdown(socket.SHUT_WR)
            response = bytearray()
            deadline = time.monotonic() + timeout
            while True:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError
                connection.settimeout(remaining)
                chunk = connection.recv(8192)
                if not chunk:
                    break
                response.extend(chunk)
                if len(response) > MAX_RESPONSE:
                    raise ValueError("Oversized response")
        payload = json.loads(response)
        if isinstance(payload, dict) and type(payload.get("ok")) is bool:
            field = "result" if payload["ok"] else "error"
            if not versioned and isinstance(payload.get(field), dict):
                return {"ok": payload["ok"], field: payload[field]}
            if versioned and payload.get("protocolVersion") == AG_SET_VERSION:
                return payload
    except (OSError, ValueError, RecursionError):
        pass
    if operation == "recording.start":
        message = "EdgeDeck did not return a recording result. Open the app and retry with the same requestId."
    elif operation == "recording.stop":
        message = "EdgeDeck did not return a stop result. Check status with the original recordingId."
    elif operation in RECORDING_OPERATIONS:
        message = "EdgeDeck did not return a recording result. Check that the app is running."
    elif operation == "workflow.run":
        message = "EdgeDeck did not return a workflow run ID. Check that the app is running and retry with the same requestId."
    elif operation == "workflow.save":
        message = "EdgeDeck did not confirm the save. Check the workflow with workflow.get before saving again."
    elif operation in WORKFLOW_OPERATIONS:
        message = "EdgeDeck did not return a result. Check that the app is running."
    else:
        message = "EdgeDeck did not return a result. Open the app and check the original proposal ID if you have one."
    return failure("BACKEND_UNAVAILABLE", message, versioned=versioned)


def operation_schema(schema, operation, suffix):
    definitions = schema["$defs"]
    root = definitions[operation + suffix]
    references = {}

    def visit(value):
        if isinstance(value, list):
            for item in value:
                visit(item)
        elif isinstance(value, dict):
            if "$ref" in value:
                name = value["$ref"].removeprefix("#/$defs/")
                if name not in references:
                    references[name] = definitions[name]
                    visit(references[name])
            for item in value.values():
                visit(item)

    visit(root)
    return {"$schema": schema["$schema"], "type": "object", **root, "$defs": references}


def tools_list():
    schema_path = Path(__file__).resolve().with_name("ag-set-0.1.schema.json")
    with schema_path.open(encoding="utf-8") as file:
        schema = json.load(file)
    settings_tools = [
        {
            "name": "ag_set_" + operation,
            "description": description,
            "annotations": {
                "readOnlyHint": operation in ("catalog", "read", "status"),
                "destructiveHint": False,
                "idempotentHint": operation != "propose",
                "openWorldHint": False,
            },
            "inputSchema": operation_schema(schema, operation, "Request"),
            "outputSchema": operation_schema(schema, operation, "Response"),
        }
        for operation, description in OPERATIONS.items()
    ]
    local_tools = [
        {
            "name": "edgedeck_" + operation.replace(".", "_"),
            "description": description,
            "annotations": {
                "readOnlyHint": operation in READ_ONLY_LOCAL_OPERATIONS,
                "destructiveHint": False,
                "idempotentHint": operation not in ("actions.invoke", "workflow.save"),
                "openWorldHint": False,
            },
            "inputSchema": {
                "type": "object",
                "properties": properties,
                "required": required,
                "additionalProperties": False,
            },
            "outputSchema": LOCAL_OUTPUT_SCHEMA,
        }
        for operation, (description, properties, required) in LOCAL_OPERATIONS.items()
    ]
    return settings_tools + local_tools


def rpc_error(request_id, code, message):
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}


def mcp_response(request, support, client):
    if not isinstance(request, dict) or request.get("jsonrpc") != "2.0" or not isinstance(request.get("method"), str):
        return rpc_error(None, -32600, "Invalid Request")
    if "id" not in request:
        return None
    request_id = request["id"]
    if type(request_id) not in (int, str):
        return rpc_error(None, -32600, "Invalid Request ID")
    method = request["method"]
    params = request.get("params", {})
    if not isinstance(params, dict):
        return rpc_error(request_id, -32602, "Invalid params")
    if method == "initialize":
        requested = params.get("protocolVersion")
        result = {
            "protocolVersion": requested if requested in MCP_VERSIONS else MCP_VERSIONS[0],
            "serverInfo": {"name": "edgedeck-ag-set", "version": "0.3.0"},
            "capabilities": {"tools": {}},
            "instructions": (
                "Use AG Set protocol version 0.1 for settings and read the current revision before proposing a change. "
                "Recording tools require a separate app grant. Reuse the original requestId on a start timeout "
                "and query status with the original recordingId after a stop timeout. "
                "Use edgedeck_actions_catalog to discover available actions. Save reusable workflows and check "
                "their results by runId. If starting a run times out, retry with its original requestId."
            ),
        }
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": tools_list()}
    elif method == "tools/call":
        name = params.get("name")
        operation = MCP_OPERATIONS.get(name) if isinstance(name, str) else None
        if operation is None:
            return rpc_error(request_id, -32602, "Unknown EdgeDeck tool")
        payload = call(support, client, operation, params.get("arguments", {}))
        result = {
            "structuredContent": payload,
            "content": [{"type": "text", "text": json.dumps(payload)}],
            "isError": not payload["ok"],
        }
    else:
        return rpc_error(request_id, -32601, "Method not found")
    return {"jsonrpc": "2.0", "id": request_id, "result": result}


def serve_mcp(support, client):
    stream = sys.stdin.buffer
    while line := stream.readline(MAX_REQUEST + 1):
        if len(line) > MAX_REQUEST:
            while line and not line.endswith(b"\n"):
                line = stream.readline(MAX_REQUEST + 1)
            response = rpc_error(None, -32600, "Request too large")
        else:
            try:
                request = json.loads(line)
                response = mcp_response(request, support, client)
            except (ValueError, RecursionError):
                response = rpc_error(None, -32700, "Parse error")
            except (KeyError, OSError):
                response = rpc_error(None, -32603, "EdgeDeck MCP could not complete the request")
        if response is not None:
            print(json.dumps(response), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--support-dir", type=Path, default=Path.home() / "Library/Application Support/EdgeDeck")
    parser.add_argument("--client", default=DEFAULT_CLIENT, help="Name of an authorized client")
    commands = parser.add_subparsers(dest="command", required=True)
    grant_command = commands.add_parser("grant")
    grant_command.add_argument("name")
    grant_command.add_argument(
        "--record-app", action="append", default=[], metavar="BUNDLE_ID",
        help="Exact bundle identifier allowed for recording. Repeat to replace the client's recording allowlist.",
    )
    commands.add_parser("revoke").add_argument("name")
    commands.add_parser("mcp")
    call_command = commands.add_parser("call")
    call_command.add_argument("operation", choices=[*OPERATIONS, *LOCAL_OPERATIONS])
    call_command.add_argument("arguments")
    args = parser.parse_args()
    support = args.support_dir.expanduser().absolute()
    if args.command == "mcp":
        serve_mcp(support, args.client)
        return 0
    if args.command == "call":
        try:
            arguments = json.loads(args.arguments)
            result = call(support, args.client, args.operation, arguments)
        except (ValueError, RecursionError):
            result = failure(
                "INVALID_REQUEST", "Provide tool arguments as a JSON object.",
                versioned=args.operation not in LOCAL_OPERATIONS,
            )
    else:
        try:
            if args.command == "grant":
                result = grant(support, args.name, record_apps=args.record_app)
            else:
                result = revoke(support, args.name)
        except ValueError as error:
            result = failure("INVALID_REQUEST", str(error))
        except OSError:
            result = failure("UNAVAILABLE", "The grant could not be changed. Check the client name and AGSet directory permissions.")
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())

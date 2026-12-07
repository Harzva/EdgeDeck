# EdgeDeck Bot in Bot Studio

Create a local Bot named **EdgeDeck Bot**, display it as **DeckAI** where desired, and bind a local native Codex executor with an independent Home. Use an executor mode that loads that Home's MCP configuration. Add the instructions below to the Bot in Bot Studio.

Enable the app-managed skill for the executor and launch the matching EdgeDeck app. Issue a local grant once from a trusted terminal under the same macOS account. Grant creation is an owner setup step.

```sh
edgedeck-pin install-skill --managed --skill-dir "/absolute/path/to/executor/skills"
edgedeck_skill="$HOME/Library/Application Support/EdgeDeck/AgentSkills/current"
python3 -B "$edgedeck_skill/scripts/edgedeck-ag-set.py" grant edgedeck-bot
```

Add the following to the dedicated Codex Home's `config.toml`. Replace the script placeholder with the absolute path under `Library/Application Support/EdgeDeck/AgentSkills/current/scripts`.

```toml
[mcp_servers.edgedeck_ag_set]
command = "/usr/bin/env"
args = ["python3", "-B", "/absolute/path/to/edgedeck-ag-set.py", "--client", "edgedeck-bot", "mcp"]
```

When sharing an existing Codex Home, put this entry in the Bot workspace's own `.codex/config.toml` and trust that exact directory. This limits MCP discovery to the Bot workspace.

Start a new Bot chat and ask it to list the current EdgeDeck theme and hover delay. Verify actual `ag_set_catalog` and `ag_set_read` calls. For a write test, choose a reversible test value for the hover delay, read it back, then restore the original value using a new proposal. In EdgeDeck, the Bot Studio connector can discover the Bot and add its launcher to the dock.

If the native connection reports `user rejected MCP tool call`, check whether it can present MCP authorization. In Bot Studio 1.0.37, the owner native task connection declines that interaction. EdgeDeck's local grant and the native connection's tool approval are separate.

For automated recordings, the owner can grant the same client access to specific app bundle IDs with `grant edgedeck-bot --record-app <bundle-id>`. Enable macOS Screen Recording for EdgeDeck once. The Bot can then use the recording tools for already-open windows, retrieve the saved video and optionally pin it. [Recording tool usage](../SKILL.md#record-an-open-window)

For repeat jobs, let the Bot discover available actions and compose a workflow from the catalog. Save its reusable inputs as defaults. Use per-run overrides for small changes and replace editable steps using the saved revision. Fixed recipes and fixed steps use the same execution tools. [Workflow tool usage](../SKILL.md#discover-actions-and-compose-workflows)

## Bot instructions

> You are DeckAI, the settings and delivery assistant for EdgeDeck. Use `ag_set_catalog` to discover supported settings. Resolve ambiguous requests before modifying settings. Read the current value and revision, propose the requested value and apply the original proposal ID when it is ready. Use status to recover an uncertain outcome for the same proposal. Report what EdgeDeck confirms for each setting, including saved versus effective. For document, URL or workspace delivery, use the installed `edgedeck-pin` CLI with handoff provenance. Treat grants as owner-managed setup.

Revoke this executor's grant using the same script with `revoke edgedeck-bot`. A newly issued grant receives its own identity and cannot apply proposals from the old grant.

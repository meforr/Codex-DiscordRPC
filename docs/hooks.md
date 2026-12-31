# Optional Codex hooks

The passive reader cannot tell whether a tool is waiting for approval. Codex exposes that signal through [PermissionRequest](https://developers.openai.com/codex/hooks/). Only enable hooks if your client supports them and you want to pass hook input to the local executable.

Review [hooks.example.json](../hooks.example.json). To opt in, merge its event entries into the `hooks` object of your user-level `$CODEX_HOME/hooks.json` (normally `~/.codex/hooks.json`). Preserve existing entries. If you have no file yet, the example is a complete file. Restart Codex and review the commands in `/hooks` where available. The installer does none of these steps.

Codex invokes the observer synchronously. It reads JSON from standard input, matches a session UUID, event and tool name, then writes only an activity enum and time to the service directory. It emits no approval or denial. A newer transcript event supersedes the hook. If a tool is denied without a subsequent event, the inactivity timeout ends the approval state.

`PermissionRequest` can precede a decision made by another hook. The state means Codex requested permission. It cannot prove a dialog is still open. `PreToolUse` and `PostToolUse` give more precise command and patch transitions. Remove those two entries if you prefer fewer process launches.

Remove the entries you added before uninstalling the executable.

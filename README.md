# Codex Discord RPC

Show your current Codex project in Discord on Apple Silicon Macs and Windows x64 PCs. The macOS agent uses a Unix socket. The Windows app uses a local named pipe. It needs no Discord token, bot, or cloud relay.

During a turn, your profile might look like this.

```text
Codex
Working on Space Cargo
GPT-5.4 · High · main
01:24:37 elapsed
```

Discord renders the application name and timer. The service supplies two text lines, the start timestamp, an optional image key and at most one button. Unknown metadata stays hidden.

## Windows

[Install the Windows build](windows/README.md) by extracting the ZIP and opening `codex-rpc.exe`. The public Discord Application ID can be shared across installations. Each computer uses its own Discord connection and local settings.

To package a Windows x64 build from macOS, run `./scripts/package-windows.sh` with Go 1.26+, Python 3 and zip. An optional numeric Application ID preconfigures the ZIP. Leave it out to distribute a blank configuration.

## Install on macOS

Use macOS 13 or later with Apple Silicon, Swift 5.9 or later, Git, the Discord desktop app and local Codex. Install Apple's Command Line Tools with `xcode-select --install` if needed.

1. In the [Discord Developer Portal](https://discord.com/developers/applications), choose **New Application** and name it **Codex**. Copy the **Application ID** from **General Information**. Keep the client secret private. You won't need it here.
2. Open **Rich Presence → Art Assets** and upload a square Codex image you have permission to use. Give it the key `codex`. Without an image, set `show.logo` to `false`. See [Discord's asset guide](https://docs.discord.com/developers/discord-social-sdk/development-guides/setting-rich-presence).
3. Review the [privacy defaults](#privacy) before starting. From this checkout, replace the quoted argument with your numeric ID.

```sh
./scripts/install.sh 'YOUR_APPLICATION_ID'
```

The installer copies the release build to `~/.local/bin/codex-rpc`, writes a per-user LaunchAgent and starts it. No sudo is needed. If the command is missing from your shell, use the full path or add `export PATH="$HOME/.local/bin:$PATH"` to your shell profile.

To configure privacy first, run `./scripts/install.sh` without an ID on a fresh install. Edit the file printed by `codex-rpc config`, then run the following commands.

```sh
codex-rpc config 'YOUR_APPLICATION_ID'
codex-rpc start
codex-rpc doctor
```

Start a local Codex task and check your Discord profile. Switching tabs alone does not change the status. Start a turn in the new project.

## Privacy

**Project and branch names are visible by default, including names from private repositories.** Disable those fields or blacklist sensitive workspaces before starting. A private repository never qualifies for a link based on its remote alone.

- The project label is the Git working tree's directory name, or the working directory name outside Git. Only the branch name is used from the current ref. No filenames are collected from edits.
- The parser reads local JSONL records. Prompt text, tool arguments, output, source code, paths, raw remotes and account identifiers have no fields in the outgoing activity. Logs contain service events only.
- Names with path markers, control characters or common credential patterns are filtered. A filter cannot recognize every secret disguised as a name. Keep sensitive values out of project, branch and model names.
- GitHub checking is **off by default**. If enabled, the service sends the candidate owner and repository name to `api.github.com`, even when the repository turns out to be private. Requests use no credentials. Hidden projects and blacklisted selections skip this check.
- A matching public response permits **View on GitHub** for up to two minutes. Visibility changes can take that long to propagate. Errors, redirects, expired results and ambiguous responses suppress the button. Negative results are cached for ten minutes.

## Configuration

Windows stores these settings in `%LOCALAPPDATA%\CodexRPC\config.json`.

On macOS the settings file is `~/Library/Application Support/CodexRPC/config.json`. Start with [config.example.json](config.example.json) and keep all keys. After editing, run `codex-rpc restart`. Invalid settings prevent startup.

| Key | Accepted values and behavior |
| --- | --- |
| `applicationID` | Numeric Discord application ID as a string. An empty value leaves the service unconfigured. |
| `show` | Independent booleans for `project`, `model`, `effort`, `branch`, `activity`, `elapsed` and `logo`. Hiding the project also hides the link. |
| `blacklist` | Exact project names, recognized GitHub slugs or directory paths including descendants. Matching ignores case. For example, `["Payroll", "~/Work/Client", "org/internal"]`. Use a path for the strongest match. |
| `strategy` | `activeFirst` prefers unfinished turns. `latest` takes the newest event. `appFirst` and `cliFirst` prefer their source. Recency breaks ties. |
| `idleSeconds` | 10–86400, default 300. Completed turns display Idle. After this many seconds without a recognized event, an open session also switches to Idle. |
| `showWhenOpen` | Defaults to true, including for older configurations. Retains the latest open session during inactivity. Set false to clear activity at the timeout. |
| `updateSeconds` | 5–300, default 5. Minimum interval between activity updates. Clearing bypasses this delay. |
| `githubButton` | Enables the anonymous GitHub check and public link. |
| `logLevel` | `error`, `info` or `debug`. |

### Activity signals

Working, Thinking, Executing commands, Editing files and Idle reflect the latest recognized events. Reasoning records can arrive after thinking finishes. Some Codex clients wrap several tool calls as one opaque operation. Those calls appear as Working. Short transitions may finish between updates.

**Waiting for approval** needs the optional [Codex hooks](docs/hooks.md). The installer never edits Codex. Hooks can also report shell commands and patches before the transcript records them.

## Manage the macOS service

| Command | Effect |
| --- | --- |
| `codex-rpc install` | Register the current binary for login and start it if configured. Run the install script again to rebuild from source. |
| `codex-rpc start` | Load the installed agent. |
| `codex-rpc stop` | Unload it for this login. The plist remains for future logins. |
| `codex-rpc restart` | Reload settings and reconnect. |
| `codex-rpc status` | Show installation and launchd state. |
| `codex-rpc config [ID]` | Create or locate the settings file and optionally set the ID. |
| `codex-rpc doctor` | Check Codex processes, readable sessions, Discord IPC, configuration and service state. |
| `codex-rpc logs` | Print up to 100 recent log lines. |
| `codex-rpc uninstall` | Remove the executable and LaunchAgent. Settings and logs remain. |

You can also run `./scripts/uninstall.sh`. Remove any hooks you added before uninstalling.

## Troubleshooting

- **No activity.** Run `codex-rpc doctor` during a local task. Check the ID and Discord's activity sharing settings. A reachable socket only confirms transport. It cannot verify the application ID. Check `codex-rpc logs` for retries.
- **No supported session.** The current user must own a Codex process with a writable rollout under `$CODEX_HOME/sessions` (default `~/.codex/sessions`). Reinstall from a shell with the right `CODEX_HOME` if you changed it. Remote, ephemeral and history-only sessions are excluded.
- **Wrong project.** Selection follows activity across open writers. Try `latest` or a preferred source. A blocked winner clears presence instead of showing the next project.
- **Missing branch or button.** Detached HEADs have no branch. Check that the agent can read the working tree, that `origin` points directly to github.com, and that both project display and the button are enabled. Check the button from another account.
- **Image missing.** Check the asset key, application ID and upload processing. Restart after changing settings.
- **Service fails to load.** Run the installer from a logged-in GUI account. Check macOS Login Items & Extensions for disabled background items. Compare your JSON with the example.

## Development

Run `./scripts/test.sh` for offline tests with Command Line Tools. Set `RPC_TEST_GITHUB=1` to include a live lookup of `octocat/Hello-World`. With XCTest installed, `swift test` runs the same checks. See [architecture and verification](docs/architecture.md).

[MIT](LICENSE). This independent project does not distribute Codex or Discord trademarks or artwork.

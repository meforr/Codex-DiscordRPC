# Codex Discord RPC on Windows

Use Windows 10 or 11 x64, the Discord desktop app, and a local Windows installation of Codex App or CLI. Git for Windows is optional. The service runs under your account without a console or administrator privileges.

## Install from the ZIP

1. Extract the entire folder to a local drive.
2. Open the adjacent `config.json` in Notepad. If `applicationID` is empty, paste the numeric Discord Application ID between the quotes. A preconfigured package already has this value. Never use a token or secret.
3. Review the visibility settings. By default project and branch names are visible even for private repositories. Set `show.project` and `show.branch` to false or blacklist folders such as `"C:/Work/Client"`. GitHub checks are disabled by default.
4. Double-click `codex-rpc.exe` and confirm installation. Start Discord and run a local Codex task.

The installer copies the program and settings to `%LOCALAPPDATA%\CodexRPC`, registers a sign-in command under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` and starts the background process. Reinstalling keeps the installed settings. The executable is unsigned. Use a build from a trusted source or build it yourself.

## Manage

Double-click the installed executable for diagnostics. To edit settings or restart after editing, run these commands in PowerShell.

```powershell
$rpc = "$env:LOCALAPPDATA\CodexRPC\codex-rpc.exe"
& $rpc config
# Save and close Notepad before restarting.
& $rpc restart
& $rpc doctor
```

Other commands include `start`, `stop`, `status`, and `logs`. The GUI executable uses dialogs for diagnostics. Stop lasts until the next sign-in. To remove startup and the installed binary, run `.\codex-rpc.exe uninstall` from the extracted folder. Settings and logs remain.

## Session visibility

By default the service uses `CODEX_HOME` or `%USERPROFILE%\.codex`. To monitor multiple local profiles, add the following fields to the installed `config.json`, replacing the example paths and updating the existing `strategy` field. Restart the service after saving.

```json
{
  "codexHomes": ["C:/Users/Alex/.codex", "C:/Users/Alex/AppData/Local/CodexSecond/home"],
  "strategy": "activeFirst"
}
```

A nonempty `codexHomes` list overrides `CODEX_HOME` for the Windows service. Include every profile you want to share. Use absolute local paths to the directories containing `sessions`. The same display and blacklist settings apply to all profiles. With `activeFirst`, a running task takes priority over an idle one. The latest recognized event breaks ties, regardless of window focus. One Discord card shows the selection.

Set `"showWhenOpen": true` to keep a generic Idle card while the packaged Codex desktop app is running, even before your first task or after `idleSeconds` expires. This includes minimized and background instances. The fallback omits project, branch, model and session timestamps. It is disabled by default. A selected blacklisted session still clears the card.

The monitor watches each sessions directory recursively and uses Windows Restart Manager to confirm that a Codex process has the rollout open. Windows can delay file notifications and file timestamps. Session expiry is based on events inside the rollout. Process exit is checked every five seconds and open file ownership is rechecked every 30 seconds. WSL, remote containers, network drives, cloud-only tasks and ephemeral sessions are outside this build.

While running, `%LOCALAPPDATA%\CodexRPC\diagnostic.txt` shows session counts in profile order, including open idle sessions. The selected profile is numbered from 1, with 0 indicating no recent session. Duplicate paths count once. The report omits project names and chat contents.

For Waiting for approval, the optional hook command is `"%LOCALAPPDATA%\CodexRPC\codex-rpc.exe" hook` in cmd.exe. Use the equivalent absolute path in your Codex hook configuration and escape backslashes in JSON. Installation does not change Codex files.

If the card is missing, check Discord activity sharing, run `doctor` and check `logs`. Set `logLevel` to `debug` and restart to record successful Discord acknowledgements. A reachable pipe alone cannot verify an Application ID.

## Build from the repository

With Go 1.26 or later in the windows directory, run the following in PowerShell.

```powershell
go test ./...
go vet ./...
go build -trimpath -ldflags="-s -w -H=windowsgui" -o codex-rpc.exe .
Copy-Item ..\config.example.json config.json
```

Set your Application ID in that file before launching. The release packaging script also supports cross-compilation from macOS.

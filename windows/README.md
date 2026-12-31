# Codex Discord RPC on Windows

Use Windows 10 or 11 x64, the Discord desktop app, and a local Windows installation of Codex App or CLI. Git for Windows is optional. The service runs under your account without a console or administrator privileges.

## Install from the ZIP

1. Extract the entire folder to a local drive.
2. Open the adjacent `config.json` in Notepad. If `applicationID` is empty, paste the numeric Discord Application ID between the quotes. A preconfigured package already has this value. Never use a token or secret.
3. Review the visibility settings. By default project and branch names are visible even for private repositories. Set `show.project` and `show.branch` to false or blacklist folders such as `"C:/Work/Client"`. GitHub checks are disabled by default.
4. Double-click `codex-rpc.exe` and confirm installation. Start Discord and run a local Codex task.

The installer copies the program and settings to `%LOCALAPPDATA%\CodexRPC`, registers a sign-in command under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` and starts the background process. Reinstalling keeps the installed settings. The executable is unsigned. Use a build from a trusted source or build it yourself.

## Manage

Run Check.cmd from the extracted ZIP during a local Codex task. The dialog shows the running service’s session counts and last Discord acknowledgement without project names or paths. To edit settings or restart after editing, run these commands in PowerShell.

```powershell
$rpc = "$env:LOCALAPPDATA\CodexRPC\codex-rpc.exe"
& $rpc config
# Save and close Notepad before restarting.
& $rpc restart
& $rpc doctor
```

Other commands include `start`, `stop`, `status`, and `logs`. The GUI executable uses dialogs for diagnostics. Stop lasts until the next sign-in. To remove startup and the installed binary, run `.\codex-rpc.exe uninstall` from the extracted folder. Settings and logs remain.

## Session visibility

`showWhenOpen` defaults to true. A quiet open session displays Idle after `idleSeconds` (300 by default). Recent activity takes priority. If only the desktop app can be identified, the service displays Idle without project metadata unless a blacklist is configured. Set `showWhenOpen` to false to clear the card at timeout.

To monitor several profiles, set `"codexHomes": ["C:/Profiles/Work/.codex", "D:/Personal/.codex"]`. Each directory must contain a sessions folder. Explicit profiles replace the default location. Check.cmd shows counts by profile without exposing paths.


Only local drive paths under the current user's Codex home are supported. Set `CODEX_HOME` as a user environment variable before signing in if needed. WSL, remote containers, network drives, cloud-only tasks and ephemeral sessions are outside this build. The monitor watches the sessions directory recursively and uses Windows Restart Manager to confirm that a Codex process has the rollout open. When Windows cannot identify the owner, the monitor also accepts fresh events in a growing transcript for up to 60 seconds while a previously observed Codex process is still running. Process exit is checked every five seconds and open file ownership is rechecked every 30 seconds.

For Waiting for approval, the optional hook command is `"%LOCALAPPDATA%\CodexRPC\codex-rpc.exe" hook` in cmd.exe. Use the equivalent absolute path in your Codex hook configuration and escape backslashes in JSON. Installation does not change Codex files.

If the card is missing, check Discord activity sharing, run `doctor` and check `logs`. Set `logLevel` to `debug` and restart to record successful Discord acknowledgements. An acknowledgement confirms local Discord acceptance. Profile visibility also depends on Discord settings.

## Build from the repository

With Go 1.26 or later in the windows directory, run the following in PowerShell.

```powershell
go test ./...
go vet ./...
go build -trimpath -ldflags="-s -w -H=windowsgui" -o codex-rpc.exe .
Copy-Item ..\config.example.json config.json
```

Set your Application ID in that file before launching. The release packaging script also supports cross-compilation from macOS.

# Architecture and verification

## Session discovery

The [Codex app-server protocol](https://developers.openai.com/codex/app-server/) offers thread queries and approval requests to connected clients. Starting another server does not establish that it owns the existing desktop or terminal sessions. This project uses local writer ownership for discovery and opt-in official hooks for permission events.

`MacProbe.c` uses libproc to find same-user Codex executables and their writable vnode descriptors. `Discovery.swift` restricts paths to rollout JSONL files under the configured sessions directory. This avoids scanning historical chats and excludes processes merely reading history. On the inspected desktop release the Codex executable lived inside ChatGPT.app. A single process held multiple open rollouts.

`Monitor` subscribes to process exits and file and directory changes. It coalesces notifications for half a second. A five-second timer reconciles missing events, new processes, retry deadlines and timeouts. Close and sleep paths clear the activity. On wake, the service drops cached Git and visibility results and selects again.

## Adapting the reader

The rollout is a local implementation detail. Observations came from desktop CLI backend 0.180.0-alpha.5.1 and standalone CLI 0.174.0. Update `Activity.swift` and the synthetic fixtures together when formats change.

| Record | Extracted signal |
| --- | --- |
| `session_meta` | UUID, working directory, start timestamp and source. Desktop reported `vscode`, which also covers editors. Terminal sources are `cli` and `exec`. Nested subagent sources are excluded. |
| `turn_context` | Turn directory, model and effort. A new task clears the prior model and effort. |
| `token_usage_record` | Fallback model if context is missing. |
| `event_msg` | Task start, completion, cancellation and item type. |
| `response_item` | Reasoning, tool name and call ID for matching outputs. Arbitrary wrapper code is never inspected to infer commands. |
| Optional hooks | Permission, tool and stop signals. See [hooks](hooks.md). |

`Tail` buffers incomplete lines and discards records over 1 MiB. On large rollouts it reads the header and last MiB and searches up to eight preceding MiB for context. It then reads appended bytes only. Missing context can leave fields blank. Start time refers to thread creation, including gaps in resumed chats. Selection is based on recognized events and open writers, independent of window focus.

## Publication boundary

`Service` picks one session before checking the blacklist. It checks the directory first and the Git root and normalized origin after local discovery. Git metadata is cached for 15 seconds. The provider runs Git with argument arrays and a restricted environment. There is no shell interpolation or Git fetch.

`Visibility` accepts HTTPS, SCP-style SSH and ssh://git@ URLs for github.com. It reconstructs a new URL from validated components. The anonymous [GitHub repository endpoint](https://docs.github.com/en/rest/repos/repos#get-a-repository) must return HTTP 200, a matching full name, a Boolean false private flag and public visibility. The ephemeral client disables credential and cookie storage, redirects and URL caching. A background refresh starts near positive expiry. Late responses populate only the requested slug's cache. The current session is selected again before publication.

`Presence` serializes a small set of typed fields. Text is capped at 128 UTF-8 bytes per line on character boundaries. A disabled project also suppresses the button. The project name and Git branch can still identify a private project when display is enabled.

`Discord` follows the [Discord RPC protocol](https://docs.discord.com/developers/topics/rpc). It verifies socket and peer ownership, performs a version-one handshake, waits for READY, and pairs SET_ACTIVITY responses by nonce. It handles partial frames, PING and disconnects. Failed writes close the socket. Retry delays grow from five to sixty seconds. An unchanged payload produces no update. Clearing sends a null activity before disconnect where possible.

## Platform boundary

The macOS adapter consists of libproc, Unix sockets, Dispatch sources, NSWorkspace events and `LaunchAgent.swift`. The latter generates the plist with the installed executable's absolute path and current Codex home. No LaunchAgent template needs manual substitution. The Windows build is a separate Go implementation that shares the config schema and Discord wire format. It uses ReadDirectoryChangesW on the session tree and Restart Manager to identify processes holding each candidate file. It checks user ownership of Codex processes and the Discord pipe server. A per-user Run entry starts the GUI-subsystem executable at sign-in. A named event requests a graceful stop. Unlike the macOS implementation, wake recovery relies on elapsed time and IPC disconnects. The two parsers have separate tests and need coordinated maintenance. Linux needs process discovery and service and power event integration. Keep parsing, selection, configuration, privacy, GitHub validation and frame encoding independent of those changes.

## Verification

Run `./scripts/test.sh` from the checkout. The tests use temporary Git repositories, synthetic records, injected HTTP responses and an isolated Unix socket. They exercise wake and sleep handlers without suspending the machine. No desktop Discord session is used by these tests.

For a live acceptance check, configure a dedicated application and use disposable projects with harmless names. Run `doctor` while starting a desktop task, then a CLI task. Compare both source preferences. Switch branches, restart Discord, complete a task and check Idle after the timeout. Confirm that a blocked selection clears the card. Check public links from another profile. Sleep and wake the Mac, then close both Codex clients and verify that no card remains. Keep private repository tests offline unless you intend to disclose their slugs to GitHub.

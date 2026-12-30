package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	folder   = filepath.Join(os.Getenv("LOCALAPPDATA"), "CodexRPC")
	exePath  = filepath.Join(folder, "codex-rpc.exe")
	settings = filepath.Join(folder, "config.json")
	logFile  = filepath.Join(folder, "service.log")
	event    = windows.StringToUTF16Ptr(`Local\CodexDiscordRPC.Stop`)
	box      = windows.NewLazySystemDLL("user32.dll").NewProc("MessageBoxW")
)

const runKey = `Software\Microsoft\Windows\CurrentVersion\Run`

func message(s string, flags uintptr) uintptr {
	body, _ := windows.UTF16PtrFromString(s)
	title := windows.StringToUTF16Ptr("Codex Discord RPC")
	result, _, _ := box.Call(0, uintptr(unsafe.Pointer(body)), uintptr(unsafe.Pointer(title)), flags)
	return result
}
func logLine(line string) {
	if i, e := os.Stat(logFile); e == nil && i.Size() > 262144 {
		os.Rename(logFile, logFile+".1")
	}
	f, e := os.OpenFile(logFile, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if e == nil {
		defer f.Close()
		fmt.Fprintln(f, time.Now().UTC().Format(time.RFC3339), line)
	}
}
func running() bool {
	h, e := windows.OpenEvent(windows.SYNCHRONIZE, false, event)
	if e != nil {
		return false
	}
	windows.CloseHandle(h)
	return true
}
func stop() bool {
	h, e := windows.OpenEvent(windows.EVENT_MODIFY_STATE, false, event)
	if e == nil {
		windows.SetEvent(h)
		windows.CloseHandle(h)
	}
	for i := 0; i < 150 && running(); i++ {
		time.Sleep(100 * time.Millisecond)
	}
	return !running()
}
func start() bool {
	if running() {
		return true
	}
	cmd := exec.Command(exePath, "daemon")
	if cmd.Start() != nil {
		return false
	}
	cmd.Process.Release()
	for i := 0; i < 40; i++ {
		if running() {
			return true
		}
		time.Sleep(100 * time.Millisecond)
	}
	return false
}
func login(enabled bool) bool {
	k, _, e := registry.CreateKey(registry.CURRENT_USER, runKey, registry.SET_VALUE)
	if e != nil {
		return false
	}
	defer k.Close()
	if enabled {
		return k.SetStringValue("CodexDiscordRPC", `"`+exePath+`" daemon`) == nil
	}
	e = k.DeleteValue("CodexDiscordRPC")
	return e == nil || e == registry.ErrNotExist
}
func install(src string) string {
	data, e := os.ReadFile(settings)
	fresh := os.IsNotExist(e)
	if fresh {
		data, e = os.ReadFile(filepath.Join(filepath.Dir(src), "config.json"))
	}
	if _, ok := decodeConfig(data); e != nil || !ok {
		return "Set applicationID in config.json and check the settings before installing."
	}
	if message("Install for this account and start at sign-in?\n\nThe default settings show project and branch names, even in private repositories. Edit config.json before installation to hide them. Existing settings are preserved.", 0x24) != 6 {
		return ""
	}
	if !stop() {
		return "Close the existing service and retry."
	}
	if os.MkdirAll(folder, 0700) != nil {
		return "Cannot create the installation directory."
	}
	if fresh && os.WriteFile(settings, data, 0600) != nil {
		return "Cannot write config.json."
	}
	if !strings.EqualFold(src, exePath) {
		bytes, e := os.ReadFile(src)
		if e != nil || os.WriteFile(exePath+".new", bytes, 0700) != nil || os.Rename(exePath+".new", exePath) != nil {
			return "Could not install codex-rpc.exe. Close the previous instance and retry."
		}
	}
	if !login(true) || !start() {
		return "Startup failed. Check config.json and service.log under %LOCALAPPDATA%\\CodexRPC."
	}
	return "Installed and running. Start a local Codex task with Discord open.\n\nSettings: " + settings
}
func main() {
	command := "install"
	if len(os.Args) > 1 {
		command = os.Args[1]
	}
	src, _ := os.Executable()
	if len(os.Args) == 1 && strings.EqualFold(src, exePath) {
		command = "doctor"
	}
	data, _ := os.ReadFile(settings)
	c, valid := decodeConfig(data)
	result := ""
	switch command {
	case "install":
		result = install(src)
	case "uninstall":
		if !stop() || !login(false) {
			result = "Could not stop the agent or remove startup."
			break
		}
		if !strings.EqualFold(src, exePath) {
			if e := os.Remove(exePath); e != nil && !os.IsNotExist(e) {
				result = "Remove the executable from " + folder
				break
			}
			result = "Uninstalled. Settings and logs remain in " + folder
		} else {
			result = "Stopped and removed startup. You can now delete " + folder
		}
	case "hook":
		hook()
	case "daemon":
		if !valid {
			logLine("Invalid config.json.")
			return
		}
		h, e := windows.CreateEvent(nil, 1, 0, event)
		if e != nil {
			return
		}
		defer windows.CloseHandle(h)
		done := make(chan struct{})
		go func() { windows.WaitForSingleObject(h, windows.INFINITE); close(done) }()
		serve(c, done)
	case "doctor", "status":
		if command == "doctor" {
			pipe := dial()
			if pipe != nil {
				pipe.Close()
			}
			result = fmt.Sprintf("Config valid: %t\nCodex processes: %d\nDiscord IPC reachable: %t\n", valid, len(processes()), pipe != nil)
		}
		result += fmt.Sprintf("Running: %t\nSettings: %s", running(), settings)
	case "start", "restart":
		if !valid {
			result = "Check " + settings
			break
		}
		if command == "restart" && !stop() {
			result = "Could not stop the running service."
			break
		}
		if !start() {
			result = "Service failed to start."
		}
	case "stop":
		if !stop() {
			result = "Could not stop the running service."
		}
	case "config", "logs":
		file := settings
		if command == "logs" {
			file = logFile
		}
		if exec.Command(filepath.Join(os.Getenv("SystemRoot"), "System32", "notepad.exe"), file).Start() != nil {
			result = file
		}
	default:
		result = "Commands: install, uninstall, start, stop, restart, config, status, logs, doctor."
	}
	if result != "" {
		message(result, 0x40)
	}
}

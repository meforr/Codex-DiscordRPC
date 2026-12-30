package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
	"unsafe"

	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"
)

func TestDesktopIdle(t *testing.T) {
	if !desktopImage(`C:\Program Files\WindowsApps\OpenAI.Codex_26.12_x64__example\app\ChatGPT.exe`) ||
		desktopImage(`C:\Program Files\WindowsApps\OpenAI.ChatGPT_26.12_x64__example\app\ChatGPT.exe`) {
		t.Fatal("package detection")
	}
	c := example(t)
	now := time.Now()
	if _, ok := selectActivity(nil, c, now, true); ok {
		t.Fatal("fallback must be opt-in")
	}
	c.ShowWhenOpen = true
	list := []session{{ID: "active", Last: now, Cwd: `C:\private`, Model: "old", State: working, profile: 1}}
	if s, ok := selectActivity(list, c, now, true); !ok || s.ID != "active" {
		t.Fatal("active session must take priority")
	}
	later := now.Add(time.Duration(c.IdleSeconds) * time.Second)
	if _, ok := selectActivity(list, c, later, false); ok {
		t.Fatal("clear status after exit")
	}
	for _, sessions := range [][]session{nil, list} {
		s, ok := selectActivity(sessions, c, later, true)
		a := presence(s, metadata{}, c, "")
		if !ok || s.profile != -1 || a["details"] != "Idle" || a["assets"] == nil || len(a) != 2 {
			t.Fatalf("unexpected desktop idle activity: %v", a)
		}
	}
}

func TestSessionDirs(t *testing.T) {
	t.Setenv("CODEX_HOME", `C:\from-launcher`)
	c := example(t)
	if !slices.Equal(sessionDirs(c), []string{`C:\from-launcher\sessions`}) {
		t.Fatal("CODEX_HOME fallback")
	}
	c.CodexHomes = []string{"C:/primary", `c:\PRIMARY\`, "D:/second"}
	data, _ := json.Marshal(c)
	c, ok := decodeConfig(data)
	if !ok || !slices.Equal(sessionDirs(c), []string{`C:\primary\sessions`, `D:\second\sessions`}) {
		t.Fatal("explicit homes should override the launcher and ignore duplicates")
	}
	for _, invalid := range []string{"", "relative", `\\server\share`} {
		c.CodexHomes = []string{invalid}
		data, _ := json.Marshal(c)
		if _, ok := decodeConfig(data); ok {
			t.Fatal("accepted invalid home", invalid)
		}
	}
}

func TestActiveProfileSwitch(t *testing.T) {
	c := example(t)
	c.CodexHomes = []string{t.TempDir(), t.TempDir()}
	dirs := sessionDirs(c)
	ids := map[uint32]bool{uint32(os.Getpid()): true}
	now := time.Now().UTC().Truncate(time.Second)
	p := pool{}
	var files []*os.File
	for i, dir := range dirs {
		if err := os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
		f, err := os.Create(filepath.Join(dir, "rollout-same-name.jsonl"))
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		files = append(files, f)
		meta := strings.Replace(header, "12345678-", fmt.Sprintf("%08d-", i+1), 1)
		if _, err := fmt.Fprintln(f, meta); err != nil {
			t.Fatal(err)
		}
		// Force startup through the open-file path even on a freshly created file.
		p.scan(dir, i, 0, ids)
	}
	event := func(i, sec int, kind string) {
		t.Helper()
		_, err := fmt.Fprintf(files[i], `{"timestamp":"%s","type":"event_msg","payload":{"type":"%s"}}`+"\n", now.Add(time.Duration(sec)*time.Second).Format(time.RFC3339), kind)
		if err != nil {
			t.Fatal(err)
		}
	}
	check := func(want int) {
		t.Helper()
		list := p.sessions(c, ids)
		s, ok := selectSession(list, c, now)
		if len(list) != 2 || !ok || s.profile != want {
			t.Fatalf("sessions=%d, selected=%d ok=%v, want=%d", len(list), s.profile, ok, want)
		}
	}
	event(0, -6, "task_started")
	event(1, -5, "task_complete")
	check(0)
	event(1, -4, "task_started")
	check(1)
	event(1, -3, "task_complete")
	check(0)
	event(0, -2, "task_complete")
	event(1, -1, "task_started")
	check(1)
	if _, ok := selectSession(p.sessions(c, ids), c, now.Add(time.Hour)); ok {
		t.Fatal("open but inactive sessions should expire")
	}
}

func TestNativeDiscovery(t *testing.T) {
	if unsafe.Sizeof(rmInfo{}) != 668 {
		t.Fatalf("RM_PROCESS_INFO: %d bytes", unsafe.Sizeof(rmInfo{}))
	}
	f, e := os.Create(filepath.Join(t.TempDir(), "rollout-test.jsonl"))
	if e != nil {
		t.Fatal(e)
	}
	defer f.Close()
	pid := uint32(os.Getpid())
	if _, ok := ownProcess(pid); !ok {
		t.Fatal("process owner")
	}
	if owner(f.Name(), map[uint32]bool{pid: true}) != pid {
		t.Fatal("Restart Manager did not find the open file")
	}
}
func TestNamedPipe(t *testing.T) {
	path := `\\.\pipe\codex-rpc-local-test-` + time.Now().Format("150405.000000")
	listener, e := winio.ListenPipe(path, nil)
	if e != nil {
		t.Fatal(e)
	}
	defer listener.Close()
	go func() {
		c, e := listener.Accept()
		if e == nil {
			defer c.Close()
			var b [1]byte
			c.Read(b[:])
		}
	}()
	c, e := winio.DialPipe(path, nil)
	if e != nil {
		t.Fatal(e)
	}
	defer c.Close()
	var pid uint32
	fd := c.(interface{ Fd() uintptr }).Fd()
	if windows.GetNamedPipeServerProcessId(windows.Handle(fd), &pid) != nil || pid != uint32(os.Getpid()) {
		t.Fatal("pipe peer")
	}
}

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"
)

func dial() net.Conn {
	for i := 0; i < 10; i++ {
		timeout := 150 * time.Millisecond
		pipe, e := winio.DialPipe(fmt.Sprintf(`\\.\pipe\discord-ipc-%d`, i), &timeout)
		if e != nil {
			continue
		}
		var pid uint32
		fd, ok := pipe.(interface{ Fd() uintptr })
		if ok && windows.GetNamedPipeServerProcessId(windows.Handle(fd.Fd()), &pid) == nil {
			if name, ok := ownProcess(pid); ok && (name == "discord.exe" || name == "discordptb.exe" || name == "discordcanary.exe") {
				return pipe
			}
		}
		pipe.Close()
	}
	return nil
}

func git(cwd string) metadata {
	g := metadata{Root: cwd}
	program, e := exec.LookPath("git.exe")
	if e != nil {
		return g
	}
	run := func(args ...string) string {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		cmd := exec.CommandContext(ctx, program, append([]string{"-C", cwd}, args...)...)
		cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
		cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0", "GIT_OPTIONAL_LOCKS=0")
		b, e := cmd.Output()
		if e != nil || len(b) > 8192 {
			return ""
		}
		return strings.TrimRight(string(b), "\r\n")
	}
	if root := run("rev-parse", "--show-toplevel"); localPath(root) {
		g.Root = root
		g.Branch = run("symbolic-ref", "--short", "HEAD")
		g.Slug = slug(run("remote", "get-url", "origin"))
	}
	return g
}

func hookFile(id string) string { return filepath.Join(folder, "hook-"+id+".json") }

type hookState struct {
	State string
	Date  time.Time
}

func hook() {
	var h struct {
		ID    string `json:"session_id"`
		Event string `json:"hook_event_name"`
		Tool  string `json:"tool_name"`
	}
	if json.NewDecoder(io.LimitReader(os.Stdin, 8<<20)).Decode(&h) != nil || !uuid.MatchString(h.ID) {
		return
	}
	state := working
	switch h.Event {
	case "PermissionRequest":
		state = approval
	case "Stop", "Interrupt":
		state = idle
	case "PreToolUse":
		if h.Tool == "apply_patch" {
			state = editing
		} else if h.Tool == "Bash" {
			state = executing
		}
	case "PostToolUse":
	default:
		return
	}
	data, _ := json.Marshal(hookState{state, time.Now()})
	os.WriteFile(hookFile(h.ID), data, 0600)
}
func applyHook(s session) session {
	var h hookState
	if s.ID == "" {
		return s
	}
	b, e := os.ReadFile(hookFile(s.ID))
	if e == nil && json.Unmarshal(b, &h) == nil && h.Date.After(s.Last) {
		switch h.State {
		case working, idle, approval, executing, editing:
			s.Last = h.Date
			s.State = h.State
		}
	} else if e == nil {
		os.Remove(hookFile(s.ID))
	}
	return s
}

type cached struct {
	name    string
	ok      bool
	expires time.Time
}

var diagnostic = filepath.Join(folder, "diagnostic.txt")

type service struct {
	phase   string
	summary string

	cfg                                config
	files                              pool
	conn                               *client
	cwd                                string
	profiles                           int
	meta                               metadata
	nextGit, nextSend, retry, previous time.Time
	backoff                            time.Duration
	cache                              map[string]cached
	checking                           string
	results                            chan cached
}

func (s *service) report() {
	text := s.summary + "\nStatus: " + s.phase
	if old, _ := os.ReadFile(diagnostic); string(old) != text {
		os.WriteFile(diagnostic, []byte(text), 0600)
	}
}
func (s *service) clear() {
	if s.conn != nil {
		if s.conn.last != nil {
			s.conn.publish(nil)
		}
		s.conn.Close()
		s.conn = nil
	}
}
func (s *service) failed() {
	if s.conn != nil {
		s.conn.Close()
		s.conn = nil
	}
	s.backoff = min(time.Minute, max(5*time.Second, s.backoff*2))
	s.retry = time.Now().Add(s.backoff)
	logLine("Discord unavailable or request rejected. Retrying.")
}
func selectActivity(list []session, cfg config, now time.Time, desktop bool) (session, bool) {
	current, ok := selectSession(list, cfg, now)
	if !ok && cfg.ShowWhenOpen && desktop {
		return session{State: idle, Desktop: true, profile: -1}, true
	}
	return current, ok
}

func (s *service) tick() {
	now := time.Now()
	if now.Sub(s.previous) > 30*time.Second || now.Before(s.previous) {
		s.clear()
		s.cache = map[string]cached{}
		s.retry = time.Time{}
		s.nextGit = time.Time{}
		s.nextSend = time.Time{}
	}
	s.previous = now
	ids, desktop := discover(s.cfg.ShowWhenOpen)
	list := s.files.sessions(s.cfg, ids)
	current, ok := selectActivity(list, s.cfg, now, desktop)
	counts := make([]int, s.profiles)
	for _, item := range list {
		counts[item.profile]++
	}
	selected := 0
	if ok {
		selected = current.profile + 1
	}
	s.summary = fmt.Sprintf("Codex processes: %d\nTracked files: %d\nDetected sessions: %d\nSessions by profile: %v\nSelected profile: %d\nDesktop idle fallback: %t", len(ids), len(s.files), len(list), counts, selected, ok && selected == 0)
	defer s.report()
	if !ok {
		s.phase = "No recent local session. Start a Codex task."
		s.clear()
		return
	}
	if blocked(current, metadata{Root: current.Cwd}, s.cfg) {
		s.phase = "Project blocked"
		s.clear()
		return
	}
	if now.Before(s.retry) {
		return
	}
	if s.conn == nil {
		pipe := dial()
		if pipe == nil {
			s.phase = "Discord desktop pipe unavailable"
			s.failed()
			return
		}
		s.phase = "Discord handshake failed"
		conn, e := connect(pipe, s.cfg.ApplicationID)
		if e != nil {
			s.failed()
			return
		}
		s.conn = conn
		s.phase = "Connected to Discord"
	}
	if current.Cwd == "" {
		s.cwd, s.meta = "", metadata{}
	} else if s.cwd != current.Cwd || !now.Before(s.nextGit) {
		s.cwd = current.Cwd
		s.meta = git(s.cwd)
		s.nextGit = now.Add(15 * time.Second)
	}
	if blocked(current, s.meta, s.cfg) {
		s.phase = "Project blocked"
		s.clear()
		return
	}
	confirmed := ""
	name := s.meta.Slug
	if s.cfg.Show.Project && s.cfg.GithubButton && name != "" && safe(filepath.Base(s.meta.Root)) != "" {
		v := s.cache[name]
		if v.ok && now.Before(v.expires) {
			confirmed = name
		}
		if s.checking == "" && (!now.Before(v.expires) || v.ok && v.expires.Sub(now) < 15*time.Second) {
			s.checking = name
			go func() {
				ok := lookup(context.Background(), name)
				ttl := 10 * time.Minute
				if ok {
					ttl = 2 * time.Minute
				}
				s.results <- cached{name, ok, time.Now().Add(ttl)}
			}()
		}
	}
	a := presence(current, s.meta, s.cfg, confirmed)
	data, _ := json.Marshal(a)
	if bytes.Equal(s.conn.last, data) {
		s.phase = "Discord acknowledged SET_ACTIVITY"
		return
	}
	if bytes.Contains(s.conn.last, []byte(`"buttons"`)) && (confirmed == "" || !bytes.Contains(s.conn.last, []byte("https://github.com/"+confirmed+`"`))) {
		if s.conn.publish(nil) != nil {
			s.failed()
			return
		}
	}
	if time.Now().Before(s.nextSend) {
		s.phase = "Waiting for update interval."
		return
	}
	if s.conn.publish(a) != nil {
		s.phase = "Discord did not acknowledge SET_ACTIVITY"
		s.failed()
		return
	}
	s.phase = "Discord acknowledged SET_ACTIVITY"
	if s.cfg.LogLevel == "debug" {
		logLine("Discord acknowledged SET_ACTIVITY.")
	}
	s.nextSend = time.Now().Add(time.Duration(s.cfg.UpdateSeconds) * time.Second)
	s.backoff = 0
}
func serve(c config, stop <-chan struct{}) {
	dirs := sessionDirs(c)
	if !localPath(dirs[0]) {
		logLine("Use a local CODEX_HOME.")
		return
	}
	s := service{cfg: c, files: pool{}, profiles: len(dirs), results: make(chan cached, 1)}
	defer s.clear()
	if c.LogLevel != "error" {
		logLine("Started.")
	}
	changed := make(chan change, 256)
	for i, dir := range dirs {
		go watch(dir, i, changed)
	}
	s.tick()
	timer := time.NewTicker(5 * time.Second)
	defer timer.Stop()
	var debounce <-chan time.Time
	for {
		var lost <-chan struct{}
		if s.conn != nil {
			lost = s.conn.closed
		}
		select {
		case <-stop:
			return
		case <-lost:
			s.phase = "Discord disconnected"
			s.report()
			s.failed()
		case result := <-s.results:
			s.cache[result.name] = result
			s.checking = ""
			s.tick()
		case event := <-changed:
			if event.file == "" {
				s.files.scan(dirs[event.profile], event.profile, time.Duration(c.IdleSeconds)*time.Second, processes())
			} else {
				if s.files[event.file] == nil {
					s.files.add(event.file, event.profile)
					s.files[event.file].size = 0
				}
			}
			if debounce == nil {
				debounce = time.After(500 * time.Millisecond)
			}
		case <-debounce:
			debounce = nil
			s.tick()
		case <-timer.C:
			s.tick()
		}
	}
}

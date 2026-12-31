package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
	"unicode/utf8"
)

func example(t *testing.T) config {
	t.Helper()
	data, err := os.ReadFile("../config.example.json")
	if err != nil {
		t.Fatal(err)
	}
	c, ok := decodeConfig([]byte(strings.Replace(string(data), `"applicationID" : ""`, `"applicationID" : "123456789012345678"`, 1)))
	if !ok || !c.Show.Project || !c.Show.Logo {
		t.Fatal("example settings")
	}
	return c
}

const header = `{"timestamp":"2026-01-01T00:00:00Z","type":"session_meta","payload":{"id":"12345678-0000-0000-0000-123456789012","timestamp":"2026-01-01T00:00:00Z","cwd":"C:\\work\\Project","source":"vscode","base_instructions":"PRIVATE"}}`
const turn = `{"timestamp":"2026-01-01T00:00:01Z","type":"turn_context","payload":{"model":"gpt-5.4","effort":"high"}}`

func TestRollouts(t *testing.T) {
	for _, source := range []string{"cli", "exec", "vscode"} {
		var r tail
		r.accept([]byte(strings.Replace(header, "vscode", source, 1)))
		if r.ID == "" || r.Desktop != (source == "vscode") || r.Model != "" {
			t.Fatal(source)
		}
		r.accept([]byte(turn))
		if r.Model != "gpt-5.4" || r.Effort != "high" || r.State != working {
			t.Fatal("turn")
		}
		for _, test := range []struct{ kind, name, expected string }{
			{"reasoning", "", thinking}, {"function_call", "exec_command", executing}, {"function_call_output", "", working}, {"custom_tool_call", "apply_patch", editing}, {"custom_tool_call_output", "", working},
		} {
			r.accept([]byte(fmt.Sprintf(`{"timestamp":"2026-01-01T00:00:02Z","type":"response_item","payload":{"type":"%s","name":"%s","arguments":"PRIVATE","call_id":"c"}}`, test.kind, test.name)))
			if r.State != test.expected {
				t.Fatal(test)
			}
		}
		r.accept([]byte(`{"timestamp":"2026-01-01T00:00:03Z","type":"event_msg","payload":{"type":"task_complete"}}`))
		if r.State != idle {
			t.Fatal("not idle")
		}
	}
}
func TestPartialAndLarge(t *testing.T) {
	file := filepath.Join(t.TempDir(), "rollout-test.jsonl")
	var r tail
	for _, data := range []string{header, header + "\n" + turn + "\n", header + "\n" + turn + "\n" + strings.Repeat("x", 3*chunk) + "\n", ""} {
		if err := os.WriteFile(file, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		if r.update(file) != (len(data) > len(header)) || len(data) > len(header) && r.Model != "gpt-5.4" {
			t.Fatal(len(data))
		}
	}
}
func TestSelection(t *testing.T) {
	c := example(t)
	now := time.Now()
	a := session{ID: "a", Last: now, Desktop: true, State: idle}
	b := session{ID: "b", Last: now.Add(-time.Second), State: working}
	for strategy, id := range map[string]string{"activeFirst": "b", "latest": "a", "appFirst": "a", "cliFirst": "b"} {
		c.Strategy = strategy
		if s, ok := selectSession([]session{a, b}, c, now); !ok || s.ID != id {
			t.Fatal(strategy)
		}
	}
	if _, ok := selectSession([]session{a, b}, c, now.Add(time.Hour)); ok {
		t.Fatal("stale")
	}
}
func TestPrivacy(t *testing.T) {
	c := example(t)
	c.GithubButton = true
	var r tail
	r.accept([]byte(header))
	r.accept([]byte(turn))
	g := metadata{r.Cwd, "feature/demo", "org/Project"}
	a := presence(r.session, g, c, "")
	if a["details"] != "Working on Project" || a["state"] != "GPT-5.4 · High · feature/demo" || a["buttons"] != nil {
		t.Fatal(a)
	}
	if presence(r.session, g, c, g.Slug)["buttons"] == nil {
		t.Fatal("button missing")
	}
	for _, key := range []string{"project", `C:\work`, "org/project"} {
		c.Blacklist = []string{key}
		if presence(r.session, g, c, g.Slug) != nil {
			t.Fatal(key)
		}
	}
	c.Blacklist = nil
	c.Show = fields{}
	if len(presence(r.session, g, c, g.Slug)) != 0 {
		t.Fatal("hidden fields")
	}
	for _, value := range []string{`C:\work\repo`, "sk-example", "github_pat_test", "abc\nxyz", "https://github.com/x/y"} {
		if safe(value) != "" {
			t.Fatal("unsafe name")
		}
	}
	if s := fit(strings.Repeat("字", 100)); len(s) > 128 || !utf8.ValidString(s) {
		t.Fatal("truncation")
	}
	if _, ok := decodeConfig([]byte("{}")); ok {
		t.Fatal("invalid configuration")
	}
}
func TestVisibility(t *testing.T) {
	if slug("git@github.com:org/demo.git") != "org/demo" || slug("https://user:token@github.com/org/demo") != "" {
		t.Fatal("origin")
	}
	for body, expected := range map[string]bool{
		`{"private":false,"full_name":"org/demo","visibility":"public"}`:   true,
		`{"private":true,"full_name":"org/demo","visibility":"private"}`:   false,
		`{"private":false,"visibility":"public","full_name":"other/demo"}`: false,
		`{}`: false,
	} {
		if public(200, strings.NewReader(body), "org/demo") != expected || public(404, strings.NewReader(body), "org/demo") {
			t.Fatal(body)
		}
	}
}
func TestProtocol(t *testing.T) {
	local, peer := net.Pipe()
	defer peer.Close()
	peer.SetDeadline(time.Now().Add(5 * time.Second))
	go func() {
		defer peer.Close()
		for i := 0; i < 3; i++ {
			var h [8]byte
			if _, e := io.ReadFull(peer, h[:]); e != nil {
				return
			}
			data := make([]byte, binary.LittleEndian.Uint32(h[4:]))
			if _, e := io.ReadFull(peer, data); e != nil {
				return
			}
			var msg struct {
				Cmd, Nonce string
				Args       struct{ Activity map[string]any }
			}
			if json.Unmarshal(data, &msg) != nil {
				return
			}
			response := []byte(`{"evt":"READY"}`)
			if i > 0 {
				if msg.Cmd != "SET_ACTIVITY" || (msg.Args.Activity == nil) != (i == 2) {
					return
				}
				response = []byte(fmt.Sprintf(`{"cmd":"SET_ACTIVITY","nonce":"%s"}`, msg.Nonce))
			}
			binary.LittleEndian.PutUint32(h[:], 1)
			binary.LittleEndian.PutUint32(h[4:], uint32(len(response)))
			peer.Write(h[:])
			peer.Write(response)
		}
	}()
	c, e := connect(local, "123456789012345678")
	if e != nil {
		t.Fatal(e)
	}
	if c.publish(map[string]any{"details": "Working"}) != nil || c.publish(nil) != nil {
		t.Fatal("activity or clear")
	}
	select {
	case <-c.closed:
	case <-time.After(time.Second):
		t.Fatal("disconnect")
	}
}

func TestLiveWriter(t *testing.T) {
	now := time.Now()
	ids := map[uint32]bool{5: true}
	if !liveWriter(ids, ids, now.Add(time.Minute), now) || liveWriter(ids, ids, now, now) || liveWriter(ids, map[uint32]bool{6: true}, now.Add(time.Minute), now) || liveWriter(nil, ids, now.Add(time.Minute), now) {
		t.Fatal("stale writer")
	}
}

func TestLongIdle(t *testing.T) {
	c := example(t)
	now := time.Now()
	old := session{ID: "old", Cwd: "C:/Project", State: working, Last: now.Add(-24 * time.Hour), Start: now.Add(-25 * time.Hour)}
	s, ok := selectActivity([]session{old}, c, now, false)
	if !ok || s.State != idle || s.Start != old.Start || s.Cwd != old.Cwd {
		t.Fatal("lost open thread")
	}
	if _, ok := selectActivity(nil, c, now, false); ok {
		t.Fatal("exit")
	}
	c.Blacklist = []string{"Project"}
	if presence(s, metadata{Root: s.Cwd}, c, "") != nil {
		t.Fatal("blacklist bypass")
	}
	if _, ok := selectActivity(nil, c, now, true); ok {
		t.Fatal("unknown desktop with blacklist")
	}
	c.ShowWhenOpen = false
	if _, ok := selectActivity([]session{old}, c, now, true); ok {
		t.Fatal("timeout disabled")
	}
}

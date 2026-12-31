package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"io"
	"os"
	"strings"
	"time"
)

const (
	working   = "Working"
	thinking  = "Thinking"
	editing   = "Editing files"
	executing = "Executing commands"
	approval  = "Waiting for approval"
	idle      = "Idle"
	chunk     = 1 << 20
)

type session struct {
	ID, Cwd, Model, Effort, State string
	profile                       int
	Desktop                       bool
	Start, Last                   time.Time
}

// No prompt, command line, patch or output fields are decoded.
type record struct {
	Timestamp time.Time
	Type      string
	Payload   struct {
		ID, Cwd, Type, Model, Effort, Name string
		CallID                             string `json:"call_id"`
		Source                             json.RawMessage
		Timestamp                          time.Time
		Item                               struct{ Type string }
	}
}

type tail struct {
	session
	offset  int64
	pending map[string]string
	discard bool
}

func (t *tail) accept(line []byte) {
	var r record
	if json.Unmarshal(line, &r) != nil || r.Timestamp.IsZero() {
		return
	}
	p := r.Payload
	p.Cwd = strings.TrimPrefix(p.Cwd, `\\?\`)
	if r.Type == "session_meta" {
		var source string
		if json.Unmarshal(p.Source, &source) != nil || (source != "cli" && source != "exec" && source != "vscode") || !uuid.MatchString(p.ID) || !localPath(p.Cwd) {
			return
		}
		t.session = session{ID: p.ID, Cwd: p.Cwd, Start: p.Timestamp, Last: r.Timestamp, Desktop: source == "vscode", State: idle}
		t.pending = make(map[string]string)
		return
	}
	if t.ID == "" {
		return
	}
	switch r.Type {
	case "turn_context":
		t.Model, t.Effort, t.State = p.Model, p.Effort, working
		if localPath(p.Cwd) {
			t.Cwd = p.Cwd
		}
	case "token_usage_record":
		if t.Model == "" {
			t.Model = p.Model
		}
		return
	case "event_msg":
		switch p.Type {
		case "task_started":
			clear(t.pending)
			t.Model, t.Effort, t.State = "", "", working
		case "turn_aborted", "task_complete":
			clear(t.pending)
			t.State = idle
		case "item_completed":
			t.State = working
			if p.Item.Type == "Reasoning" {
				t.State = thinking
			}
		default:
			return
		}
	case "response_item":
		switch p.Type {
		case "reasoning":
			t.State = thinking
		case "message", "agent_message":
			t.State = working
		case "function_call", "custom_tool_call":
			t.State = working
			switch p.Name {
			case "apply_patch":
				t.State = editing
			case "exec_command", "shell", "shell_command", "write_stdin":
				t.State = executing
			}
			if p.CallID != "" {
				t.pending[p.CallID] = t.State
			}
		case "function_call_output", "custom_tool_call_output":
			delete(t.pending, p.CallID)
			t.State = working
		default:
			return
		}
	default:
		return
	}
	for _, state := range t.pending {
		if state == editing {
			t.State = editing
			break
		}
		if state == executing {
			t.State = executing
		}
	}
	t.Last = r.Timestamp
}

func (t *tail) update(path string) bool {
	f, err := os.Open(path)
	if err != nil {
		return false
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return false
	}
	end := info.Size()
	if end < t.offset || end-t.offset > 2*chunk {
		*t = tail{}
		if end > 2*chunk {
			head, _ := io.ReadAll(io.LimitReader(f, chunk))
			if i := bytes.IndexByte(head, '\n'); i >= 0 {
				t.accept(head[:i])
			}
			t.offset = end - chunk
			// Recover context when attaching midway through a long turn.
			start := max(int64(0), end-9*chunk)
			data, _ := io.ReadAll(io.NewSectionReader(f, start, end-start))
			for len(data) > 0 {
				i := bytes.LastIndex(data, []byte(`"turn_context"`))
				if i < 0 {
					break
				}
				left := bytes.LastIndexByte(data[:i], '\n') + 1
				right := bytes.IndexByte(data[i:], '\n')
				if right >= 0 && i+right-left <= chunk {
					var context record
					line := data[left : i+right]
					if json.Unmarshal(line, &context) == nil && context.Type == "turn_context" {
						t.accept(line)
						break
					}
				}
				data = data[:left]
			}
			t.discard = true
		}
	}
	if end == t.offset {
		return t.ID != ""
	}
	reader := bufio.NewReaderSize(io.NewSectionReader(f, t.offset, end-t.offset), min(chunk, int(end-t.offset)+1))
	for {
		line, err := reader.ReadSlice('\n')
		if err == io.EOF {
			break
		}
		if err != nil && err != bufio.ErrBufferFull {
			return false
		}
		t.offset += int64(len(line))
		if err == bufio.ErrBufferFull {
			t.discard = true
			continue
		}
		if !t.discard {
			t.accept(line)
		}
		t.discard = false
	}
	return t.ID != ""
}

func selectSession(list []session, c config, now time.Time) (session, bool) {
	rank := func(s session) bool {
		switch c.Strategy {
		case "appFirst":
			return s.Desktop
		case "cliFirst":
			return !s.Desktop
		case "activeFirst":
			return s.State != idle
		}
		return false
	}
	var best session
	for _, s := range list {
		age := now.Sub(s.Last)
		if s.ID == "" || age < -5*time.Second || age >= time.Duration(c.IdleSeconds)*time.Second {
			continue
		}
		if best.ID == "" || rank(s) && !rank(best) || rank(s) == rank(best) && (s.Last.After(best.Last) || s.Last.Equal(best.Last) && strings.Compare(s.ID, best.ID) > 0) {
			best = s
		}
	}
	return best, best.ID != ""
}

func liveWriter(seen, current map[uint32]bool, until, now time.Time) bool {
	if !now.Before(until) {
		return false
	}
	for pid := range seen {
		if current[pid] {
			return true
		}
	}
	return false
}

// Recent turns always take priority over open, inactive threads.
func selectActivity(list []session, c config, now time.Time, desktop bool) (session, bool) {
	if current, ok := selectSession(list, c, now); ok || !c.ShowWhenOpen {
		return current, ok
	}
	var last session
	for _, item := range list {
		if item.ID != "" && item.Last.After(last.Last) && !item.Last.After(now) {
			last = item
		}
	}
	if last.ID != "" {
		last.State = idle
		return last, true
	}
	if desktop && len(c.Blacklist) == 0 {
		return session{State: idle, Desktop: true, profile: -1}, true
	}
	return session{}, false
}

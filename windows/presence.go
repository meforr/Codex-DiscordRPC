package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"path"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

var (
	uuid      = regexp.MustCompile("(?i)^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$")
	local     = regexp.MustCompile(`^[a-zA-Z]:[\\/]`)
	label     = regexp.MustCompile(`^[\pL\pM\pN_. +()-]+$`)
	sensitive = regexp.MustCompile(`(?i)(^sk-|gh[pousr]_|github_pat_|AKIA|xox[baprs]-|token|password|secret|api[-_]?key|[a-z0-9]{32,})`)
	github    = regexp.MustCompile(`^(https://github\.com/|git@github\.com:|ssh://git@github\.com/)([a-zA-Z0-9][a-zA-Z0-9-]{0,38}/[a-zA-Z0-9_.-]{1,104})$`)
	appID     = regexp.MustCompile(`^[1-9][0-9]{16,19}$`)
)

type fields struct{ Project, Model, Effort, Branch, Elapsed, Logo, Activity bool }
type config struct {
	ApplicationID              string   `json:"applicationID"`
	CodexHomes                 []string `json:"codexHomes,omitempty"`
	Show                       fields
	Blacklist                  []string
	UpdateSeconds, IdleSeconds int
	Strategy, LogLevel         string
	GithubButton               bool
	ShowWhenOpen               bool `json:"showWhenOpen"`
}

func decodeConfig(data []byte) (config, bool) {
	c := config{ShowWhenOpen: true}
	if json.Unmarshal(data, &c) != nil {
		return c, false
	}
	_, err := strconv.ParseUint(c.ApplicationID, 10, 64)
	switch c.Strategy {
	case "latest", "activeFirst", "appFirst", "cliFirst":
	default:
		return c, false
	}
	switch c.LogLevel {
	case "debug", "info", "error":
	default:
		return c, false
	}
	for _, k := range c.Blacklist {
		if strings.TrimSpace(k) == "" {
			return c, false
		}
	}
	for _, h := range c.CodexHomes {
		if !localPath(h) {
			return c, false
		}
	}
	return c, err == nil && appID.MatchString(c.ApplicationID) && c.Blacklist != nil && c.UpdateSeconds >= 5 && c.UpdateSeconds <= 300 && c.IdleSeconds >= 10 && c.IdleSeconds <= 86400
}

func localPath(s string) bool { return local.MatchString(s) && !strings.ContainsRune(s, 0) }
func clean(s string) string   { return path.Clean(strings.ReplaceAll(s, `\`, "/")) }
func safe(s string) string {
	if len(s) > 256 || !label.MatchString(s) || sensitive.MatchString(s) || strings.TrimSpace(s) == "" {
		return ""
	}
	return s
}
func slug(raw string) string {
	m := github.FindStringSubmatch(raw)
	if m == nil {
		return ""
	}
	name := strings.TrimSuffix(m[2], ".git")
	owner, repo, _ := strings.Cut(name, "/")
	if repo == "." || repo == ".." || len(repo) > 100 || safe(owner) == "" || safe(repo) == "" {
		return ""
	}
	return name
}

type metadata struct{ Root, Branch, Slug string }

func blocked(s session, g metadata, c config) bool {
	for _, key := range c.Blacklist {
		k := strings.ToLower(clean(strings.TrimSpace(key)))
		for _, name := range []string{s.Cwd, g.Root} {
			v := strings.ToLower(clean(name))
			if path.Base(v) == k || v == k || strings.HasPrefix(v, k+"/") {
				return true
			}
		}
		if g.Slug != "" && (strings.EqualFold(k, g.Slug) || strings.EqualFold(k, path.Base(g.Slug))) {
			return true
		}
	}
	return false
}

func fit(s string) string {
	if len(s) < 2 {
		return ""
	}
	if len(s) <= 128 {
		return s
	}
	s = s[:125]
	for !utf8.ValidString(s) {
		s = s[:len(s)-1]
	}
	return s + "…"
}
func presence(s session, g metadata, c config, confirmed string) map[string]any {
	if blocked(s, g, c) {
		return nil
	}
	a := map[string]any{}
	title, project := "", ""
	if c.Show.Activity {
		title = s.State
	}
	if c.Show.Project && g.Root != "" {
		project = safe(path.Base(clean(g.Root)))
	}
	if title != "" && project != "" {
		if title == working {
			title += " on "
		} else {
			title += " · "
		}
	}
	if text := fit(title + project); text != "" {
		a["details"] = text
	}
	var parts []string
	if c.Show.Model && safe(s.Model) != "" && !strings.Contains(s.Model, " ") {
		model := s.Model
		if strings.HasPrefix(model, "gpt-") {
			model = "GPT-" + model[4:]
		}
		parts = append(parts, model)
	}
	if c.Show.Effort {
		switch s.Effort {
		case "none", "minimal", "low", "medium", "high", "xhigh":
			parts = append(parts, strings.ToUpper(s.Effort[:1])+s.Effort[1:])
		}
	}
	if c.Show.Branch && len(g.Branch) <= 256 {
		valid := true
		for _, v := range strings.Split(g.Branch, "/") {
			if safe(v) == "" || v == ".." {
				valid = false
			}
		}
		if valid {
			parts = append(parts, g.Branch)
		}
	}
	if text := fit(strings.Join(parts, " · ")); text != "" {
		a["state"] = text
	}
	if c.Show.Logo {
		a["assets"] = map[string]string{"large_image": "codex", "large_text": "Codex"}
	}
	if c.Show.Elapsed && s.Start.Unix() > 0 && !s.Start.After(s.Last) {
		a["timestamps"] = map[string]int64{"start": s.Start.Unix()}
	}
	if c.GithubButton && project != "" && confirmed != "" && confirmed == g.Slug && slug("https://github.com/"+confirmed) == confirmed {
		a["buttons"] = []map[string]string{{"label": "View on GitHub", "url": "https://github.com/" + confirmed}}
	}
	return a
}

func public(code int, r io.Reader, name string) bool {
	var v struct {
		Private    *bool
		Visibility string
		Name       string `json:"full_name"`
	}
	return code == 200 && json.NewDecoder(io.LimitReader(r, 1<<20)).Decode(&v) == nil && v.Private != nil && !*v.Private && v.Visibility == "public" && strings.EqualFold(v.Name, name)
}
func lookup(ctx context.Context, name string) bool {
	client := http.Client{Timeout: 6 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	req, err := http.NewRequestWithContext(ctx, "GET", "https://api.github.com/repos/"+name, nil)
	if err != nil {
		return false
	}
	req.Header.Set("User-Agent", "Codex-DiscordRPC")
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return public(resp.StatusCode, resp.Body, name)
}

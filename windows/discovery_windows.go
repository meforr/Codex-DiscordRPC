package main

import (
	"encoding/binary"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

func ownProcess(pid uint32) (string, bool) {
	path, ok := ownProcessPath(pid)
	if !ok {
		return "", false
	}
	return filepath.Base(path), true
}

func ownProcessPath(pid uint32) (string, bool) {
	h, e := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if e != nil {
		return "", false
	}
	defer windows.CloseHandle(h)
	var token windows.Token
	if windows.OpenProcessToken(h, windows.TOKEN_QUERY, &token) != nil {
		return "", false
	}
	defer token.Close()
	user, e := token.GetTokenUser()
	if e != nil {
		return "", false
	}
	me, e := windows.GetCurrentProcessToken().GetTokenUser()
	if e != nil || !user.User.Sid.Equals(me.User.Sid) {
		return "", false
	}
	var buf [32768]uint16
	n := uint32(len(buf))
	if windows.QueryFullProcessImageName(h, 0, &buf[0], &n) != nil {
		return "", false
	}
	return strings.ToLower(windows.UTF16ToString(buf[:n])), true
}

func processes() map[uint32]bool {
	ids, _ := discover(false)
	return ids
}

func desktopImage(path string) bool {
	dir := filepath.Dir(strings.ToLower(path))
	return strings.EqualFold(filepath.Base(path), "chatgpt.exe") &&
		filepath.Base(dir) == "app" && strings.HasPrefix(filepath.Base(filepath.Dir(dir)), "openai.codex_")
}

func discover(checkDesktop bool) (map[uint32]bool, bool) {
	ids := map[uint32]bool{}
	desktop := false
	snap, e := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if e != nil {
		return ids, false
	}
	defer windows.CloseHandle(snap)
	var p windows.ProcessEntry32
	p.Size = uint32(unsafe.Sizeof(p))
	for e = windows.Process32First(snap, &p); e == nil; e = windows.Process32Next(snap, &p) {
		name := strings.ToLower(windows.UTF16ToString(p.ExeFile[:]))
		if checkDesktop && !desktop && name == "chatgpt.exe" {
			path, ok := ownProcessPath(p.ProcessID)
			desktop = ok && desktopImage(path)
		}
		if name == "codex.exe" || strings.HasPrefix(name, "codex-") && strings.HasSuffix(name, "-windows-msvc.exe") {
			if real, ok := ownProcess(p.ProcessID); ok && real == name {
				ids[p.ProcessID] = true
			}
		}
	}
	return ids, desktop
}

// Restart Manager is used exclusively to list processes holding a rollout.
// No restart or shutdown functions are called.
var (
	rm       = windows.NewLazySystemDLL("rstrtmgr.dll")
	begin    = rm.NewProc("RmStartSession")
	register = rm.NewProc("RmRegisterResources")
	holders  = rm.NewProc("RmGetList")
	finish   = rm.NewProc("RmEndSession")
)

type rmInfo struct {
	PID                                uint32
	Started                            windows.Filetime
	App                                [256]uint16
	Service                            [64]uint16
	Kind, Status, Session, Restartable uint32
}

func owner(file string, ids map[uint32]bool) uint32 {
	name, e := windows.UTF16PtrFromString(file)
	if e != nil {
		return 0
	}
	var handle uint32
	var key [33]uint16
	rc, _, _ := begin.Call(uintptr(unsafe.Pointer(&handle)), 0, uintptr(unsafe.Pointer(&key[0])))
	if rc != 0 {
		return 0
	}
	defer finish.Call(uintptr(handle))
	rc, _, _ = register.Call(uintptr(handle), 1, uintptr(unsafe.Pointer(&name)), 0, 0, 0, 0)
	if rc != 0 {
		return 0
	}
	var info [32]rmInfo
	count := uint32(len(info))
	var needed, reason uint32
	rc, _, _ = holders.Call(uintptr(handle), uintptr(unsafe.Pointer(&needed)), uintptr(unsafe.Pointer(&count)), uintptr(unsafe.Pointer(&info[0])), uintptr(unsafe.Pointer(&reason)))
	if rc == 0 {
		for _, p := range info[:count] {
			if ids[p.PID] {
				return p.PID
			}
		}
	}
	return 0
}

func home() string {
	if v := os.Getenv("CODEX_HOME"); v != "" {
		return v
	}
	h, _ := os.UserHomeDir()
	return filepath.Join(h, ".codex")
}

func sessionDirs(c config) []string {
	homes := c.CodexHomes
	if len(homes) == 0 {
		homes = []string{home()}
	}
	var dirs []string
	seen := map[string]bool{}
	for _, h := range homes {
		dir := filepath.Join(h, "sessions")
		key := strings.ToLower(dir)
		if !seen[key] {
			seen[key] = true
			dirs = append(dirs, dir)
		}
	}
	return dirs
}

func rollout(name string) bool {
	return strings.HasPrefix(filepath.Base(name), "rollout-") && strings.HasSuffix(name, ".jsonl")
}

type change struct {
	profile int
	file    string // Empty requests a rescan of this profile only.
}

// A tree notification can cover resumed threads in any date directory.
func watch(dir string, profile int, events chan<- change) {
	for {
		name, e := windows.UTF16PtrFromString(dir)
		if e != nil {
			return
		}
		h, e := windows.CreateFile(name, windows.FILE_LIST_DIRECTORY, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS, 0)
		if e != nil {
			time.Sleep(5 * time.Second)
			continue
		}
		events <- change{profile: profile}
		var buf [32768]byte
		for {
			var n uint32
			if windows.ReadDirectoryChanges(h, &buf[0], uint32(len(buf)), true, windows.FILE_NOTIFY_CHANGE_FILE_NAME|windows.FILE_NOTIFY_CHANGE_LAST_WRITE|windows.FILE_NOTIFY_CHANGE_SIZE, &n, nil, 0) != nil {
				break
			}
			if n == 0 {
				events <- change{profile: profile}
				continue
			}
			for b := buf[:n]; len(b) >= 12; {
				next := binary.LittleEndian.Uint32(b)
				size := binary.LittleEndian.Uint32(b[8:])
				if size > uint32(len(b)-12) {
					break
				}
				file := windows.UTF16ToString(unsafe.Slice((*uint16)(unsafe.Pointer(&b[12])), size/2))
				if filepath.IsLocal(file) && rollout(file) {
					events <- change{profile, filepath.Join(dir, file)}
				}
				if next < 12 || next >= uint32(len(b)) {
					break
				}
				b = b[next:]
			}
		}
		windows.CloseHandle(h)
		time.Sleep(time.Second)
	}
}

type candidate struct {
	root int
	tail
	pid       uint32
	checked   time.Time
	liveUntil time.Time
	size      int64
	livePIDs  map[uint32]bool
}
type pool map[string]*candidate

func (p pool) add(name string, profile int) {
	if p[name] == nil {
		p[name] = &candidate{size: -1, root: profile}
	}
}

// NTFS can leave LastWriteTime unchanged for the lifetime of a writer.
// On startup, also consider older open rollouts without parsing closed history
// or starting a Restart Manager session for every historical file.
func openByCodex(path string, ids map[uint32]bool) bool {
	const fileProcessIdsUsingFileInformation = 47
	name, err := windows.UTF16PtrFromString(path)
	if err != nil || len(ids) == 0 {
		return false
	}
	h, err := windows.CreateFile(name, windows.FILE_READ_ATTRIBUTES, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return false
	}
	defer windows.CloseHandle(h)
	var status windows.IO_STATUS_BLOCK
	var info struct {
		count uint32
		pids  [64]uintptr
	}
	if windows.NtQueryInformationFile(h, &status, (*byte)(unsafe.Pointer(&info)), uint32(unsafe.Sizeof(info)), fileProcessIdsUsingFileInformation) != nil {
		return false
	}
	for _, pid := range info.pids[:min(int(info.count), len(info.pids))] {
		if ids[uint32(pid)] {
			return true
		}
	}
	return false
}

func (p pool) scan(dir string, profile int, age time.Duration, ids map[uint32]bool) {
	filepath.WalkDir(dir, func(name string, d fs.DirEntry, err error) error {
		if err == nil && !d.IsDir() && d.Type().IsRegular() && rollout(name) {
			if i, e := d.Info(); e == nil && (time.Since(i.ModTime()) < age || openByCodex(name, ids)) {
				p.add(name, profile)
			}
		}
		return nil
	})
}
func (p pool) sessions(c config, ids map[uint32]bool) []session {
	var list []session
	age := time.Duration(c.IdleSeconds) * time.Second
	for file, item := range p {
		info, e := os.Lstat(file)
		if e != nil || !info.Mode().IsRegular() {
			delete(p, file)
			continue
		}
		size := info.Size()
		grew := item.size >= 0 && size > item.size
		item.size = size
		if len(ids) == 0 {
			item.pid = 0
			item.livePIDs = nil
			continue
		}
		if item.pid != 0 && !ids[item.pid] {
			item.pid = 0
			item.livePIDs = nil
			item.checked = time.Time{}
		}
		if time.Since(item.checked) > 30*time.Second {
			item.pid = owner(file, ids)
			item.checked = time.Now()
		}
		// Windows can defer last-write timestamps until a handle closes.
		// Only fall back to fresh, growing transcripts observed with Codex running.
		held := item.pid != 0 || openByCodex(file, ids)
		if !held && !grew && !liveWriter(item.livePIDs, ids, item.liveUntil, time.Now()) {
			if time.Since(info.ModTime()) > age {
				delete(p, file)
			}
			continue
		}
		previous := item.Last
		if !item.update(file) {
			continue
		}
		if grew && item.Last.After(previous) && time.Since(item.Last) < 15*time.Second {
			item.livePIDs = ids
			item.liveUntil = time.Now().Add(min(age, 60*time.Second))
		}
		if held || liveWriter(item.livePIDs, ids, item.liveUntil, time.Now()) {
			s := applyHook(item.session)
			s.profile = item.root
			list = append(list, s)
		}
	}
	return list
}

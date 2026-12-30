package main

import (
	"github.com/Microsoft/go-winio"
	"golang.org/x/sys/windows"
	"os"
	"path/filepath"
	"testing"
	"time"
	"unsafe"
)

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

package main

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"strconv"
	"sync"
	"time"
)

var errIPC = errors.New("Discord IPC unavailable or request rejected")

type client struct {
	net.Conn
	mu     sync.Mutex
	closed chan struct{}
	ack    chan string
	seq    int
	last   []byte
}

func (c *client) frame(op uint32, data []byte) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	b := make([]byte, 8, len(data)+8)
	binary.LittleEndian.PutUint32(b, op)
	binary.LittleEndian.PutUint32(b[4:], uint32(len(data)))
	c.SetWriteDeadline(time.Now().Add(2 * time.Second))
	_, err := io.Copy(c.Conn, bytes.NewReader(append(b, data...)))
	return err
}
func (c *client) read() {
	defer close(c.closed)
	defer close(c.ack)
	defer c.Close()
	for {
		var header [8]byte
		if _, e := io.ReadFull(c.Conn, header[:]); e != nil {
			return
		}
		n := binary.LittleEndian.Uint32(header[4:])
		if n > 1<<20 {
			return
		}
		b := make([]byte, n)
		if _, e := io.ReadFull(c.Conn, b); e != nil {
			return
		}
		switch binary.LittleEndian.Uint32(header[:]) {
		case 3:
			if c.frame(4, b) != nil {
				return
			}
			continue
		case 4:
			continue
		case 1:
		default:
			return
		}
		var reply struct{ Evt, Cmd, Nonce string }
		if json.Unmarshal(b, &reply) != nil || reply.Evt == "ERROR" {
			return
		}
		switch {
		case reply.Evt == "READY":
			reply.Nonce = "ready"
		case reply.Cmd != "SET_ACTIVITY":
			continue
		}
		select {
		case c.ack <- reply.Nonce:
		default:
			return
		}
	}
}
func (c *client) request(op uint32, body any, nonce string) error {
	b, e := json.Marshal(body)
	if e != nil || c.frame(op, b) != nil {
		return errIPC
	}
	select {
	case id := <-c.ack:
		if id == nonce {
			return nil
		}
	case <-time.After(4 * time.Second):
	}
	return errIPC
}
func connect(pipe net.Conn, id string) (*client, error) {
	c := &client{Conn: pipe, closed: make(chan struct{}), ack: make(chan string, 1)}
	go c.read()
	if c.request(0, map[string]any{"v": 1, "client_id": id}, "ready") != nil {
		c.Close()
		return nil, errIPC
	}
	return c, nil
}
func (c *client) publish(a map[string]any) error {
	c.seq++
	nonce := strconv.Itoa(c.seq)
	args := map[string]any{"pid": os.Getpid(), "activity": a}
	err := c.request(1, map[string]any{"cmd": "SET_ACTIVITY", "args": args, "nonce": nonce}, nonce)
	if err == nil {
		c.last, _ = json.Marshal(a)
	}
	return err
}

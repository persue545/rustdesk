package main

import (
	"context"
	"encoding/json"
	"fmt"
	"html"
	"local/router/common"
	"local/router/gatewayproxy"
	"log"
	"maps"
	"net"
	"net/http"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"sync"
	"sync/atomic"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"time"
)

var kinds = []string{"v4", "v6", "relay"}

func endpoint(key string) string {
	addr, err := netip.ParseAddr(os.Getenv(key))
	if err != nil || !netip.MustParsePrefix("100.64.0.0/10").Contains(addr) {
		log.Fatalf("set %s to a Tailscale IPv4 address", key)
	}
	return addr.String()
}

var pad, host string

var login = regexp.MustCompile("https://login[.]tailscale[.]com/a/[A-Za-z0-9_-]+")
var mu sync.Mutex
var ips = map[string]string{}
var path net.PacketConn
var pathKind string
var remote net.Addr
var epoch uint64
var last time.Time
var interested time.Time
var forwards atomic.Int32
var padAddr netip.Addr

func authorized(a net.Addr) bool {
	u, ok := a.(*net.UDPAddr)
	return ok && u != nil && u.AddrPort().Addr().Unmap() == padAddr
}

// A control listener can disappear when Windows rebinds the Tailscale
// address. Recover that listener independently of active TCP streams.
func retryListener(name string, run func() error) {
	delay := time.Second
	for {
		started := time.Now()
		err := run()
		if err == nil || err == http.ErrServerClosed {
			return
		}
		if time.Since(started) >= time.Minute {
			delay = time.Second
		}
		log.Printf("%s: %v, retrying in %v", name, err, delay)
		time.Sleep(delay)
		delay = min(delay*2, 30*time.Second)
	}
}

// Probes and video share a socket. A stalled write on the previous path
// must not block the only outgoing packet loop after a handoff. Refresh
// the deadline in batches to avoid allocating a timer for every packet.
type boundedSocket struct {
	net.PacketConn
	writeMu  sync.Mutex
	deadline time.Time
}

func (s *boundedSocket) WriteTo(p []byte, a net.Addr) (int, error) {
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	now := time.Now()
	if s.deadline.Sub(now) < 125*time.Millisecond {
		next := now.Add(250 * time.Millisecond)
		if err := s.SetWriteDeadline(next); err != nil {
			return 0, err
		}
		s.deadline = next
	}
	return s.PacketConn.WriteTo(p, a)
}

// Owned by common.Out's single reader. WriteTo consumes the slice before
// returning, so only a new epoch needs a new frame header.
type outputFrame struct {
	epoch       uint64
	buf         [common.Header + common.MTU]byte
	initialized bool
}

func (f *outputFrame) packet(n uint64, p []byte) []byte {
	if !f.initialized || n != f.epoch {
		copy(f.buf[:], common.Frame('D', n, nil))
		f.initialized, f.epoch = true, n
	}
	copy(f.buf[common.Header:], p)
	return f.buf[:common.Header+len(p)]
}

// Retain the epoch on loss to reject stale traffic from other routes.
func releasePath(s net.PacketConn) {
	mu.Lock()
	defer mu.Unlock()
	if path == s {
		path, remote = nil, nil
	}
}

func acceptPath(k string, s net.PacketConn, a net.Addr, num uint64, now time.Time) bool {
	mu.Lock()
	defer mu.Unlock()
	if num > epoch || now.Sub(last) > time.Minute || (num == epoch && path == nil && k == pathKind) {
		path, pathKind, epoch = s, k, num
	}
	if num != epoch || path != s {
		return false
	}
	last, remote = now, a
	return true
}

func main() {
	pad, host = endpoint("DISPLAY_PAD"), endpoint("DISPLAY_HOST")
	if pad == host {
		log.Fatal("DISPLAY_PAD and DISPLAY_HOST must be different")
	}
	padAddr = netip.MustParseAddr(pad)
	gatewayproxy.Install()
	root := filepath.Join(os.Getenv("LOCALAPPDATA"), "RustDeskRouteGateway")
	if len(os.Args) == 3 && os.Args[1] == "--state-dir" {
		root = os.Args[2]
	}
	if err := os.MkdirAll(root, 0700); err != nil {
		log.Fatal(err)
	}
	dev, stack, e := common.Stack(common.Host)
	if e != nil {
		log.Fatal(e)
	}
	go retryListener("desktop", func() error {
		l, e := stack.ListenTCPAddrPort(netip.AddrPortFrom(common.Host, 21118))
		if e != nil {
			return e
		}
		defer l.Close()
		for {
			c, e := l.Accept()
			if e != nil {
				return e
			}
			go func() {
				b, e := net.DialTimeout("tcp", host+":21118", 3*time.Second)
				if e != nil {
					c.Close()
					return
				}
				forwards.Add(1)
				defer forwards.Add(-1)
				common.Pipe(c, b)
			}()
		}
	})
	var frame outputFrame
	go common.Out(dev, func(p []byte) {
		mu.Lock()
		s, a, n := path, remote, epoch
		mu.Unlock()
		if s != nil && len(p) <= common.MTU {
			s.WriteTo(frame.packet(n, p), a)
		}
	})
	startNode := func(i int, k string) error {
		dir := filepath.Join(root, k)
		os.MkdirAll(dir, 0700)
		page := filepath.Join(root, k+".html")
		srv := &tsnet.Server{Dir: dir, Hostname: "rd-path-" + k, Port: uint16(41371 + i), UserLogf: func(f string, a ...any) {
			if u := login.FindString(fmt.Sprintf(f, a...)); u != "" {
				os.WriteFile(page, []byte("<meta charset=utf-8><a href=\""+html.EscapeString(u)+"\">在 Tailscale 授权 rd-path-"+k+"</a>"), 0600)
			}
		}}
		defer srv.Close()
		// Bound the initial state wait only, never a connected session.
		startup, cancelStartup := context.WithTimeout(context.Background(), 3*time.Minute)
		st, e := srv.Up(startup)
		cancelStartup()
		if e != nil {
			return fmt.Errorf("Up: %w", e)
		}
		os.Remove(page)
		var ip netip.Addr
		for _, a := range st.TailscaleIPs {
			if a.Is4() {
				ip = a
				break
			}
		}
		socket, e := srv.ListenPacket("udp4", netip.AddrPortFrom(ip, common.Port).String())
		if e != nil {
			return fmt.Errorf("Listen: %w", e)
		}
		s := &boundedSocket{PacketConn: socket}
		defer s.Close()
		mu.Lock()
		ips[k] = ip.String()
		mu.Unlock()
		if k != "relay" {
			nodeCtx, stop := context.WithCancel(context.Background())
			done := make(chan struct{})
			defer func() { stop(); <-done }()
			go func() {
				defer close(done)
				ticker := time.NewTicker(10 * time.Second)
				defer ticker.Stop()
				lc, e := srv.LocalClient()
				if e != nil {
					return
				}
				for {
					mu.Lock()
					active := time.Since(interested) < time.Minute || time.Since(last) < time.Minute
					mu.Unlock()
					if active {
						ctx, cancel := context.WithTimeout(nodeCtx, 2*time.Second)
						lc.Ping(ctx, padAddr, tailcfg.PingDisco)
						cancel()
					}
					select {
					case <-nodeCtx.Done():
						return
					case <-ticker.C:
					}
				}
			}()
		}
		defer func() {
			releasePath(s)
			mu.Lock()
			delete(ips, k)
			mu.Unlock()
		}()
		buf := make([]byte, 2048)
		for {
			n, a, e := s.ReadFrom(buf)
			if e != nil {
				return e
			}
			if !authorized(a) {
				continue
			}
			kind, num, data, ok := common.Parse(buf[:n])
			if !ok {
				continue
			}
			switch kind {
			case 'P':
				if len(data) == 0 {
					s.WriteTo(common.Frame('R', num, nil), a)
				}
			case 'S', 'D':
				if kind == 'D' && !common.ValidTCP(data, common.Pad, common.Host) {
					continue
				}
				accepted := acceptPath(k, s, a, num, time.Now())
				if accepted && kind == 'D' {
					// The in-process netstack copies this packet synchronously.
					dev.Write([][]byte{data}, 0)
				}
			}
		}
	}
	for i, k := range kinds {
		go retryListener(k, func() error { return startNode(i, k) })
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/routes", func(w http.ResponseWriter, r *http.Request) {
		a, e := netip.ParseAddrPort(r.RemoteAddr)
		if e != nil || (a.Addr().String() != pad && a.Addr().String() != host) || r.Method != "GET" {
			http.Error(w, "Forbidden", 403)
			return
		}
		mu.Lock()
		directory := maps.Clone(ips)
		interested = time.Now()
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(directory)
	})
	// The display companion can confirm a live authenticated forwarded session.
	mux.HandleFunc("/active", func(w http.ResponseWriter, r *http.Request) {
		a, e := netip.ParseAddrPort(r.RemoteAddr)
		if e != nil || a.Addr().String() != host || r.Method != "GET" {
			http.Error(w, "Forbidden", 403)
			return
		}
		mu.Lock()
		recent := time.Since(last) < 8*time.Second
		mu.Unlock()
		if !recent || forwards.Load() == 0 {
			w.WriteHeader(404)
			return
		}
		fmt.Fprint(w, pad)
	})
	server := http.Server{Addr: host + ":41690", Handler: mux, ReadHeaderTimeout: 3 * time.Second, IdleTimeout: 5 * time.Second, WriteTimeout: 5 * time.Second}
	retryListener("control", func() error {
		listener, err := net.Listen("tcp4", server.Addr)
		if err != nil {
			return err
		}
		return server.Serve(listener)
	})
}

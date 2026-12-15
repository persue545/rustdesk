package main

import (
	"bufio"
	"bytes"
	"io"
	"local/router/common"
	"net"
	"net/http"
	"net/netip"
	"os"
	"testing"
	"testing/synctest"
	"time"
)

type stubConn struct {
	net.PacketConn
	id int
}

func TestRebind(t *testing.T) {
	a, b := &stubConn{id: 1}, &stubConn{id: 2}
	now := time.Now()
	defer func() { path = nil; remote = nil; epoch = 0; last = time.Time{}; pathKind = "" }()
	if !acceptPath("v4", a, nil, 8, now) {
		t.Fatal("initial")
	}
	releasePath(a)
	if path != nil || acceptPath("v4", b, nil, 7, now) || acceptPath("relay", b, nil, 8, now) {
		t.Fatal("stale takeover")
	}
	if !acceptPath("v4", b, nil, 8, now) {
		t.Fatal("same epoch recovery")
	}
	releasePath(a)
	if path != b || !acceptPath("relay", a, nil, 9, now) || acceptPath("v4", b, nil, 8, now) {
		t.Fatal("handoff")
	}
	if !acceptPath("v4", b, nil, 1, now.Add(61*time.Second)) {
		t.Fatal("idle expiry")
	}
}

func TestListenerRecovery(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		want := []int{0, 1, 2, 4, 8, 16, 30, 30, 1}
		previous := time.Now()
		attempt := 0
		retryListener("test", func() error {
			if got := time.Since(previous); got != time.Duration(want[attempt])*time.Second {
				t.Fatalf("attempt %d: delay %v", attempt, got)
			}
			attempt++
			if attempt == len(want) {
				return http.ErrServerClosed
			}
			if attempt == len(want)-1 {
				time.Sleep(2 * time.Minute)
			}
			previous = time.Now()
			return net.ErrClosed
		})
		if attempt != len(want) {
			t.Fatalf("stopped after %d attempts", attempt)
		}
	})
}

type singleListener struct {
	net.Listener
	conn net.Conn
}

func (l *singleListener) Accept() (net.Conn, error) {
	if l.conn == nil {
		return nil, net.ErrClosed
	}
	conn := l.conn
	l.conn = nil
	return conn, nil
}

func (*singleListener) Close() error   { return nil }
func (*singleListener) Addr() net.Addr { return &net.TCPAddr{} }

func TestControlRebindServesDirectory(t *testing.T) {
	// First accept fails, then the same HTTP server must work on the
	// replacement listener. Neither side opens a real network socket.
	synctest.Test(t, func(t *testing.T) {
		server := http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			io.WriteString(w, r.URL.Path)
		})}
		client, peer := net.Pipe()
		defer client.Close()
		defer peer.Close()
		done := make(chan struct{})
		defer func() {
			server.Close()
			<-done
		}()
		go func() {
			defer close(done)
			attempt := 0
			retryListener("control", func() error {
				attempt++
				l := &singleListener{}
				if attempt == 2 {
					l.conn = peer
				}
				return server.Serve(l)
			})
		}()
		synctest.Wait()
		start := time.Now()
		client.SetDeadline(start.Add(4 * time.Second))
		if _, err := io.WriteString(client, "GET /routes HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"); err != nil {
			t.Fatal(err)
		}
		resp, err := http.ReadResponse(bufio.NewReader(client), nil)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		data, err := io.ReadAll(resp.Body)
		if err != nil || string(data) != "/routes" {
			t.Fatalf("read %q, %v", data, err)
		}
		if time.Since(start) != time.Second {
			t.Fatalf("unexpected rebind delay %v", time.Since(start))
		}
	})
}

type stalledSocket struct {
	net.PacketConn
	deadline time.Time
	updates  int
	stall    bool
}

func (s *stalledSocket) SetWriteDeadline(t time.Time) error {
	s.deadline = t
	s.updates++
	return nil
}

func (s *stalledSocket) WriteTo(p []byte, a net.Addr) (int, error) {
	if s.stall {
		time.Sleep(time.Until(s.deadline))
		return 0, os.ErrDeadlineExceeded
	}
	return len(p), nil
}

func TestWriteStallThenRecovery(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		raw := &stalledSocket{stall: true}
		s := &boundedSocket{PacketConn: raw}
		start := time.Now()
		if _, err := s.WriteTo(nil, nil); err != os.ErrDeadlineExceeded || time.Since(start) != 250*time.Millisecond {
			t.Fatalf("stalled write elapsed %v, error %v", time.Since(start), err)
		}
		raw.stall = false
		for range 200 {
			if _, err := s.WriteTo(nil, nil); err != nil {
				t.Fatal(err)
			}
		}
		if raw.updates != 2 || !raw.deadline.After(time.Now()) {
			t.Fatalf("unexpected deadline refreshes: %d", raw.updates)
		}
	})
}

func TestOutputHandoff(t *testing.T) {
	var out outputFrame
	for i, n := range []uint64{0, 0, 1, 1, 7, 1} {
		payload := bytes.Repeat([]byte{byte(i)}, common.MTU-i*33)
		if !bytes.Equal(out.packet(n, payload), common.Frame('D', n, payload)) {
			t.Fatalf("wrong epoch or payload on packet %d", i)
		}
	}
}

func TestSender(t *testing.T) {
	if !authorized(&net.UDPAddr{IP: net.ParseIP(pad), Port: 1234}) ||
		!authorized(&net.UDPAddr{IP: net.ParseIP(pad).To4(), Port: 1234}) ||
		authorized(&net.UDPAddr{IP: net.ParseIP(host), Port: 1234}) ||
		authorized(nil) || authorized(&net.TCPAddr{IP: net.ParseIP(pad), Port: 1234}) {
		t.Fatal("unexpected source check")
	}
}

var benchmarkPacket []byte

func BenchmarkFrame(b *testing.B) {
	payload := make([]byte, common.MTU)
	b.Run("perPacket", func(b *testing.B) {
		for b.Loop() {
			benchmarkPacket = common.Frame('D', 3, payload)
		}
	})
	b.Run("perEpoch", func(b *testing.B) {
		var out outputFrame
		for b.Loop() {
			benchmarkPacket = out.packet(3, payload)
		}
	})
}

func BenchmarkSender(b *testing.B) {
	var a net.Addr = &net.UDPAddr{IP: net.ParseIP(pad), Port: 1234}
	b.Run("string", func(b *testing.B) {
		for b.Loop() {
			p, err := netip.ParseAddrPort(a.String())
			if err != nil || p.Addr().Unmap().String() != pad {
				b.Fatal("source mismatch")
			}
		}
	})
	b.Run("addr", func(b *testing.B) {
		for b.Loop() {
			if !authorized(a) {
				b.Fatal("source mismatch")
			}
		}
	})
}

func init() {
	pad, host = "100.64.0.2", "100.64.0.1"
	padAddr = netip.MustParseAddr(pad)
}

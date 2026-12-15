package common

import (
	"bytes"
	"context"
	"io"
	"net/netip"
	"sync/atomic"
	"testing"
	"time"
)

func TestEstablishedStreamSurvivesPathLoss(t *testing.T) {
	a, client, e := Stack(Pad)
	if e != nil {
		t.Fatal(e)
	}
	defer a.Close()
	b, server, e := Stack(Host)
	if e != nil {
		t.Fatal(e)
	}
	defer b.Close()
	dst := netip.AddrPortFrom(Host, 21118)
	ln, e := server.ListenTCPAddrPort(dst)
	if e != nil {
		t.Fatal(e)
	}
	defer ln.Close()
	var route atomic.Uint32
	var counts [3]atomic.Int32
	// Same inner TCP connection, with loss on one simulated outer path.
	forward := func(p []byte, src, dst netip.Addr, write func([][]byte, int) (int, error)) {
		k := route.Load()
		if k == 3 {
			return
		}
		counts[k].Add(1)
		frame := Frame('D', uint64(k+1), p)
		kind, _, data, ok := Parse(frame)
		if !ok || kind != 'D' || !ValidTCP(data, src, dst) {
			return
		}
		write([][]byte{data}, 0)
	}
	go Out(a, func(p []byte) { forward(p, Pad, Host, b.Write) })
	go Out(b, func(p []byte) { forward(p, Host, Pad, a.Write) })
	go func() {
		conn, e := ln.Accept()
		if e == nil {
			defer conn.Close()
			io.Copy(conn, conn)
		}
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	conn, e := client.DialContextTCPAddrPort(ctx, dst)
	if e != nil {
		t.Fatal(e)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(12 * time.Second))
	for i := 0; i < 3; i++ {
		payload := bytes.Repeat([]byte{byte(41 + i)}, 1<<14)
		if i > 0 {
			route.Store(3)
			time.AfterFunc(200*time.Millisecond, func() { route.Store(uint32(i)) })
		}
		if _, e := conn.Write(payload); e != nil {
			t.Fatal(e)
		}
		got := make([]byte, len(payload))
		if _, e := io.ReadFull(conn, got); e != nil || !bytes.Equal(payload, got) {
			t.Fatalf("path %d data lost: %v", i, e)
		}
	}
	for k := range counts {
		if counts[k].Load() == 0 {
			t.Fatal("path unused", k)
		}
	}
}

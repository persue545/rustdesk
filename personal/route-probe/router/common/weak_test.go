package common

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"net/netip"
	"sort"
	"sync"
	"testing"
	"time"
)

// Pace application records at 60 Hz. This measures transport, not rendering.
func TestImpairedStream(t *testing.T) {
	for _, profile := range []struct{ rtt, loss, blackout int }{{80, 0, 0}, {160, 151, 350}, {280, 97, 700}} {
		t.Run(fmt.Sprintf("rtt%d", profile.rtt), func(t *testing.T) {
			t.Parallel()
			a, client, err := Stack(Pad)
			if err != nil {
				t.Fatal(err)
			}
			defer a.Close()
			b, server, err := Stack(Host)
			if err != nil {
				t.Fatal(err)
			}
			defer b.Close()
			target := netip.AddrPortFrom(Host, 21118)
			ln, err := server.ListenTCPAddrPort(target)
			if err != nil {
				t.Fatal(err)
			}
			defer ln.Close()
			ctx, cancel := context.WithTimeout(context.Background(), 22*time.Second)
			var wg sync.WaitGroup
			defer func() { cancel(); wg.Wait() }()
			type packet struct {
				due  time.Time
				data []byte
			}
			start := time.Now()
			link := func(write func([][]byte, int) (int, error)) func([]byte) {
				q := make(chan packet, 2048)
				wg.Add(1)
				go func() {
					defer wg.Done()
					for {
						select {
						case <-ctx.Done():
							return
						case p := <-q:
							if d := time.Until(p.due); d > 0 {
								time.Sleep(d)
							}
							write([][]byte{p.data}, 0)
						}
					}
				}()
				n := 0
				return func(d []byte) {
					now := time.Now()
					age := now.Sub(start).Milliseconds()
					n++
					if (age >= 1400 && age < 1400+int64(profile.blackout)) || (profile.loss > 0 && n%profile.loss == 0) {
						return
					}
					select {
					case q <- packet{now.Add(time.Duration(profile.rtt/2) * time.Millisecond), bytes.Clone(d)}:
					case <-ctx.Done():
					}
				}
			}
			go Out(a, link(b.Write))
			go Out(b, link(a.Write))
			c, err := client.DialContextTCPAddrPort(ctx, target)
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			s, err := ln.Accept()
			if err != nil {
				t.Fatal(err)
			}
			defer s.Close()
			deadline, _ := ctx.Deadline()
			s.SetDeadline(deadline)
			c.SetDeadline(deadline)
			const count = 240
			const size = 4096
			sent := make(chan error, 1)
			go func() {
				origin := time.Now()
				for i := 0; i < count; i++ {
					time.Sleep(time.Until(origin.Add(time.Duration(i) * time.Second / 60)))
					p := bytes.Repeat([]byte{byte(i)}, size)
					binary.BigEndian.PutUint64(p, uint64(time.Since(start)))
					if _, err := s.Write(p); err != nil {
						sent <- err
						return
					}
				}
				sent <- nil
			}()
			delay := []int64{}
			var last time.Time
			var gap time.Duration
			p := make([]byte, size)
			for i := 0; i < count; i++ {
				if _, err := io.ReadFull(c, p); err != nil {
					t.Fatalf("record %d: %v", i, err)
				}
				now := time.Now()
				if !last.IsZero() {
					gap = max(gap, now.Sub(last))
				}
				last = now
				if !bytes.Equal(p[8:], bytes.Repeat([]byte{byte(i)}, size-8)) {
					t.Fatal("out of order or corrupt")
				}
				delay = append(delay, (now.Sub(start) - time.Duration(binary.BigEndian.Uint64(p))).Milliseconds())
			}
			if err := <-sent; err != nil {
				t.Fatal(err)
			}
			tail := delay[count-1]
			sort.Slice(delay, func(i, j int) bool { return delay[i] < delay[j] })
			t.Logf("records=%d median=%dms p95=%dms maxGap=%dms last=%dms", count, delay[count/2], delay[count*95/100], gap.Milliseconds(), tail)
		})
	}
}

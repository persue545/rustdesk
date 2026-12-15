package main

import (
	"errors"
	"local/router/common"
	"local/router/policy"
	"net"
	"testing"
	"testing/synctest"
	"time"
)

// One net.Pipe write carries one complete frame. Virtual time keeps timeouts
// and dial delays independent of host load and requires no network access.
func gateway(rtt func(uint64) time.Duration) net.Conn {
	socket, peer := net.Pipe()
	go func() {
		defer peer.Close()
		buf := make([]byte, 2048)
		for {
			n, err := peer.Read(buf)
			if err != nil {
				return
			}
			kind, id, _, ok := common.Parse(buf[:n])
			if !ok || kind != 'P' {
				continue
			}
			if d := rtt(id); d >= 0 {
				time.Sleep(d)
				peer.Write(common.Frame('R', id, nil))
			}
		}
	}()
	return socket
}

func closeLinks(c *client) {
	for _, edge := range c.edges {
		if edge != nil {
			edge.socket.Close()
			<-edge.done
		}
	}
}

func TestManualDialRecovery(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		c := &client{manual: 1, selector: policy.New()}
		defer closeLinks(c)
		c.dial[0] = func() (net.Conn, error) {
			t.Fatal("manual mode probed another route")
			return nil, nil
		}
		attempts := 0
		c.dial[1] = func() (net.Conn, error) {
			attempts++
			if attempts == 1 {
				return nil, errors.New("network unavailable")
			}
			return gateway(func(uint64) time.Duration { return 20 * time.Millisecond }), nil
		}
		c.tick()
		if c.active != nil {
			t.Fatal("failed dial marked ready")
		}
		c.tick()
		if c.active == nil || c.active != c.edges[1] || attempts != 2 {
			t.Fatal("manual route did not recover")
		}
		old, epoch := c.active, c.epoch
		old.socket.Close()
		<-old.done
		c.tick()
		if attempts != 3 || c.active == nil || c.active == old || c.epoch <= epoch {
			t.Fatal("reader failure did not replace socket and advance epoch")
		}
	})
}

func TestAutoRTTAndFailover(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		c := &client{manual: -1, selector: policy.New()}
		defer closeLinks(c)
		c.dial[0] = func() (net.Conn, error) {
			return gateway(func(uint64) time.Duration { return 70 * time.Millisecond }), nil
		}
		c.dial[1] = func() (net.Conn, error) {
			time.Sleep(100 * time.Millisecond)
			return gateway(func(id uint64) time.Duration {
				if id > 1 {
					return -1
				}
				return 15 * time.Millisecond
			}), nil
		}
		c.tick()
		if got := c.selector.Paths[1].Samples[0]; got != 15*time.Millisecond || c.active != c.edges[1] {
			t.Fatalf("dial delay affected path measurement, RTT %v", got)
		}
		first, epoch := c.active, c.epoch
		for range 2 {
			c.tick()
			if c.active != first || c.epoch != epoch {
				t.Fatal("switched on transient loss")
			}
		}
		c.tick()
		if c.active != c.edges[0] || c.epoch <= epoch {
			t.Fatal("did not switch on three misses")
		}
		epoch = c.epoch
		c.tick()
		<-first.done
		if c.edges[1] == first || c.edges[1] == nil || c.epoch != epoch {
			t.Fatal("standby redial failed or disrupted the active route")
		}
	})
}

func TestProbeRejectsStaleReplies(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		c := &client{manual: 0, selector: policy.New()}
		defer closeLinks(c)
		c.dial[0] = func() (net.Conn, error) {
			return gateway(func(uint64) time.Duration { return -1 }), nil
		}
		edge := c.connect(0)
		edge.replies <- reply{0, time.Now()}
		edge.replies <- reply{1, time.Now().Add(-time.Millisecond)}
		c.tick()
		if c.active != nil || c.selector.Paths[0].Samples[0] >= 0 {
			t.Fatal("stale reply counted as successful probe")
		}
	})
}

func TestBlockedProbeWrite(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		c := &client{manual: -1, selector: policy.New()}
		defer closeLinks(c)
		socket, peer := net.Pipe()
		defer peer.Close()
		c.dial[0] = func() (net.Conn, error) { return socket, nil }
		c.dial[1] = func() (net.Conn, error) {
			return gateway(func(uint64) time.Duration { return 30 * time.Millisecond }), nil
		}
		start := time.Now()
		c.tick()
		if c.active != c.edges[1] || time.Since(start) > probeTimeout {
			t.Fatal("blocked probe stalled selection of a healthy path")
		}
	})
}

package main

import (
	"bufio"
	"context"
	"fmt"
	"local/router/common"
	"local/router/policy"
	"log"
	"net"
	"net/netip"
	"os"
	"sync"
	"time"
)

var names = []string{"v4", "v6", "relay"}

const probeTimeout = 1800 * time.Millisecond

type reply struct {
	id uint64
	at time.Time
}

type link struct {
	socket  net.Conn
	replies chan reply
	done    chan struct{}
	misses  int
}
type client struct {
	dial     [3]func() (net.Conn, error)
	deliver  func([]byte)
	edges    [3]*link // Owned by the probe loop.
	mu       sync.RWMutex
	active   *link
	epoch    uint64
	ticket   uint64
	selector *policy.Selector
	manual   int
}

func (c *client) send(kind byte, data []byte) {
	c.mu.RLock()
	edge, epoch := c.active, c.epoch
	c.mu.RUnlock()
	if edge != nil {
		edge.socket.Write(common.Frame(kind, epoch, data))
	}
}

func (c *client) receive(edge *link) {
	defer close(edge.done)
	defer edge.socket.Close()
	buf := make([]byte, 2048)
	for {
		n, err := edge.socket.Read(buf)
		if err != nil {
			return
		}
		kind, num, p, ok := common.Parse(buf[:n])
		if !ok {
			continue
		}
		if kind == 'R' && len(p) == 0 {
			select {
			case edge.replies <- reply{num, time.Now()}:
			default:
			}
			continue
		}
		c.mu.RLock()
		active := c.active == edge && c.epoch == num
		c.mu.RUnlock()
		if active && kind == 'D' && common.ValidTCP(p, common.Host, common.Pad) {
			c.deliver(p)
		}
	}
}

// Retry failed dials and replace sockets stranded by a network change.
func (c *client) connect(i int) *link {
	if c.dial[i] == nil || (c.manual >= 0 && c.manual != i) {
		return nil
	}
	if edge := c.edges[i]; edge != nil {
		select {
		case <-edge.done:
		default:
			if edge.misses < 3 {
				return edge
			}
			edge.socket.Close()
		}
		c.edges[i] = nil
	}
	socket, err := c.dial[i]()
	if err != nil {
		return nil
	}
	edge := &link{socket: socket, replies: make(chan reply, 4), done: make(chan struct{})}
	c.edges[i] = edge
	go c.receive(edge)
	return edge
}

func (edge *link) probe(id uint64) time.Duration {
	packet := common.Frame('P', id, nil)
	// A blocked send must not hold up measurements on the other paths.
	edge.socket.SetWriteDeadline(time.Now().Add(probeTimeout))
	start := time.Now()
	if _, err := edge.socket.Write(packet); err != nil {
		edge.socket.Close()
		return -1
	}
	edge.socket.SetWriteDeadline(time.Time{})
	timer := time.NewTimer(time.Until(start.Add(probeTimeout)))
	defer timer.Stop()
	for {
		select {
		case <-edge.done:
			return -1
		case <-timer.C:
			return -1
		case r := <-edge.replies:
			if d := r.at.Sub(start); r.id == id && d >= 0 && d <= probeTimeout {
				return d
			}
		}
	}
}

func (c *client) tick() {
	c.ticket++
	id := c.ticket
	var g sync.WaitGroup
	var samples [3]time.Duration
	for i := range c.edges {
		samples[i] = -1
		edge := c.connect(i)
		if edge == nil {
			continue
		}
		g.Add(1)
		go func() {
			defer g.Done()
			samples[i] = edge.probe(id)
			if samples[i] < 0 {
				edge.misses++
			} else {
				edge.misses = 0
			}
		}()
	}
	g.Wait()
	for i := range samples {
		c.selector.Paths[i].Add(samples[i])
	}
	k := c.selector.Update(time.Now(), c.manual)
	if k < 0 {
		return
	}
	c.mu.Lock()
	if c.active != c.edges[k] {
		c.active = c.edges[k]
		c.epoch++
		if c.active != nil {
			fmt.Println("path", names[k])
		}
	}
	c.mu.Unlock()
	c.send('S', nil)
	if samples[k] < 0 {
		fmt.Println("health timeout")
	} else {
		fmt.Println("health ok")
	}
}

func main() {
	if len(os.Args) != 5 {
		log.Fatal("expected mode and three gateway IPs")
	}
	c := client{manual: -1, epoch: uint64(time.Now().UnixMicro()), selector: policy.New()}
	if os.Args[1] != "auto" {
		for i, k := range names {
			if k == os.Args[1] {
				c.manual = i
			}
		}
		if c.manual < 0 {
			log.Fatal("unknown mode")
		}
	}
	dev, stack, err := common.Stack(common.Pad)
	if err != nil {
		log.Fatal(err)
	}
	defer dev.Close()
	c.deliver = func(p []byte) {
		dev.Write([][]byte{append([]byte(nil), p...)}, 0)
	}
	for i, v := range os.Args[2:] {
		if v == "-" {
			continue
		}
		ip, e := netip.ParseAddr(v)
		if e != nil || !netip.MustParsePrefix("100.64.0.0/10").Contains(ip) {
			log.Fatal("invalid gateway IP")
		}
		addr := net.UDPAddrFromAddrPort(netip.AddrPortFrom(ip, common.Port))
		c.dial[i] = func() (net.Conn, error) {
			return net.DialUDP("udp4", nil, addr)
		}
	}
	// Parent owns the forwarding process. EOF also handles abrupt app termination.
	go func() {
		sc := bufio.NewScanner(os.Stdin)
		for sc.Scan() {
		}
		os.Exit(0)
	}()
	go common.Out(dev, func(p []byte) { c.send('D', p) })
	go func() {
		for {
			t := time.Now()
			c.tick()
			time.Sleep(time.Until(t.Add(2 * time.Second)))
		}
	}()
	deadline := time.Now().Add(9 * time.Second)
	for {
		c.mu.RLock()
		ready := c.active != nil
		c.mu.RUnlock()
		if ready {
			break
		}
		if time.Now().After(deadline) {
			log.Fatal("selected path unavailable")
		}
		time.Sleep(50 * time.Millisecond)
	}
	ln, e := net.Listen("tcp4", "127.0.0.1:42118")
	if e != nil {
		log.Fatal(e)
	}
	fmt.Println("ready", ln.Addr().String())
	for {
		a, e := ln.Accept()
		if e != nil {
			return
		}
		go func(a net.Conn) {
			ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
			defer cancel()
			b, e := stack.DialContextTCPAddrPort(ctx, netip.AddrPortFrom(common.Host, 21118))
			if e != nil {
				a.Close()
				return
			}
			common.Pipe(a, b)
		}(a)
	}
}

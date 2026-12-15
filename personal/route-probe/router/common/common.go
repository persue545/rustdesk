package common

import (
	"encoding/binary"
	"golang.zx2c4.com/wireguard/tun"
	"golang.zx2c4.com/wireguard/tun/netstack"
	"io"
	"net"
	"net/netip"
	"time"
)

const Port = 41370
const Header = 13
const MTU = 1150

var Host = netip.MustParseAddr("192.0.2.1")
var Pad = netip.MustParseAddr("192.0.2.2")

func Frame(kind byte, number uint64, data []byte) []byte {
	p := make([]byte, Header+len(data))
	copy(p, "RDP1")
	p[4] = kind
	binary.BigEndian.PutUint64(p[5:], number)
	copy(p[Header:], data)
	return p
}
func Parse(p []byte) (byte, uint64, []byte, bool) {
	if len(p) < Header || len(p) > Header+MTU || string(p[:4]) != "RDP1" {
		return 0, 0, nil, false
	}
	return p[4], binary.BigEndian.Uint64(p[5:]), p[Header:], true
}
func ValidTCP(p []byte, source, dest netip.Addr) bool {
	if len(p) < 40 || len(p) > MTU || p[0] != 0x45 || p[9] != 6 || int(binary.BigEndian.Uint16(p[2:4])) != len(p) {
		return false
	}
	a := [4]byte(p[12:16])
	b := [4]byte(p[16:20])
	return a == source.As4() && b == dest.As4()
}
func Stack(ip netip.Addr) (tun.Device, *netstack.Net, error) {
	return netstack.CreateNetTUN([]netip.Addr{ip}, nil, MTU)
}
func Out(dev tun.Device, send func([]byte)) {
	buf := [][]byte{make([]byte, MTU+64)}
	size := make([]int, 1)
	for {
		n, e := dev.Read(buf, size, 0)
		if e != nil {
			return
		}
		if n > 0 {
			send(buf[0][:size[0]])
		}
	}
}
func Pipe(a, b net.Conn) {
	defer a.Close()
	defer b.Close()
	done := make(chan error, 2)
	copyHalf := func(dst, src net.Conn) {
		_, err := io.Copy(dst, src)
		if c, ok := dst.(interface{ CloseWrite() error }); ok && err == nil {
			err = c.CloseWrite()
		}
		done <- err
	}
	go copyHalf(a, b)
	go copyHalf(b, a)
	// A reset is not an orderly FIN. Do not keep a broken desktop's
	// reverse stream and its active-session marker alive for 15 seconds.
	if err := <-done; err != nil {
		return
	}
	timer := time.NewTimer(15 * time.Second)
	defer timer.Stop()
	select {
	case <-done:
	case <-timer.C:
	}
}

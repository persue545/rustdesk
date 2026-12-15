package gatewayproxy

import (
	"net"
	"net/url"
	"testing"
	"time"
)

func TestProxyTransitions(t *testing.T) {
	now := time.Now()
	endpoint := ""
	calls := 0
	r := resolver{read: func() string { calls++; return endpoint }, alive: listening, now: func() time.Time { return now }}
	check := func(host, want string) {
		t.Helper()
		got, err := r.resolve(&url.URL{Scheme: "https", Host: host})
		if err != nil || (got == nil && want != "") || (got != nil && got.Host != want) {
			t.Fatalf("%s: %v vs %s", host, got, want)
		}
	}
	const control = "controlplane.tailscale.com"
	check(control, "")
	for i := 0; i < 4; i++ {
		ln, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		endpoint = ln.Addr().String()
		now = now.Add(3 * time.Second)
		check(control, endpoint)
		check("derp1.tailscale.com", endpoint)
		check("exampletailscale.com", "")
		check("100.64.0.1", "")
		ln.Close()
		now = now.Add(3 * time.Second)
		check(control, "")
	}
	if calls != 9 {
		t.Fatal(calls)
	}
	r.alive = func(string) bool { t.Fatal("unexpected dial"); return true }
	for _, endpoint = range []string{"", "127.0.0.1:65536", "127.0.0.1:0", "https://localhost:443", "proxy.example:80", "localhost:91/", "localhost:80;https=localhost:81"} {
		now = now.Add(3 * time.Second)
		check(control, "")
	}
}

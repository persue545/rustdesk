package gatewayproxy

import (
	"log"
	"net"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/windows/registry"
	"tailscale.com/net/tshttpproxy"
)

// Only the standalone gateway opts into the user's loopback HTTP proxy.
// Avoid caching the launcher's proxy in the HTTP stack for the process lifetime.
func Install() {
	for _, key := range []string{"HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"} {
		os.Unsetenv(key)
	}
	r := resolver{read: settings, alive: listening, now: time.Now}
	if err := tshttpproxy.SetProxyFunc(r.resolve); err != nil {
		log.Printf("proxy resolver: %v", err)
	}
}

func settings() string {
	k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Microsoft\Windows\CurrentVersion\Internet Settings`, registry.QUERY_VALUE)
	if err != nil {
		return ""
	}
	defer k.Close()
	on, _, err := k.GetIntegerValue("ProxyEnable")
	if err != nil || on != 1 {
		return ""
	}
	s, _, _ := k.GetStringValue("ProxyServer")
	return s
}

func listening(addr string) bool {
	c, err := net.DialTimeout("tcp4", addr, 250*time.Millisecond)
	if err != nil {
		return false
	}
	c.Close()
	return true
}

type resolver struct {
	mu      sync.Mutex
	read    func() string
	alive   func(string) bool
	now     func() time.Time
	expires time.Time
	proxy   *url.URL
}

func (r *resolver) resolve(u *url.URL) (*url.URL, error) {
	// Never apply the local proxy override to private nodes or IP literals.
	name := strings.ToLower(u.Hostname())
	if !(strings.HasSuffix(name, ".tailscale.com") || name == "tailscale.com" || strings.HasSuffix(name, ".tailscale.io")) {
		return nil, nil
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.now().Before(r.expires) {
		r.expires = r.now().Add(2 * time.Second)
		r.proxy = nil
		addr := strings.TrimPrefix(strings.ToLower(strings.TrimSpace(r.read())), "http://")
		h, p, e := net.SplitHostPort(addr)
		n, err := strconv.ParseUint(p, 10, 16)
		if e == nil && err == nil && n > 0 && (h == "localhost" || h == "127.0.0.1") {
			target := net.JoinHostPort("127.0.0.1", p)
			if r.alive(target) {
				r.proxy = &url.URL{Scheme: "http", Host: target}
			}
		}
	}
	if r.proxy == nil {
		return nil, nil
	}
	copy := *r.proxy
	return &copy, nil
}

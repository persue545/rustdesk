package policy

import (
	"testing"
	"time"
)

func TestRoutePolicy(t *testing.T) {
	s := New()
	now := time.Unix(0, 0)
	step := func(a, b, c int, mode int) int {
		for i, ms := range []int{a, b, c} {
			s.Paths[i].Add(time.Duration(ms) * time.Millisecond)
		}
		now = now.Add(2 * time.Second)
		return s.Update(now, mode)
	}
	if step(-1, 250, 800, -1) != 1 {
		t.Fatal("first reachable winner")
	}
	for i := 0; i < 12; i++ {
		if step(-1, 250, 800, -1) != 1 {
			t.Fatal("steady")
		}
	}
	if step(-1, 1100, 700, -1) != 1 {
		t.Fatal("one spike moved traffic")
	}
	for i := 0; i < 6; i++ {
		if step(-1, 250, 700, -1) != 1 {
			t.Fatal("one old spike counted as several wins")
		}
	}
	for i := 0; i < 12; i++ {
		step(-1, 600, 150, -1)
	}
	if s.Current != 2 {
		t.Fatal("sustained winner ignored")
	}
	for i := 0; i < 2; i++ {
		if step(80, 300, -1, -1) != 2 {
			t.Fatal("premature failover")
		}
	}
	// IPv4 still carries three recent timeouts. The reliable IPv6 alternative wins.
	if step(80, 300, -1, -1) != 1 {
		t.Fatal("failed path retained")
	}
	s = New()
	for i := 0; i < 8; i++ {
		if step(-1, 70, 400, 0) != -1 {
			t.Fatal("manual selection silently fell back")
		}
	}
	if step(600, 70, 400, 0) != 0 {
		t.Fatal("manual recovery")
	}
}

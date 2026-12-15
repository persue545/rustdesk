// Package policy chooses among measured paths. Negative RTTs represent timeouts.
package policy

import (
	"sort"
	"time"
)

const Window = 6

type Path struct{ Samples []time.Duration }

func (p *Path) Add(d time.Duration) {
	p.Samples = append(p.Samples, d)
	if len(p.Samples) > Window {
		p.Samples = p.Samples[1:]
	}
}
func (p Path) score() (time.Duration, bool) {
	var good []time.Duration
	for _, d := range p.Samples {
		if d >= 0 {
			good = append(good, d)
		}
	}
	if len(good) == 0 {
		return 0, false
	}
	sort.Slice(good, func(i, j int) bool { return good[i] < good[j] })
	miss := len(p.Samples) - len(good)
	return good[(len(good)*9+9)/10-1] + time.Duration(miss)*2*time.Second/time.Duration(len(p.Samples)), true
}

type Selector struct {
	Paths      [3]Path
	Current    int
	Last       time.Time
	challenger int
	wins       int
}

func New() *Selector { return &Selector{Current: -1, challenger: -1} }
func (s *Selector) choose(k int, t time.Time) int {
	s.Current = k
	s.Last = t
	s.wins = 0
	s.challenger = -1
	return k
}
func (s *Selector) Update(t time.Time, manual int) int {
	if manual >= 0 {
		p := s.Paths[manual].Samples
		if len(p) > 0 && p[len(p)-1] >= 0 && s.Current != manual {
			return s.choose(manual, t)
		}
		return s.Current
	}
	best := -1
	var low time.Duration
	for i, p := range s.Paths {
		n := len(p.Samples)
		score, ok := p.score()
		if !ok || n == 0 || p.Samples[n-1] < 0 {
			continue
		}
		if best < 0 || score < low {
			best = i
			low = score
		}
	}
	if best < 0 || best == s.Current {
		s.wins = 0
		return s.Current
	}
	if s.Current < 0 {
		return s.choose(best, t)
	}
	curr := s.Paths[s.Current]
	n := len(curr.Samples)
	if n >= 3 && curr.Samples[n-1] < 0 && curr.Samples[n-2] < 0 && curr.Samples[n-3] < 0 {
		return s.choose(best, t)
	}
	old, _ := curr.score()
	alt := s.Paths[best].Samples
	// A single spike can stay in the rolling P90 window for several rounds.
	// Count a win only if this new observation also supports the challenger.
	if n > 0 && curr.Samples[n-1] >= 0 && alt[len(alt)-1] >= curr.Samples[n-1] {
		s.wins = 0
		return s.Current
	}
	if len(s.Paths[best].Samples) < 4 || t.Sub(s.Last) < 20*time.Second || old-low < 30*time.Millisecond || low*5 > old*4 {
		s.wins = 0
		return s.Current
	}
	if s.challenger != best {
		s.challenger = best
		s.wins = 0
	}
	s.wins++
	if s.wins >= 3 {
		return s.choose(best, t)
	}
	return s.Current
}

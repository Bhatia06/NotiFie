package main

import (
	"sync"
	"time"
)

type bucket struct {
	tokens  float64
	updated time.Time
}
type limiter struct {
	mu      sync.Mutex
	entries map[string]bucket
}

func (l *limiter) allow(key string) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.entries == nil {
		l.entries = make(map[string]bucket)
	}
	now := time.Now()
	if len(l.entries) > 10000 {
		for k, value := range l.entries {
			if now.Sub(value.updated) > 10*time.Minute {
				delete(l.entries, k)
			}
		}
	}
	value, exists := l.entries[key]
	if !exists {
		value = bucket{tokens: 10, updated: now}
	}
	value.tokens = min(10, value.tokens+now.Sub(value.updated).Seconds())
	value.updated = now
	if value.tokens < 1 {
		l.entries[key] = value
		return false
	}
	value.tokens--
	l.entries[key] = value
	return true
}

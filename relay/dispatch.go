package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"math/rand/v2"
	"net/http"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
)

type delivery struct {
	id, token, title, body, sound string
	expires                time.Time
	attempt                int
}

func (s *server) dispatch(ctx context.Context, client *http.Client, project string) {
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	for {
		for s.dispatchOne(ctx, client, project) {
		}
		select {
		case <-ctx.Done():
			return
		case <-s.wake:
		case <-ticker.C:
		}
	}
}

func (s *server) dispatchOne(ctx context.Context, client *http.Client, project string) bool {
	var item delivery
	err := s.db.QueryRow(ctx, `
        UPDATE alerts SET lease_until=now()+interval '30 seconds', attempts=attempts+1
        WHERE id = (
            SELECT id FROM alerts
            WHERE delivered_at IS NULL AND failed_at IS NULL AND acknowledged_at IS NULL AND expires_at>now()
              AND next_attempt<=now() AND (lease_until IS NULL OR lease_until<now())
            ORDER BY created_at FOR UPDATE SKIP LOCKED LIMIT 1
        )
        RETURNING id, (SELECT fcm_token FROM installations WHERE id=alerts.installation_id),
                  title, body, expires_at, attempts, sound_id`).Scan(
		&item.id, &item.token, &item.title, &item.body, &item.expires, &item.attempt, &item.sound)
	if err == pgx.ErrNoRows {
		return false
	}
	if err != nil {
		log.Printf("claim delivery: %v", err)
		return false
	}
	remaining := time.Until(item.expires)
	if remaining <= 0 {
		return true
	}
	msg := map[string]any{"message": map[string]any{
		"token": item.token,
		"data": map[string]string{"id": item.id, "title": item.title, "body": item.body,
			"expires_at": strconv.FormatInt(item.expires.UnixMilli(), 10), "sound_id": item.sound},
		"android": map[string]any{"priority": "HIGH", "ttl": fmt.Sprintf("%ds", int(remaining.Seconds()))},
	}}
	data, _ := json.Marshal(msg)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "https://fcm.googleapis.com/v1/projects/"+project+"/messages:send", bytes.NewReader(data))
	if err != nil {
		log.Printf("create FCM request: %v", err)
		return false
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := client.Do(req)
	status := 0
	retryAfter := time.Duration(0)
	if err == nil {
		status = resp.StatusCode
		if seconds, parseErr := strconv.Atoi(resp.Header.Get("Retry-After")); parseErr == nil && seconds > 0 {
			retryAfter = time.Duration(seconds) * time.Second
		} else if retryTime, parseErr := http.ParseTime(resp.Header.Get("Retry-After")); parseErr == nil {
			retryAfter = max(0, time.Until(retryTime))
		}
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 16384))
		_ = resp.Body.Close()
	}
	if status >= 200 && status < 300 {
		_, err = s.db.Exec(ctx, "UPDATE alerts SET delivered_at=now(), lease_until=NULL WHERE id=$1", item.id)
	} else if status == 400 || status == 404 {
		log.Printf("FCM rejected delivery %s with HTTP %d", item.id, status)
		_, err = s.db.Exec(ctx, `UPDATE alerts SET
            failed_at=CASE WHEN (SELECT fcm_token FROM installations WHERE id=alerts.installation_id)=$2 THEN now() ELSE NULL END,
            next_attempt=now(), lease_until=NULL WHERE id=$1`, item.id, item.token)
	} else {
		delay := time.Duration(1<<min(item.attempt, 6)) * time.Second
		if status == 429 {
			delay = time.Minute
		}
		delay = max(delay, retryAfter)
		delay += time.Duration(rand.Int64N(int64(time.Second)))
		log.Printf("FCM delivery %s will retry, HTTP %d", item.id, status)
		_, err = s.db.Exec(ctx, "UPDATE alerts SET next_attempt=now()+$2::interval, lease_until=NULL WHERE id=$1", item.id, fmt.Sprintf("%f seconds", delay.Seconds()))
	}
	if err != nil {
		log.Printf("update delivery: %v", err)
	}
	return true
}

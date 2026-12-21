package main

import (
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"
)

func (s *server) installation(r *http.Request) (string, error) {
	token := bearer(r)
	if token == "" {
		return "", pgx.ErrNoRows
	}
	var id string
	err := s.db.QueryRow(r.Context(), "SELECT id FROM installations WHERE credential_hash=$1", digest(token)).Scan(&id)
	return id, err
}

func (s *server) createInvite(w http.ResponseWriter, r *http.Request) {
	owner, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	token := random(32)
	expires := time.Now().UTC().Add(24 * time.Hour)
	result, err := s.db.Exec(r.Context(), `INSERT INTO topic_invites(token_hash, topic_id, expires_at)
		SELECT $1, id, $2 FROM topics WHERE id=$3 AND owner_id=$4`,
		digest(token), expires, r.PathValue("topic"), owner)
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	if result.RowsAffected() == 0 {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	reply(w, http.StatusCreated, map[string]any{"token": token, "expires_at": expires})
}

func (s *server) redeemInvite(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Token string `json:"token"`
	}
	if !decode(w, r, &input) {
		return
	}
	member, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	defer tx.Rollback(r.Context())
	var topic, name string
	err = tx.QueryRow(r.Context(), `UPDATE topic_invites SET used_at=now()
		WHERE token_hash=$1 AND used_at IS NULL AND expires_at>now()
		RETURNING topic_id`, digest(input.Token)).Scan(&topic)
	if errors.Is(err, pgx.ErrNoRows) {
		http.Error(w, "invitation expired or already used", http.StatusUnauthorized)
		return
	}
	if err == nil {
		err = tx.QueryRow(r.Context(), "SELECT name FROM topics WHERE id=$1 FOR UPDATE", topic).Scan(&name)
	}
	if err == nil {
		_, err = tx.Exec(r.Context(), `INSERT INTO topic_members(topic_id, installation_id)
			VALUES($1,$2) ON CONFLICT(topic_id, installation_id)
			DO UPDATE SET removed_at=NULL, joined_at=now(), blocked_join_hash=NULL`, topic, member)
	}
	if err == nil {
		err = tx.Commit(r.Context())
	}
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	reply(w, http.StatusOK, map[string]string{"id": topic, "name": name})
}

func (s *server) previewInvite(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Token string `json:"token"`
	}
	if !decode(w, r, &input) {
		return
	}
	if _, err := s.installation(r); err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	var name string
	err := s.db.QueryRow(r.Context(), `SELECT t.name FROM topic_invites i
		JOIN topics t ON t.id=i.topic_id WHERE i.token_hash=$1
		AND i.used_at IS NULL AND i.expires_at>now()`, digest(input.Token)).Scan(&name)
	if errors.Is(err, pgx.ErrNoRows) {
		http.Error(w, "invitation expired or already used", http.StatusNotFound)
		return
	}
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	reply(w, http.StatusOK, map[string]string{"name": name})
}

func (s *server) createTopic(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Name string `json:"name"`
	}
	if !decode(w, r, &input) {
		return
	}
	input.Name = strings.TrimSpace(input.Name)
	if len(input.Name) < 1 || len(input.Name) > 100 {
		http.Error(w, "invalid name", 400)
		return
	}
	owner, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	defer tx.Rollback(r.Context())
	id, join, send := random(12), random(32), random(32)
	_, err = tx.Exec(r.Context(), "INSERT INTO topics(id,name,owner_id,join_hash,send_hash) VALUES($1,$2,$3,$4,$5)", id, input.Name, owner, digest(join), digest(send))
	if err == nil {
		_, err = tx.Exec(r.Context(), "INSERT INTO topic_members(topic_id,installation_id) VALUES($1,$2)", id, owner)
	}
	if err == nil {
		err = tx.Commit(r.Context())
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 201, map[string]string{"id": id, "name": input.Name, "join_key": join, "send_key": send})
}

func (s *server) deleteTopic(w http.ResponseWriter, r *http.Request) {
	owner, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	defer tx.Rollback(r.Context())
	topic := r.PathValue("topic")
	var actualOwner string
	err = tx.QueryRow(r.Context(), "SELECT owner_id FROM topics WHERE id=$1 FOR UPDATE", topic).Scan(&actualOwner)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && actualOwner != owner) {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	if err == nil {
		// Keep alert records for acknowledgements while stopping pending deliveries.
		_, err = tx.Exec(r.Context(), `UPDATE alerts SET topic_event_id=NULL,
			failed_at=CASE WHEN delivered_at IS NULL AND acknowledged_at IS NULL
			THEN COALESCE(failed_at,now()) ELSE failed_at END
			WHERE topic_event_id IN (SELECT id FROM topic_events WHERE topic_id=$1)`, topic)
	}
	if err == nil {
		_, err = tx.Exec(r.Context(), "DELETE FROM topic_events WHERE topic_id=$1", topic)
	}
	if err == nil {
		_, err = tx.Exec(r.Context(), "DELETE FROM topic_invites WHERE topic_id=$1", topic)
	}
	if err == nil {
		_, err = tx.Exec(r.Context(), "DELETE FROM topic_members WHERE topic_id=$1", topic)
	}
	if err == nil {
		_, err = tx.Exec(r.Context(), "DELETE FROM topics WHERE id=$1", topic)
	}
	if err == nil {
		err = tx.Commit(r.Context())
	}
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	reply(w, http.StatusOK, map[string]string{"status": "deleted"})
}

func (s *server) joinTopic(w http.ResponseWriter, r *http.Request) {
	var input struct {
		JoinKey string `json:"join_key"`
	}
	if !decode(w, r, &input) {
		return
	}
	member, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	defer tx.Rollback(r.Context())
	var stored []byte
	var name string
	id := r.PathValue("topic")
	err = tx.QueryRow(r.Context(), "SELECT join_hash,name FROM topics WHERE id=$1 FOR UPDATE", id).Scan(&stored, &name)
	if errors.Is(err, pgx.ErrNoRows) {
		http.Error(w, "unauthorized", 401)
		return
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if input.JoinKey == "" || subtle.ConstantTimeCompare(stored, digest(input.JoinKey)) != 1 {
		http.Error(w, "unauthorized", 401)
		return
	}
	result, err := tx.Exec(r.Context(), "INSERT INTO topic_members(topic_id,installation_id) VALUES($1,$2) ON CONFLICT(topic_id,installation_id) DO UPDATE SET removed_at=NULL, joined_at=now(), blocked_join_hash=NULL WHERE topic_members.removed_at IS NULL OR topic_members.blocked_join_hash IS DISTINCT FROM $3", id, member, stored)
	if err == nil && result.RowsAffected() == 0 {
		http.Error(w, "join key expired for this member", 403)
		return
	}
	if err == nil {
		err = tx.Commit(r.Context())
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, map[string]string{"id": id, "name": name})
}

func (s *server) rotateTopic(w http.ResponseWriter, r *http.Request) {
	owner, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	kind := r.PathValue("kind")
	if kind != "join" && kind != "send" {
		http.Error(w, "invalid key type", 400)
		return
	}
	key := random(32)
	column := "join_hash"
	if kind == "send" {
		column = "send_hash"
	}
	result, err := s.db.Exec(r.Context(), "UPDATE topics SET "+column+"=$1 WHERE id=$2 AND owner_id=$3", digest(key), r.PathValue("topic"), owner)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if result.RowsAffected() == 0 {
		http.Error(w, "unauthorized", 401)
		return
	}
	reply(w, 200, map[string]string{"key": key})
}

func (s *server) listTopics(w http.ResponseWriter, r *http.Request) {
	member, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	rows, err := s.db.Query(r.Context(), "SELECT t.id,t.name,t.owner_id=$1,t.sound_id FROM topics t JOIN topic_members m ON m.topic_id=t.id WHERE m.installation_id=$1 AND m.removed_at IS NULL ORDER BY t.created_at", member)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	defer rows.Close()
	topics := []map[string]any{}
	for rows.Next() {
		var id, name, sound string
		var owner bool
		if err = rows.Scan(&id, &name, &owner, &sound); err != nil {
			http.Error(w, "unavailable", 503)
			return
		}
		topics = append(topics, map[string]any{"id": id, "name": name, "owner": owner, "sound": sound})
	}
	if rows.Err() != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, topics)
}

func (s *server) topicMembers(w http.ResponseWriter, r *http.Request) {
	owner, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	var allowed bool
	err = s.db.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM topics WHERE id=$1 AND owner_id=$2)", r.PathValue("topic"), owner).Scan(&allowed)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if !allowed {
		http.Error(w, "unauthorized", 401)
		return
	}
	rows, err := s.db.Query(r.Context(), "SELECT installation_id FROM topic_members WHERE topic_id=$1 AND removed_at IS NULL ORDER BY joined_at", r.PathValue("topic"))
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	defer rows.Close()
	members := []string{}
	for rows.Next() {
		var member string
		if rows.Scan(&member) != nil {
			http.Error(w, "unavailable", 503)
			return
		}
		members = append(members, member)
	}
	if rows.Err() != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, members)
}

func (s *server) removeMember(w http.ResponseWriter, r *http.Request) {
	owner, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	defer tx.Rollback(r.Context())
	topic, member := r.PathValue("topic"), strings.ToUpper(strings.ReplaceAll(r.PathValue("member"), "-", ""))
	var actualOwner string
	err = tx.QueryRow(r.Context(), "SELECT owner_id FROM topics WHERE id=$1 FOR UPDATE", topic).Scan(&actualOwner)
	if errors.Is(err, pgx.ErrNoRows) || (err == nil && actualOwner != owner) {
		http.Error(w, "unauthorized", 401)
		return
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if member == owner {
		http.Error(w, "cannot remove owner", 400)
		return
	}
	result, err := tx.Exec(r.Context(), "UPDATE topic_members SET removed_at=now(), blocked_join_hash=(SELECT join_hash FROM topics WHERE id=$1) WHERE topic_id=$1 AND installation_id=$2 AND removed_at IS NULL", topic, member)
	if err == nil && result.RowsAffected() == 0 {
		http.Error(w, "not found", 404)
		return
	}
	replacementJoinKey := random(32)
	if err == nil {
		_, err = tx.Exec(r.Context(), "UPDATE topics SET join_hash=$1 WHERE id=$2", digest(replacementJoinKey), topic)
	}
	if err == nil {
		_, err = tx.Exec(r.Context(), "DELETE FROM topic_invites WHERE topic_id=$1 AND used_at IS NULL", topic)
	}
	if err == nil {
		_, err = tx.Exec(r.Context(), "UPDATE alerts SET failed_at=now() WHERE installation_id=$1 AND delivered_at IS NULL AND (lease_until IS NULL OR lease_until < now()) AND topic_event_id IN (SELECT id FROM topic_events WHERE topic_id=$2)", member, topic)
	}
	if err == nil {
		err = tx.Commit(r.Context())
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, map[string]string{"status": "removed", "join_key": replacementJoinKey})
}

func (s *server) topicAlert(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Title string `json:"title"`
		Body  string `json:"body"`
		TTL   int    `json:"ttl_seconds"`
	}
	if !decode(w, r, &input) {
		return
	}
	if input.TTL == 0 {
		input.TTL = 120
	}
	idem := r.Header.Get("Idempotency-Key")
	if len(input.Title) == 0 || len(input.Title) > 100 || len(input.Body) > 500 || input.TTL < 1 || input.TTL > 3600 || len(idem) > 128 {
		http.Error(w, "invalid alert", 400)
		return
	}
	tx, err := s.db.Begin(r.Context())
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	defer tx.Rollback(r.Context())
	id := r.PathValue("topic")
	var stored []byte
	var sound string
	err = tx.QueryRow(r.Context(), "SELECT send_hash,sound_id FROM topics WHERE id=$1 FOR UPDATE", id).Scan(&stored, &sound)
	if errors.Is(err, pgx.ErrNoRows) {
		http.Error(w, "unauthorized", 401)
		return
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if bearer(r) == "" || subtle.ConstantTimeCompare(stored, digest(bearer(r))) != 1 {
		http.Error(w, "unauthorized", 401)
		return
	}
	if !s.sends.allow(string(stored)) {
		http.Error(w, "rate limited", 429)
		return
	}
	encoded, _ := json.Marshal(input)
	hash := sha256.Sum256(encoded)
	eventID := random(18)
	expires := time.Now().UTC().Add(time.Duration(input.TTL) * time.Second)
	if idem != "" {
		var priorHash []byte
		err = tx.QueryRow(r.Context(), "SELECT id,payload_hash,expires_at FROM topic_events WHERE topic_id=$1 AND idempotency_key=$2", id, idem).Scan(&eventID, &priorHash, &expires)
		if err == nil {
			if subtle.ConstantTimeCompare(priorHash, hash[:]) != 1 {
				http.Error(w, "idempotency conflict", 409)
				return
			}
			reply(w, 202, map[string]any{"id": eventID, "expires_at": expires})
			return
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			http.Error(w, "unavailable", 503)
			return
		}
		eventID = random(18)
	}
	var idemValue any
	if idem != "" {
		idemValue = idem
	}
	err = tx.QueryRow(r.Context(), "INSERT INTO topic_events(id,topic_id,idempotency_key,payload_hash,expires_at) VALUES($1,$2,$3,$4,$5) RETURNING expires_at", eventID, id, idemValue, hash[:], expires).Scan(&expires)
	if err == nil {
		rows, queryErr := tx.Query(r.Context(), "SELECT installation_id FROM topic_members WHERE topic_id=$1 AND removed_at IS NULL", id)
		if queryErr != nil {
			err = queryErr
		} else {
			var members []string
			for rows.Next() {
				var member string
				if scanErr := rows.Scan(&member); scanErr != nil {
					err = scanErr
					break
				}
				members = append(members, member)
			}
			if rows.Err() != nil {
				err = rows.Err()
			}
			rows.Close()
			for _, member := range members {
				if err != nil {
					break
				}
				_, err = tx.Exec(r.Context(), "INSERT INTO alerts(id,installation_id,topic_event_id,payload_hash,title,body,expires_at,sound_id) VALUES($1,$2,$3,$4,$5,$6,$7,$8)", random(18), member, eventID, hash[:], input.Title, input.Body, expires, sound)
			}
		}
	}
	if err == nil {
		err = tx.Commit(r.Context())
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	select {
	case s.wake <- struct{}{}:
	default:
	}
	reply(w, 202, map[string]any{"id": eventID, "expires_at": expires})
}

func (s *server) topicStatus(w http.ResponseWriter, r *http.Request) {
	key := bearer(r)
	if key == "" {
		http.Error(w, "unauthorized", 401)
		return
	}
	var allowed bool
	err := s.db.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM topics WHERE id=$1 AND send_hash=$2)", r.PathValue("topic"), digest(key)).Scan(&allowed)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if !allowed {
		http.Error(w, "unauthorized", 401)
		return
	}
	var total, delivered, acknowledged, failed, expired int
	err = s.db.QueryRow(r.Context(), `SELECT count(a.id),
        count(a.id) FILTER (WHERE a.delivered_at IS NOT NULL),
        count(a.id) FILTER (WHERE a.acknowledged_at IS NOT NULL),
        count(a.id) FILTER (WHERE a.failed_at IS NOT NULL),
        count(a.id) FILTER (WHERE a.delivered_at IS NULL AND a.failed_at IS NULL AND a.expires_at<=now())
        FROM topic_events e LEFT JOIN alerts a ON a.topic_event_id=e.id
        WHERE e.id=$1 AND e.topic_id=$2 GROUP BY e.id`, r.PathValue("event"), r.PathValue("topic")).Scan(&total, &delivered, &acknowledged, &failed, &expired)
	if errors.Is(err, pgx.ErrNoRows) {
		http.Error(w, "not found", 404)
		return
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, map[string]int{"total": total, "provider_accepted": delivered, "acknowledged": acknowledged, "failed": failed, "expired": expired})
}

type profile struct {
	Name  string `json:"name"`
	Phone string `json:"phone"`
	Email string `json:"email"`
}

func (s *server) getProfile(w http.ResponseWriter, r *http.Request) {
	id, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	var p profile
	err = s.db.QueryRow(r.Context(), "SELECT display_name,phone_number,email FROM installations WHERE id=$1", id).Scan(&p.Name, &p.Phone, &p.Email)
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	reply(w, http.StatusOK, p)
}

func (s *server) updateProfile(w http.ResponseWriter, r *http.Request) {
	id, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	var p profile
	if !decode(w, r, &p) {
		return
	}
	p.Name = strings.TrimSpace(p.Name)
	p.Phone = strings.TrimSpace(p.Phone)
	p.Email = strings.TrimSpace(p.Email)
	if !utf8.ValidString(p.Name) || utf8.RuneCountInString(p.Name) > 100 || len(p.Phone) > 32 || len(p.Email) > 254 {
		http.Error(w, "invalid profile", http.StatusBadRequest)
		return
	}
	_, err = s.db.Exec(r.Context(), "UPDATE installations SET display_name=$1,phone_number=$2,email=$3 WHERE id=$4", p.Name, p.Phone, p.Email, id)
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	reply(w, http.StatusOK, p)
}

func (s *server) topicMemberDetails(w http.ResponseWriter, r *http.Request) {
	member, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	var allowed bool
	err = s.db.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM topic_members WHERE topic_id=$1 AND installation_id=$2 AND removed_at IS NULL)", r.PathValue("topic"), member).Scan(&allowed)
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	if !allowed {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	rows, err := s.db.Query(r.Context(), `SELECT i.id, COALESCE(NULLIF(BTRIM(i.display_name), ''), 'Unnamed user')
        FROM topic_members m JOIN installations i ON i.id=m.installation_id
        WHERE m.topic_id=$1 AND m.removed_at IS NULL ORDER BY m.joined_at`, r.PathValue("topic"))
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	defer rows.Close()
	members := []map[string]string{}
	for rows.Next() {
		var id, name string
		if err := rows.Scan(&id, &name); err != nil {
			http.Error(w, "unavailable", http.StatusServiceUnavailable)
			return
		}
		members = append(members, map[string]string{"id": id, "name": name})
	}
	if rows.Err() != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	reply(w, http.StatusOK, members)
}

func (s *server) setTopicSound(w http.ResponseWriter, r *http.Request) {
	owner, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	var input struct {
		Sound string `json:"sound"`
	}
	if !decode(w, r, &input) {
		return
	}
	if input.Sound != "" && input.Sound != "chime" && input.Sound != "pulse" {
		http.Error(w, "invalid sound", http.StatusBadRequest)
		return
	}
	result, err := s.db.Exec(r.Context(), "UPDATE topics SET sound_id=$1 WHERE id=$2 AND owner_id=$3", input.Sound, r.PathValue("topic"), owner)
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	if result.RowsAffected() == 0 {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	reply(w, http.StatusOK, map[string]string{"sound": input.Sound})
}

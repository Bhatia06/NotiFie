package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log"
	"math/big"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"golang.org/x/oauth2/google"
)

type server struct {
	db    *pgxpool.Pool
	wake  chan struct{}
	sends limiter
}

func random(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(b)
}

func digest(s string) []byte { sum := sha256.Sum256([]byte(s)); return sum[:] }
func bearer(r *http.Request) string {
	value := r.Header.Get("Authorization")
	if !strings.HasPrefix(value, "Bearer ") {
		return ""
	}
	return strings.TrimPrefix(value, "Bearer ")
}
func reply(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
func decode(w http.ResponseWriter, r *http.Request, value any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, 8192)
	d := json.NewDecoder(r.Body)
	d.DisallowUnknownFields()
	if err := d.Decode(value); err != nil {
		http.Error(w, "invalid request", 400)
		return false
	}
	return true
}

func (s *server) register(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Credential string `json:"credential"`
		Token      string `json:"token"`
	}
	if !decode(w, r, &input) {
		return
	}
	if len(input.Credential) < 32 || len(input.Credential) > 256 || len(input.Token) == 0 || len(input.Token) > 4096 {
		http.Error(w, "invalid registration", 400)
		return
	}
	ctx := r.Context()
	hash := digest(input.Credential)
	var id string
	err := s.db.QueryRow(ctx, "SELECT id FROM installations WHERE credential_hash=$1", hash).Scan(&id)
	if err == nil {
		_, err = s.db.Exec(ctx, "UPDATE installations SET fcm_token=$1 WHERE id=$2", input.Token, id)
	} else if errors.Is(err, pgx.ErrNoRows) {
		alphabet := "23456789ABCDEFGHJKMNPQRSTUVWXYZ"
		for i := 0; i < 10; i++ {
			b := make([]byte, 8)
			for j := range b {
				n, e := rand.Int(rand.Reader, big.NewInt(int64(len(alphabet))))
				if e != nil {
					http.Error(w, "unavailable", 503)
					return
				}
				b[j] = alphabet[n.Int64()]
			}
			id = string(b)
			_, err = s.db.Exec(ctx, "INSERT INTO installations(id,credential_hash,fcm_token) VALUES($1,$2,$3) ON CONFLICT DO NOTHING", id, hash, input.Token)
			if err == nil {
				err = s.db.QueryRow(ctx, "SELECT id FROM installations WHERE credential_hash=$1", hash).Scan(&id)
				if err == nil {
					break
				}
			}
		}
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, map[string]string{"id": id[:4] + "-" + id[4:]})
}

func (s *server) createKey(w http.ResponseWriter, r *http.Request) {
	var input struct {
		Label string `json:"label"`
	}
	if !decode(w, r, &input) {
		return
	}
	if len(input.Label) == 0 || len(input.Label) > 100 || bearer(r) == "" {
		http.Error(w, "invalid request", 400)
		return
	}
	key := random(32)
	result, err := s.db.Exec(r.Context(), "INSERT INTO send_keys(key_hash,installation_id,label) SELECT $1,id,$2 FROM installations WHERE credential_hash=$3", digest(key), input.Label, digest(bearer(r)))
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if result.RowsAffected() != 1 {
		http.Error(w, "unauthorized", 401)
		return
	}
	reply(w, 201, map[string]string{"key": key, "id": hex.EncodeToString(digest(key))[:24]})
}

func (s *server) senderKeys(w http.ResponseWriter, r *http.Request) {
	installation, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	rows, err := s.db.Query(r.Context(), "SELECT substring(encode(key_hash,'hex') from 1 for 24),label FROM send_keys WHERE installation_id=$1 AND revoked_at IS NULL ORDER BY label", installation)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	defer rows.Close()
	keys := []map[string]string{}
	for rows.Next() {
		var id, label string
		if rows.Scan(&id, &label) != nil {
			http.Error(w, "unavailable", 503)
			return
		}
		keys = append(keys, map[string]string{"id": id, "label": label})
	}
	if rows.Err() != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, keys)
}

func (s *server) revokeSenderKey(w http.ResponseWriter, r *http.Request) {
	installation, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	id := r.PathValue("key")
	if len(id) != 24 {
		http.Error(w, "invalid key id", 400)
		return
	}
	result, err := s.db.Exec(r.Context(), "UPDATE send_keys SET revoked_at=COALESCE(revoked_at,now()) WHERE installation_id=$1 AND substring(encode(key_hash,'hex') from 1 for 24)=$2", installation, id)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if result.RowsAffected() == 0 {
		http.Error(w, "not found", 404)
		return
	}
	reply(w, 200, map[string]string{"status": "revoked"})
}

func (s *server) acknowledge(w http.ResponseWriter, r *http.Request) {
	installation, err := s.installation(r)
	if err != nil {
		http.Error(w, "unauthorized", 401)
		return
	}
	result, err := s.db.Exec(r.Context(), "UPDATE alerts SET acknowledged_at=COALESCE(acknowledged_at,now()) WHERE id=$1 AND installation_id=$2", r.PathValue("alert"), installation)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if result.RowsAffected() == 0 {
		http.Error(w, "not found", 404)
		return
	}
	reply(w, 200, map[string]string{"status": "acknowledged"})
}

func (s *server) phoneStatus(w http.ResponseWriter, r *http.Request) {
	key := bearer(r)
	if key == "" {
		http.Error(w, "unauthorized", 401)
		return
	}
	phone := strings.ToUpper(strings.ReplaceAll(r.PathValue("phone"), "-", ""))
	var accepted, acknowledged, failed bool
	var expiry time.Time
	err := s.db.QueryRow(r.Context(), `SELECT delivered_at IS NOT NULL, acknowledged_at IS NOT NULL, failed_at IS NOT NULL, expires_at
        FROM alerts WHERE id=$1 AND installation_id=$2 AND sender_hash=$3
          AND EXISTS (SELECT 1 FROM send_keys WHERE key_hash=$3 AND revoked_at IS NULL)`, r.PathValue("alert"), phone, digest(key)).Scan(&accepted, &acknowledged, &failed, &expiry)
	if errors.Is(err, pgx.ErrNoRows) {
		http.Error(w, "not found", 404)
		return
	}
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	reply(w, 200, map[string]any{"provider_accepted": accepted, "acknowledged": acknowledged, "failed": failed, "expired": !accepted && !failed && time.Now().After(expiry)})
}

func (s *server) alert(w http.ResponseWriter, r *http.Request) {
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
	if len(input.Title) == 0 || len(input.Title) > 100 || len(input.Body) > 500 || input.TTL < 1 || input.TTL > 3600 || len(r.Header.Get("Idempotency-Key")) > 128 {
		http.Error(w, "invalid alert", 400)
		return
	}
	id := strings.ToUpper(strings.ReplaceAll(r.PathValue("phone"), "-", ""))
	key := bearer(r)
	if key == "" {
		http.Error(w, "unauthorized", 401)
		return
	}
	keyHash := digest(key)
	var exists bool
	err := s.db.QueryRow(r.Context(), "SELECT EXISTS(SELECT 1 FROM send_keys WHERE key_hash=$1 AND installation_id=$2 AND revoked_at IS NULL)", keyHash, id).Scan(&exists)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if !exists {
		http.Error(w, "unauthorized", 401)
		return
	}
	if !s.sends.allow(string(keyHash)) {
		http.Error(w, "rate limited", 429)
		return
	}
	payload, _ := json.Marshal(input)
	sum := sha256.Sum256(payload)
	alertID := random(18)
	var idem any
	if value := r.Header.Get("Idempotency-Key"); value != "" {
		idem = value
	}
	expires := time.Now().UTC().Add(time.Duration(input.TTL) * time.Second)
	var storedHash []byte
	var storedID string
	var storedExpiry time.Time
	err = s.db.QueryRow(r.Context(), `INSERT INTO alerts(id,installation_id,sender_hash,idempotency_key,payload_hash,title,body,expires_at)
        VALUES($1,$2,$3,$4,$5,$6,$7,$8)
        ON CONFLICT(sender_hash,idempotency_key) DO UPDATE SET idempotency_key=EXCLUDED.idempotency_key
        RETURNING id,payload_hash,expires_at`, alertID, id, keyHash, idem, sum[:], input.Title, input.Body, expires).Scan(&storedID, &storedHash, &storedExpiry)
	if err != nil {
		http.Error(w, "unavailable", 503)
		return
	}
	if hex.EncodeToString(storedHash) != hex.EncodeToString(sum[:]) {
		http.Error(w, "idempotency conflict", 409)
		return
	}
	reply(w, 202, map[string]any{"id": storedID, "expires_at": storedExpiry})
	select {
	case s.wake <- struct{}{}:
	default:
	}
}

func main() {
	ctx := context.Background()
	db, err := pgxpool.New(ctx, os.Getenv("DATABASE_URL"))
	if err != nil {
		log.Fatal(err)
	}
	defer db.Close()
	if err := db.Ping(ctx); err != nil {
		log.Fatal(err)
	}
	project := os.Getenv("FIREBASE_PROJECT_ID")
	if project == "" {
		log.Fatal("FIREBASE_PROJECT_ID is required")
	}
	client, err := google.DefaultClient(ctx, "https://www.googleapis.com/auth/firebase.messaging")
	if err != nil {
		log.Fatal(err)
	}
	client.Timeout = 20 * time.Second
	s := &server{db: db, wake: make(chan struct{}, 1)}
	go s.dispatch(ctx, client, project)
	mux := http.NewServeMux()
	mux.HandleFunc("POST /v1/installations", s.register)
	mux.HandleFunc("GET /v1/profile", s.getProfile)
	mux.HandleFunc("PUT /v1/profile", s.updateProfile)
	mux.HandleFunc("GET /v1/topics/{topic}/members/details", s.topicMemberDetails)
	mux.HandleFunc("POST /v1/send-keys", s.createKey)
	mux.HandleFunc("GET /v1/send-keys", s.senderKeys)
	mux.HandleFunc("DELETE /v1/send-keys/{key}", s.revokeSenderKey)
	mux.HandleFunc("POST /v1/alerts/{alert}/acknowledge", s.acknowledge)
	mux.HandleFunc("POST /v1/topics", s.createTopic)
	mux.HandleFunc("DELETE /v1/topics/{topic}", s.deleteTopic)
	mux.HandleFunc("GET /v1/topics", s.listTopics)
	mux.HandleFunc("POST /v1/topics/{topic}/join", s.joinTopic)
	mux.HandleFunc("PUT /v1/topics/{topic}/sound", s.setTopicSound)
	mux.HandleFunc("POST /v1/topics/{topic}/invites", s.createInvite)
	mux.HandleFunc("POST /v1/invites/redeem", s.redeemInvite)
	mux.HandleFunc("POST /v1/invites/preview", s.previewInvite)
	mux.HandleFunc("POST /v1/topics/{topic}/keys/{kind}/rotate", s.rotateTopic)
	mux.HandleFunc("GET /v1/topics/{topic}/members", s.topicMembers)
	mux.HandleFunc("DELETE /v1/topics/{topic}/members/{member}", s.removeMember)
	mux.HandleFunc("POST /v1/phones/{phone}/alerts", s.alert)
	mux.HandleFunc("GET /v1/phones/{phone}/alerts/{alert}", s.phoneStatus)
	mux.HandleFunc("POST /v1/topics/{topic}/alerts", s.topicAlert)
	mux.HandleFunc("GET /v1/topics/{topic}/alerts/{event}", s.topicStatus)
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		if err := db.Ping(r.Context()); err != nil {
			http.Error(w, "unavailable", 503)
			return
		}
		reply(w, 200, map[string]string{"status": "ok"})
	})
	address := ":8080"
	if os.Getenv("LOCAL_TEST") == "1" {
		address = "127.0.0.1:18080"
	}
	server := &http.Server{Addr: address, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	log.Fatal(server.ListenAndServe())
}

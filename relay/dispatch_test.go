package main

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

type fakeFCM struct {
	messages int
	body string
}

func (f *fakeFCM) RoundTrip(r *http.Request) (*http.Response, error) {
	f.messages++
	data, _ := io.ReadAll(r.Body)
	f.body = string(data)
	return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader("{}")), Header: make(http.Header)}, nil
}

func TestLocalDispatch(t *testing.T) {
	dbURL := os.Getenv("TEST_DATABASE_URL")
	if dbURL == "" {
		t.Skip("TEST_DATABASE_URL is not configured")
	}
	ctx := context.Background()
	db, err := pgxpool.New(ctx, dbURL)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	s := &server{db: db, wake: make(chan struct{}, 1)}
	credential := random(32)
	call := func(handler http.HandlerFunc, body, token string) *httptest.ResponseRecorder {
		request := httptest.NewRequest("POST", "/", strings.NewReader(body))
		if token != "" {
			request.Header.Set("Authorization", "Bearer "+token)
		}
		response := httptest.NewRecorder()
		handler(response, request)
		return response
	}
	registration := call(s.register, `{"credential":"`+credential+`","token":"test-fcm-token"}`, "")
	if registration.Code != 200 {
		t.Fatalf("registration: %d", registration.Code)
	}
	var device struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(registration.Body.Bytes(), &device); err != nil {
		t.Fatal(err)
	}
	keyResponse := call(s.createKey, `{"label":"test"}`, credential)
	if keyResponse.Code != 201 {
		t.Fatalf("key: %d", keyResponse.Code)
	}
	var key struct {
		Key string `json:"key"`
	}
	if err := json.Unmarshal(keyResponse.Body.Bytes(), &key); err != nil {
		t.Fatal(err)
	}
	send := func(token string) *httptest.ResponseRecorder {
		request := httptest.NewRequest("POST", "/", bytes.NewBufferString(`{"title":"test","body":"test"}`))
		request.SetPathValue("phone", device.ID)
		request.Header.Set("Authorization", "Bearer "+token)
		request.Header.Set("Idempotency-Key", "test-1")
		response := httptest.NewRecorder()
		s.alert(response, request)
		return response
	}
	if got := send("wrong").Code; got != 401 {
		t.Fatalf("invalid key status %d", got)
	}
	first := send(key.Key)
	second := send(key.Key)
	if first.Code != 202 || second.Code != 202 || first.Body.String() != second.Body.String() {
		t.Fatal("idempotent delivery failed")
	}
	var alert struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(first.Body.Bytes(), &alert); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(ctx, "UPDATE alerts SET sound_id='pulse' WHERE id=$1", alert.ID); err != nil {
		t.Fatal(err)
	}
	transport := &fakeFCM{}
	if !s.dispatchOne(ctx, &http.Client{Transport: transport}, "test") || transport.messages != 1 {
		t.Fatal("dispatch failed")
	}
	if !strings.Contains(transport.body, `"sound_id":"pulse"`) {
		t.Fatalf("sound missing from push payload: %s", transport.body)
	}
	if s.dispatchOne(ctx, &http.Client{Transport: transport}, "test") {
		t.Fatal("unexpected duplicate dispatch")
	}
}

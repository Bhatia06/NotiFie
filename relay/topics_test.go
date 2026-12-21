package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestTopicMembershipAndRotation(t *testing.T) {
	url := os.Getenv("TEST_DATABASE_URL")
	if url == "" {
		t.Skip("TEST_DATABASE_URL is not configured")
	}
	db, err := pgxpool.New(context.Background(), url)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	s := &server{db: db, wake: make(chan struct{}, 1)}
	call := func(h http.HandlerFunc, body, credential, topic, kind string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "/", strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+credential)
		r.SetPathValue("topic", topic)
		r.SetPathValue("kind", kind)
		w := httptest.NewRecorder()
		h(w, r)
		return w
	}
	owner, follower, outsider := random(32), random(32), random(32)
	var followerID string
	for _, credential := range []string{owner, follower, outsider} {
		w := call(s.register, `{"credential":"`+credential+`","token":"test-fcm-token"}`, "", "", "")
		if w.Code != 200 {
			t.Fatalf("register: %d", w.Code)
		}
		if credential == follower {
			var device struct {
				ID string `json:"id"`
			}
			if err := json.Unmarshal(w.Body.Bytes(), &device); err != nil {
				t.Fatal(err)
			}
			followerID = device.ID
		}
	}
	updated := call(s.updateProfile, `{"name":"Asha","phone":"123456789","email":"asha@example.invalid"}`, follower, "", "")
	if updated.Code != 200 {
		t.Fatalf("update profile: %d", updated.Code)
	}
	readProfile := call(s.getProfile, "", follower, "", "")
	if readProfile.Code != 200 || !strings.Contains(readProfile.Body.String(), "Asha") {
		t.Fatalf("read profile: %d %s", readProfile.Code, readProfile.Body.String())
	}
	created := call(s.createTopic, `{"name":"Short staffed"}`, owner, "", "")
	if created.Code != 201 {
		t.Fatalf("create: %d", created.Code)
	}
	var topic struct {
		ID   string `json:"id"`
		Join string `json:"join_key"`
		Send string `json:"send_key"`
	}
	if err := json.Unmarshal(created.Body.Bytes(), &topic); err != nil {
		t.Fatal(err)
	}
	invite := call(s.createInvite, `{}`, owner, topic.ID, "")
	if invite.Code != 201 {
		t.Fatalf("create invite: %d", invite.Code)
	}
	var invitation struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(invite.Body.Bytes(), &invitation); err != nil {
		t.Fatal(err)
	}
	inviteBody := `{"token":"` + invitation.Token + `"}`
	preview := call(s.previewInvite, inviteBody, follower, "", "")
	if preview.Code != 200 || !strings.Contains(preview.Body.String(), "Short staffed") {
		t.Fatalf("preview invite: %d %s", preview.Code, preview.Body.String())
	}
	if got := call(s.redeemInvite, inviteBody, follower, "", "").Code; got != 200 {
		t.Fatalf("redeem invite: %d", got)
	}
	if got := call(s.redeemInvite, inviteBody, follower, "", "").Code; got != 401 {
		t.Fatalf("reused invite: %d", got)
	}
	if got := call(s.previewInvite, inviteBody, follower, "", "").Code; got != 404 {
		t.Fatalf("preview used invite: %d", got)
	}
	ownerMembers := call(s.topicMemberDetails, "", owner, topic.ID, "")
	if ownerMembers.Code != 200 || !strings.Contains(ownerMembers.Body.String(), "Unnamed user") {
		t.Fatalf("owner member fallback: %d %s", ownerMembers.Code, ownerMembers.Body.String())
	}
	if got := call(s.topicMemberDetails, "", outsider, topic.ID, "").Code; got != 401 {
		t.Fatalf("outsider member details: %d", got)
	}
	if got := call(s.topicMemberDetails, "", follower, topic.ID, "").Code; got != 200 {
		t.Fatalf("joined member details: %d", got)
	}
	if got := call(s.joinTopic, `{"join_key":"`+topic.Send+`"}`, follower, topic.ID, "").Code; got != 401 {
		t.Fatalf("send key joined topic: %d", got)
	}
	if got := call(s.joinTopic, `{"join_key":"`+topic.Join+`"}`, follower, topic.ID, "").Code; got != 200 {
		t.Fatalf("join: %d", got)
	}
	members := call(s.topicMemberDetails, "", owner, topic.ID, "")
	if members.Code != 200 || !strings.Contains(members.Body.String(), "Asha") || strings.Contains(members.Body.String(), "123456789") || strings.Contains(members.Body.String(), "asha@example.invalid") {
		t.Fatalf("member privacy: %d %s", members.Code, members.Body.String())
	}
	if got := call(s.rotateTopic, "{}", follower, topic.ID, "join").Code; got != 401 {
		t.Fatalf("follower rotated: %d", got)
	}
	rotated := call(s.rotateTopic, "{}", owner, topic.ID, "join")
	if rotated.Code != 200 {
		t.Fatalf("rotate: %d", rotated.Code)
	}
	var currentJoin struct {
		Key string `json:"key"`
	}
	if err := json.Unmarshal(rotated.Body.Bytes(), &currentJoin); err != nil {
		t.Fatal(err)
	}
	if got := call(s.joinTopic, `{"join_key":"`+topic.Join+`"}`, follower, topic.ID, "").Code; got != 401 {
		t.Fatalf("old join key: %d", got)
	}
	send := func(key string) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "/", strings.NewReader(`{"title":"3 staff short"}`))
		r.SetPathValue("topic", topic.ID)
		r.Header.Set("Authorization", "Bearer "+key)
		r.Header.Set("Idempotency-Key", "shift-1")
		w := httptest.NewRecorder()
		s.topicAlert(w, r)
		return w
	}
	if got := send(topic.Join).Code; got != 401 {
		t.Fatalf("join key sent: %d", got)
	}
	if got := call(s.setTopicSound, `{"sound":"chime"}`, follower, topic.ID, "").Code; got != 401 {
		t.Fatalf("follower changed sound: %d", got)
	}
	if got := call(s.setTopicSound, `{"sound":"unknown"}`, owner, topic.ID, "").Code; got != 400 {
		t.Fatalf("invalid sound accepted: %d", got)
	}
	if got := call(s.setTopicSound, `{"sound":"chime"}`, owner, topic.ID, "").Code; got != 200 {
		t.Fatalf("owner could not set sound: %d", got)
	}
	first := send(topic.Send)
	if got := call(s.setTopicSound, `{"sound":"pulse"}`, owner, topic.ID, "").Code; got != 200 {
		t.Fatalf("owner could not update sound: %d", got)
	}
	second := send(topic.Send)
	if first.Code != 202 || first.Body.String() != second.Body.String() {
		t.Fatalf("idempotent topic send failed: %d %s / %d %s", first.Code, first.Body.String(), second.Code, second.Body.String())
	}
	var event struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(first.Body.Bytes(), &event); err != nil {
		t.Fatal(err)
	}
	var snapshotCount int
	if err := db.QueryRow(context.Background(), "SELECT count(*) FROM alerts WHERE topic_event_id=$1 AND sound_id='chime'", event.ID).Scan(&snapshotCount); err != nil || snapshotCount != 2 {
		t.Fatalf("sound snapshot %d: %v", snapshotCount, err)
	}
	var count int
	if err := db.QueryRow(context.Background(), "SELECT count(*) FROM alerts WHERE topic_event_id=$1", event.ID).Scan(&count); err != nil || count != 2 {
		t.Fatalf("fanout %d: %v", count, err)
	}
	var alertID string
	if err := db.QueryRow(context.Background(), "SELECT id FROM alerts WHERE topic_event_id=$1 AND installation_id=replace($2,'-','')", event.ID, followerID).Scan(&alertID); err != nil {
		t.Fatal(err)
	}
	acknowledge := httptest.NewRequest("POST", "/", nil)
	acknowledge.SetPathValue("alert", alertID)
	acknowledge.Header.Set("Authorization", "Bearer "+owner)
	denied := httptest.NewRecorder()
	s.acknowledge(denied, acknowledge)
	if denied.Code != 404 {
		t.Fatalf("cross-device acknowledgement: %d", denied.Code)
	}
	acknowledge.Header.Set("Authorization", "Bearer "+follower)
	accepted := httptest.NewRecorder()
	s.acknowledge(accepted, acknowledge)
	if accepted.Code != 200 {
		t.Fatalf("acknowledgement: %d", accepted.Code)
	}
	statusRequest := httptest.NewRequest("GET", "/", nil)
	statusRequest.Header.Set("Authorization", "Bearer "+topic.Send)
	statusRequest.SetPathValue("topic", topic.ID)
	statusRequest.SetPathValue("event", event.ID)
	statusResponse := httptest.NewRecorder()
	s.topicStatus(statusResponse, statusRequest)
	var status struct {
		Total        int `json:"total"`
		Acknowledged int `json:"acknowledged"`
	}
	if statusResponse.Code != 200 || json.Unmarshal(statusResponse.Body.Bytes(), &status) != nil || status.Total != 2 || status.Acknowledged != 1 {
		t.Fatalf("topic status: %d %s", statusResponse.Code, statusResponse.Body.String())
	}
	removal := httptest.NewRequest("DELETE", "/", nil)
	removal.SetPathValue("topic", topic.ID)
	removal.SetPathValue("member", followerID)
	removal.Header.Set("Authorization", "Bearer "+owner)
	removed := httptest.NewRecorder()
	s.removeMember(removed, removal)
	if removed.Code != 200 {
		t.Fatalf("remove member: %d", removed.Code)
	}
	if got := call(s.topicMemberDetails, "", follower, topic.ID, "").Code; got != 401 {
		t.Fatalf("removed member details: %d", got)
	}
	if got := call(s.joinTopic, `{"join_key":"`+currentJoin.Key+`"}`, follower, topic.ID, "").Code; got != 401 {
		t.Fatalf("removed member reused old key: %d", got)
	}
	if got := call(s.rotateTopic, "{}", owner, topic.ID, "send").Code; got != 200 {
		t.Fatalf("send rotation: %d", got)
	}
	if got := send(topic.Send).Code; got != 401 {
		t.Fatalf("old send key: %d", got)
	}
	var pendingAlert string
	if err := db.QueryRow(context.Background(), "SELECT id FROM alerts WHERE topic_event_id=$1 AND id<>$2", event.ID, alertID).Scan(&pendingAlert); err != nil {
		t.Fatal(err)
	}
	if got := call(s.deleteTopic, "{}", follower, topic.ID, "").Code; got != 401 {
		t.Fatalf("non-owner deleted topic: %d", got)
	}
	if got := call(s.deleteTopic, "{}", owner, topic.ID, "").Code; got != 200 {
		t.Fatalf("owner could not delete topic: %d", got)
	}
	var exists bool
	if err := db.QueryRow(context.Background(), "SELECT EXISTS(SELECT 1 FROM topics WHERE id=$1)", topic.ID).Scan(&exists); err != nil || exists {
		t.Fatalf("topic still exists: %v, %v", exists, err)
	}
	if err := db.QueryRow(context.Background(), "SELECT EXISTS(SELECT 1 FROM topic_members WHERE topic_id=$1)", topic.ID).Scan(&exists); err != nil || exists {
		t.Fatalf("members still exist: %v, %v", exists, err)
	}
	if err := db.QueryRow(context.Background(), "SELECT EXISTS(SELECT 1 FROM topic_invites WHERE topic_id=$1)", topic.ID).Scan(&exists); err != nil || exists {
		t.Fatalf("invitations still exist: %v, %v", exists, err)
	}
	if err := db.QueryRow(context.Background(), "SELECT EXISTS(SELECT 1 FROM alerts WHERE id=$1 AND delivered_at IS NULL AND acknowledged_at IS NULL AND failed_at IS NULL)", pendingAlert).Scan(&exists); err != nil || exists {
		t.Fatalf("pending delivery survived topic deletion: %v, %v", exists, err)
	}
	if err := db.QueryRow(context.Background(), "SELECT EXISTS(SELECT 1 FROM alerts WHERE id=$1 AND topic_event_id IS NULL)", alertID).Scan(&exists); err != nil || !exists {
		t.Fatalf("acknowledgement record missing: %v, %v", exists, err)
	}
}

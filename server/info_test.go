//go:build linux && amd64

package main

import (
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestBootstrapInfo(t *testing.T) {
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	handler := bootstrapHandler(key, newAuditStore(t.TempDir()))
	request := httptest.NewRequest(http.MethodGet, "/v1/server-info", nil)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusOK { t.Fatalf("unexpected status: %d", response.Code) }
	var info bootstrapInfo
	if err := json.Unmarshal(response.Body.Bytes(), &info); err != nil { t.Fatal(err) }
	if info.SchemaVersion != 1 || info.Name != "SindreDeskServer" { t.Fatalf("unexpected bootstrap identity: %+v", info) }
	if info.IDServerPort != 21116 || info.RelayServerPort != 21117 { t.Fatalf("unexpected ports: %+v", info) }
	if info.PublicKey != key || info.Fingerprint != keyFingerprint(key) { t.Fatalf("key metadata mismatch: %+v", info) }
	if response.Header().Get("Cache-Control") == "" { t.Fatal("bootstrap response must not be cached") }
}

func TestBootstrapRejectsNonGet(t *testing.T) {
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	request := httptest.NewRequest(http.MethodPost, "/v1/server-info", nil)
	response := httptest.NewRecorder()
	bootstrapHandler(key, newAuditStore(t.TempDir())).ServeHTTP(response, request)
	if response.Code != http.StatusMethodNotAllowed { t.Fatalf("unexpected status: %d", response.Code) }
}

func TestKeyFingerprintUsesDecodedPublicKey(t *testing.T) {
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	if keyFingerprint(key) != keyFingerprint(key+"\n") { t.Fatal("fingerprint must ignore trailing whitespace") }
	if keyFingerprint(key) == keyFingerprint(base64.StdEncoding.EncodeToString(make([]byte, 31))) {
		t.Fatal("different public keys must have different fingerprints")
	}
}

func TestServerInfoDoesNotExposePrivateKey(t *testing.T) {
	dir := t.TempDir()
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	if err := os.WriteFile(filepath.Join(dir, "id_ed25519.pub"), []byte(key), 0600); err != nil { t.Fatal(err) }
	info := collectServerInfo(dir)
	data, err := json.Marshal(info)
	if err != nil { t.Fatal(err) }
	if string(data) == "" || contains(string(data), "private_key") { t.Fatalf("unexpected private key field: %s", data) }
}

func contains(value, fragment string) bool {
	for i := 0; i+len(fragment) <= len(value); i++ {
		if value[i:i+len(fragment)] == fragment { return true }
	}
	return false
}

func TestAuditRelayPairAndPeerCorrelation(t *testing.T) {
	dir := t.TempDir()
	store := newAuditStore(dir)
	store.recordServerLine("hbbs", `INFO update_pk DEVICE_A 203.0.113.10:21116 b"peer-a" b"public-a"`)
	store.recordServerLine("hbbs", `INFO update_pk DEVICE_B 203.0.113.20:21116 b"peer-b" b"public-b"`)
	store.recordServerLine("hbbr", `INFO New relay request relay-session-1 from 203.0.113.10:41000`)
	store.recordServerLine("hbbr", `INFO Relayrequest relay-session-1 from 203.0.113.20:42000 got paired`)
	store.recordServerLine("hbbr", `INFO Relay of 203.0.113.20:42000 closed`)

	events, err := readAuditEvents(dir, time.Time{})
	if err != nil { t.Fatal(err) }
	var paired *auditEvent
	for i := range events {
		if events[i].Event == "relay_paired" { paired = &events[i]; break }
	}
	if paired == nil { t.Fatalf("relay pair event missing: %+v", events) }
	if paired.SourceIP != "203.0.113.20" || paired.TargetIP != "203.0.113.10" {
		t.Fatalf("unexpected relay endpoints: %+v", paired)
	}
	if paired.SourceID != "DEVICE_B" || paired.TargetID != "DEVICE_A" {
		t.Fatalf("unexpected best-effort device mapping: %+v", paired)
	}
	if paired.ConnectionType != "relay" || paired.Status != "paired" { t.Fatalf("unexpected relay status: %+v", paired) }
	if paired.Correlation == "" { t.Fatal("IP correlation limitations must be documented in the event") }
	var closed *auditEvent
	for i := range events {
		if events[i].Event == "relay_closed" { closed = &events[i]; break }
	}
	if closed == nil || closed.SessionID != "relay-session-1" || closed.Status != "closed" {
		t.Fatalf("relay close event missing: %+v", events)
	}
}


func TestClientAuditHandlerRecordsObservedIP(t *testing.T) {
	dir := t.TempDir()
	audit := newAuditStore(dir)
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	handler := bootstrapHandler(key, audit)
	post := func(event string) {
		body := `{"event":"` + event + `","source_id":"DEVICE_A","target_id":"DEVICE_B","session_id":"12345","connection_type":"unknown"}`
		request := httptest.NewRequest(http.MethodPost, "/v1/audit", strings.NewReader(body))
		request.Header.Set("Content-Type", "application/json")
		request.RemoteAddr = "203.0.113.77:51000"
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, request)
		if response.Code != http.StatusAccepted { t.Fatalf("unexpected audit status %d: %s", response.Code, response.Body.String()) }
	}
	post("session-authorized")
	time.Sleep(10 * time.Millisecond)
	post("session-closed")
	events, err := readAuditEvents(dir, time.Time{})
	if err != nil { t.Fatal(err) }
	if len(events) != 2 { t.Fatalf("expected two session events, got %d", len(events)) }
	if events[0].Source != "client_reported" || events[0].SourceIP != "203.0.113.77" ||
		events[0].SourceID != "DEVICE_A" || events[0].TargetID != "DEVICE_B" ||
		events[0].Status != "connected" {
		t.Fatalf("unexpected session start event: %+v", events[0])
	}
	if events[1].Status != "disconnected" || events[1].SessionID != "12345" {
		t.Fatalf("unexpected session close event: %+v", events[1])
	}
	if events[1].Correlation == "" { t.Fatal("client report must be marked as unverified") }
}

func TestClientAuditRejectsMalformedEvent(t *testing.T) {
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	handler := bootstrapHandler(key, newAuditStore(t.TempDir()))
	body := `{"event":"unknown","source_id":"A","target_id":"B","session_id":"1"}`
	request := httptest.NewRequest(http.MethodPost, "/v1/audit", strings.NewReader(body))
	request.Header.Set("Content-Type", "application/json")
	request.RemoteAddr = "203.0.113.8:1234"
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusBadRequest { t.Fatalf("unexpected status: %d", response.Code) }
}
func TestAuditRotation(t *testing.T) {
	dir := t.TempDir()
	store := newAuditStore(dir)
	if err := os.WriteFile(store.path, make([]byte, auditMaxBytes), 0600); err != nil { t.Fatal(err) }
	if err := store.append(auditEvent{Source: "test", Event: "rotation"}); err != nil { t.Fatal(err) }
	if _, err := os.Stat(store.path + ".1"); err != nil { t.Fatalf("rotated audit log missing: %v", err) }
}

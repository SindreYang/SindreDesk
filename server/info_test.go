//go:build linux && amd64

package main

import (
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestBootstrapInfo(t *testing.T) {
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	handler := bootstrapHandler(key)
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
	bootstrapHandler(key).ServeHTTP(response, request)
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
}

func TestAuditRotation(t *testing.T) {
	dir := t.TempDir()
	store := newAuditStore(dir)
	if err := os.WriteFile(store.path, make([]byte, auditMaxBytes), 0600); err != nil { t.Fatal(err) }
	if err := store.append(auditEvent{Source: "test", Event: "rotation"}); err != nil { t.Fatal(err) }
	if _, err := os.Stat(store.path + ".1"); err != nil { t.Fatalf("rotated audit log missing: %v", err) }
}

//go:build linux && amd64

package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

const (
	auditMaxBytes = 10 << 20
	auditBackups  = 5
)

type auditEvent struct {
	Timestamp       time.Time `json:"timestamp"`
	Source          string    `json:"source"`
	Event           string    `json:"event"`
	SourceIP        string    `json:"source_ip,omitempty"`
	TargetIP        string    `json:"target_ip,omitempty"`
	SourceID        string    `json:"source_id,omitempty"`
	TargetID        string    `json:"target_id,omitempty"`
	ConnectionType  string    `json:"connection_type,omitempty"`
	Status          string    `json:"status,omitempty"`
	SessionID       string    `json:"session_id,omitempty"`
	DurationSeconds int64     `json:"duration_seconds,omitempty"`
	BytesSent       int64     `json:"bytes_sent,omitempty"`
	BytesReceived   int64     `json:"bytes_received,omitempty"`
	Correlation     string    `json:"correlation,omitempty"`
}

type relayRequest struct {
	ip        string
	requested time.Time
}

type clientAuditRequest struct {
	Event          string `json:"event"`
	SourceID       string `json:"source_id"`
	TargetID       string `json:"target_id"`
	SessionID      string `json:"session_id"`
	ConnectionType string `json:"connection_type"`
}

type clientRateWindow struct {
	start time.Time
	count int
}

type auditStore struct {
	mu            sync.Mutex
	path          string
	pendingRelays map[string]relayRequest
	activeRelays      map[string]string
	activeRelayStart map[string]time.Time
	peerByIP          map[string]string
	clientRate    map[string]clientRateWindow
	activeClients map[string]time.Time
}

func newAuditStore(dir string) *auditStore {
	return &auditStore{
		path: filepath.Join(dir, "connections.jsonl"),
		pendingRelays: make(map[string]relayRequest),
		activeRelays: make(map[string]string),
		activeRelayStart: make(map[string]time.Time),
		peerByIP: make(map[string]string),
		clientRate: make(map[string]clientRateWindow),
		activeClients: make(map[string]time.Time),
	}
}

func (s *auditStore) append(event auditEvent) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if event.Timestamp.IsZero() { event.Timestamp = time.Now().UTC() }
	if err := s.rotateLocked(); err != nil { return err }
	file, err := os.OpenFile(s.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY|syscall.O_NOFOLLOW, 0600)
	if err != nil { return err }
	defer file.Close()
	_ = file.Chmod(0600)
	data, err := json.Marshal(event)
	if err != nil { return err }
	data = append(data, '\n')
	_, err = file.Write(data)
	return err
}

func (s *auditStore) rotateLocked() error {
	info, err := os.Lstat(s.path)
	if err != nil {
		if os.IsNotExist(err) { return nil }
		return err
	}
	if !info.Mode().IsRegular() { return fmt.Errorf("审计日志不是普通文件") }
	if info.Size() < auditMaxBytes { return nil }
	_ = os.Remove(s.path + "." + strconv.Itoa(auditBackups))
	for i := auditBackups - 1; i >= 1; i-- {
		old, next := s.path+"."+strconv.Itoa(i), s.path+"."+strconv.Itoa(i+1)
		if _, err := os.Lstat(old); err == nil {
			if err := os.Rename(old, next); err != nil { return err }
		}
	}
	return os.Rename(s.path, s.path+".1")
}

func auditFiles(path string) []string {
	files := []string{path}
	for i := 1; i <= auditBackups; i++ { files = append(files, path+"."+strconv.Itoa(i)) }
	return files
}

func readAuditEvents(dir string, since time.Time) ([]auditEvent, error) {
	path := filepath.Join(dir, "connections.jsonl")
	var events []auditEvent
	for _, filePath := range auditFiles(path) {
		file, err := os.OpenFile(filePath, os.O_RDONLY|syscall.O_NOFOLLOW, 0)
		if err != nil {
			if os.IsNotExist(err) { continue }
			return nil, err
		}
		scanner := bufio.NewScanner(file)
		scanner.Buffer(make([]byte, 4096), 1<<20)
		for scanner.Scan() {
			var event auditEvent
			if err := json.Unmarshal(scanner.Bytes(), &event); err != nil {
				_ = file.Close()
				return nil, fmt.Errorf("审计日志格式错误 (%s): %w", filePath, err)
			}
			if since.IsZero() || !event.Timestamp.Before(since) { events = append(events, event) }
		}
		scanErr := scanner.Err()
		_ = file.Close()
		if scanErr != nil { return nil, scanErr }
	}
	sort.Slice(events, func(i, j int) bool { return events[i].Timestamp.Before(events[j].Timestamp) })
	return events, nil
}

func (s *auditStore) allowClientReport(ip string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := time.Now()
	window := s.clientRate[ip]
	if window.start.IsZero() || now.Sub(window.start) >= time.Minute {
		window = clientRateWindow{start: now}
	}
	if window.count >= 30 {
		return false
	}
	if len(s.clientRate) > 4096 {
		for key, old := range s.clientRate {
			if now.Sub(old.start) > 10*time.Minute { delete(s.clientRate, key) }
		}
	}
	window.count++
	s.clientRate[ip] = window
	return true
}

func (s *auditStore) recordClientEvent(request clientAuditRequest, sourceIP string) error {
	now := time.Now().UTC()
	key := request.SourceID + "\x00" + request.SessionID
	status := "connected"
	var duration int64
	s.mu.Lock()
	for activeKey, started := range s.activeClients {
		if now.Sub(started) > 24*time.Hour { delete(s.activeClients, activeKey) }
	}
	if request.Event == "session-authorized" {
		s.activeClients[key] = now
	} else {
		status = "disconnected"
		if started, ok := s.activeClients[key]; ok {
			duration = int64(now.Sub(started).Seconds())
			if duration < 0 { duration = 0 }
			delete(s.activeClients, key)
		}
	}
	s.mu.Unlock()
	return s.append(auditEvent{
		Timestamp: now, Source: "client_reported", Event: request.Event,
		SourceIP: sourceIP, SourceID: request.SourceID, TargetID: request.TargetID,
		ConnectionType: request.ConnectionType, Status: status,
		SessionID: request.SessionID, DurationSeconds: duration,
		Correlation: "reported by an authenticated RustDesk session; device IDs are client supplied and the HTTP audit event is not cryptographically signed",
	})
}

var (
	peerRegisteredLog = regexp.MustCompile(`update_pk\s+(\S+)\s+(\[[^\]]+\]:[0-9]+|[^\s]+:[0-9]+)\s+(\S+)`)
	relayPendingLog   = regexp.MustCompile(`New relay request\s+(\S+)\s+from\s+(\S+)`)
	relayPairedLog    = regexp.MustCompile(`Relayrequest\s+(\S+)\s+from\s+(\S+)\s+got paired`)
	relayClosedLog    = regexp.MustCompile(`Relay of\s+(\S+)\s+closed`)
)

func logAddressIP(value string) string {
	host, _, err := net.SplitHostPort(strings.TrimSpace(value))
	if err == nil { return strings.Trim(host, "[]") }
	return strings.Trim(value, "[]")
}

func (s *auditStore) recordServerLine(component, line string) {
	if match := peerRegisteredLog.FindStringSubmatch(line); len(match) == 4 {
		ip, id := logAddressIP(match[2]), strings.Trim(match[1], "\"")
		s.mu.Lock()
		s.peerByIP[ip] = id
		s.mu.Unlock()
		_ = s.append(auditEvent{Source:"server_observed", Event:"peer_registered",
			SourceIP:ip, SourceID:id, Status:"registered",
			Correlation:"hbbs update_pk log; latest device ID associated with this source IP"})
		return
	}
	if match := relayPendingLog.FindStringSubmatch(line); len(match) == 3 {
		uuid, ip := match[1], logAddressIP(match[2])
		s.mu.Lock()
		s.pendingRelays[uuid] = relayRequest{ip:ip, requested:time.Now().UTC()}
		s.mu.Unlock()
		_ = s.append(auditEvent{Source:"server_observed", Event:"relay_request",
			SourceIP:ip, ConnectionType:"relay", Status:"pending", SessionID:uuid, Correlation:component})
		return
	}
	if match := relayPairedLog.FindStringSubmatch(line); len(match) == 3 {
		uuid, currentIP := match[1], logAddressIP(match[2])
		s.mu.Lock()
		pending, ok := s.pendingRelays[uuid]
		sourceID, targetID := s.peerByIP[currentIP], s.peerByIP[pending.ip]
		if ok {
			delete(s.pendingRelays, uuid)
			s.activeRelays[currentIP], s.activeRelays[pending.ip] = uuid, uuid
			s.activeRelayStart[uuid] = time.Now().UTC()
		}
		s.mu.Unlock()
		event := auditEvent{Source:"server_observed", Event:"relay_paired",
			SourceIP:currentIP, ConnectionType:"relay", Status:"paired",
			SessionID:uuid, SourceID:sourceID, Correlation:component}
		if ok {
			event.TargetIP, event.TargetID = pending.ip, targetID
			event.Correlation = "hbbr observed both relay endpoints; device IDs are best-effort IP correlation and may be ambiguous behind shared NAT"
		} else {
			event.Correlation = "hbbr observed a paired relay request but the first endpoint was not present in this process log"
		}
		_ = s.append(event)
		return
	}
	if match := relayClosedLog.FindStringSubmatch(line); len(match) == 2 {
		ip := logAddressIP(match[1])
		s.mu.Lock()
		uuid := s.activeRelays[ip]
		delete(s.activeRelays, ip)
		var duration int64
		if started, ok := s.activeRelayStart[uuid]; ok && uuid != "" {
			duration = int64(time.Since(started).Seconds())
			if duration < 0 { duration = 0 }
			delete(s.activeRelayStart, uuid)
			for endpoint, activeUUID := range s.activeRelays {
				if activeUUID == uuid { delete(s.activeRelays, endpoint) }
			}
		}
		s.mu.Unlock()
		_ = s.append(auditEvent{Source:"server_observed", Event:"relay_closed",
			SourceIP:ip, ConnectionType:"relay", Status:"closed", SessionID:uuid,
			DurationSeconds:duration, Correlation:component})
	}
}

type auditLineWriter struct {
	mu        sync.Mutex
	output    io.Writer
	audit     *auditStore
	component string
	pending   []byte
}

func (w *auditLineWriter) Write(data []byte) (int, error) {
	n, err := w.output.Write(data)
	if err != nil { return n, err }
	w.mu.Lock()
	defer w.mu.Unlock()
	w.pending = append(w.pending, data...)
	for {
		index := -1
		for i, value := range w.pending {
			if value == '\n' { index = i; break }
		}
		if index < 0 { break }
		line := strings.TrimSpace(string(w.pending[:index]))
		w.pending = w.pending[index+1:]
		if line != "" { w.audit.recordServerLine(w.component, line) }
	}
	if len(w.pending) > 64<<10 { w.pending = nil }
	return n, nil
}

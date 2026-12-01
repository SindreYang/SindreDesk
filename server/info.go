//go:build linux && amd64

package main

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"runtime"
	"sort"
	"strings"
	"syscall"
	"time"
)

const (
	bootstrapPort = 21120
	idServerPort  = 21116
	relayPort     = 21117
)

var version = "0.0.13"

type portInfo struct {
	Protocol string `json:"protocol"`
	Port     int    `json:"port"`
	Status   string `json:"status"`
}

type serverInfo struct {
	Name            string     `json:"name"`
	Version         string     `json:"version"`
	Platform        string     `json:"platform"`
	Architecture    string     `json:"architecture"`
	Hostname        string     `json:"hostname"`
	Running         bool       `json:"running"`
	PID             int        `json:"pid,omitempty"`
	StartedAt       string     `json:"started_at,omitempty"`
	UptimeSeconds   int64      `json:"uptime_seconds"`
	LocalIPs        []string   `json:"local_ips"`
	Ports           []portInfo `json:"ports"`
	PublicKey       string     `json:"public_key,omitempty"`
	Fingerprint     string     `json:"fingerprint,omitempty"`
	DataDirectory   string     `json:"data_directory"`
	AuditLog        string     `json:"audit_log"`
	BootstrapPort   int        `json:"bootstrap_port"`
	IDServerPort    int        `json:"id_server_port"`
	RelayServerPort int        `json:"relay_server_port"`
}

type bootstrapInfo struct {
	SchemaVersion   int    `json:"schema_version"`
	Name            string `json:"name"`
	Version         string `json:"version"`
	IDServerPort    int    `json:"id_server_port"`
	RelayServerPort int    `json:"relay_server_port"`
	PublicKey       string `json:"public_key"`
	Fingerprint     string `json:"fingerprint"`
}

func keyFingerprint(key string) string {
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(key))
	if err != nil {
		raw = []byte(strings.TrimSpace(key))
	}
	sum := sha256.Sum256(raw)
	return "sha256:" + hex.EncodeToString(sum[:])
}

func localAddresses() []string {
	interfaces, err := net.Interfaces()
	if err != nil {
		return []string{}
	}
	seen := map[string]bool{}
	var result []string
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 {
			continue
		}
		addresses, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, address := range addresses {
			var ip net.IP
			switch value := address.(type) {
			case *net.IPNet:
				ip = value.IP
			case *net.IPAddr:
				ip = value.IP
			}
			if ip == nil || ip.IsLoopback() || ip.IsUnspecified() {
				continue
			}
			value := ip.String()
			if !seen[value] {
				seen[value] = true
				result = append(result, value)
			}
		}
	}
	sort.Strings(result)
	return result
}

func tcpPortStatus(port int) string {
	conn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", fmt.Sprint(port)), 180*time.Millisecond)
	if err != nil {
		return "closed"
	}
	_ = conn.Close()
	return "listening"
}

func udpPortStatus(port int) string {
	packet, err := net.ListenPacket("udp", net.JoinHostPort("0.0.0.0", fmt.Sprint(port)))
	if err == nil {
		_ = packet.Close()
		return "available"
	}
	return "occupied"
}

func serverRunning(dir string) bool {
	lock, err := os.OpenFile(dir+"/.lock", os.O_RDWR|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return false
	}
	defer lock.Close()
	err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
	if err == nil {
		_ = syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
		return false
	}
	return errors.Is(err, syscall.EWOULDBLOCK)
}

func collectServerInfo(dir string) serverInfo {
	hostname, _ := os.Hostname()
	info := serverInfo{
		Name: "SindreDeskServer", Version: version,
		Platform: runtime.GOOS, Architecture: runtime.GOARCH,
		Hostname: hostname, Running: serverRunning(dir),
		LocalIPs: localAddresses(), DataDirectory: dir,
		AuditLog: dir + "/connections.jsonl",
		BootstrapPort: bootstrapPort, IDServerPort: idServerPort, RelayServerPort: relayPort,
		Ports: []portInfo{
			{Protocol: "tcp", Port: 21115, Status: tcpPortStatus(21115)},
			{Protocol: "tcp", Port: idServerPort, Status: tcpPortStatus(idServerPort)},
			{Protocol: "udp", Port: idServerPort, Status: udpPortStatus(idServerPort)},
			{Protocol: "tcp", Port: relayPort, Status: tcpPortStatus(relayPort)},
			{Protocol: "tcp", Port: 21118, Status: tcpPortStatus(21118)},
			{Protocol: "tcp", Port: 21119, Status: tcpPortStatus(21119)},
			{Protocol: "tcp", Port: bootstrapPort, Status: tcpPortStatus(bootstrapPort)},
		},
	}
	if key, err := publicKey(dir); err == nil {
		info.PublicKey = key
		info.Fingerprint = keyFingerprint(key)
	}
	if data, err := os.ReadFile(dir + "/server.started"); err == nil {
		var started struct {
			PID       int       `json:"pid"`
			StartedAt time.Time `json:"started_at"`
		}
		if json.Unmarshal(data, &started) == nil {
			info.PID = started.PID
			info.StartedAt = started.StartedAt.UTC().Format(time.RFC3339)
			if info.Running {
				info.UptimeSeconds = int64(time.Since(started.StartedAt).Seconds())
				if info.UptimeSeconds < 0 {
					info.UptimeSeconds = 0
				}
			}
		}
	}
	return info
}

func printServerInfo(dir string, asJSON bool) error {
	info := collectServerInfo(dir)
	if asJSON {
		encoder := json.NewEncoder(os.Stdout)
		encoder.SetIndent("", "  ")
		return encoder.Encode(info)
	}
	fmt.Printf("SindreDeskServer %s\n", info.Version)
	fmt.Printf("Platform       : %s/%s\n", info.Platform, info.Architecture)
	fmt.Printf("Hostname       : %s\n", info.Hostname)
	fmt.Printf("Running        : %t\n", info.Running)
	if info.StartedAt != "" {
		fmt.Printf("PID            : %d\n", info.PID)
		fmt.Printf("Started at     : %s\n", info.StartedAt)
	}
	fmt.Printf("Uptime         : %s\n", time.Duration(info.UptimeSeconds)*time.Second)
	fmt.Printf("Local IP       : %s\n", strings.Join(info.LocalIPs, ", "))
	fmt.Printf("Data directory : %s\n", info.DataDirectory)
	fmt.Printf("Audit log      : %s\n", info.AuditLog)
	fmt.Printf("ID Server      : TCP/UDP %d\n", info.IDServerPort)
	fmt.Printf("Relay Server   : TCP %d\n", info.RelayServerPort)
	fmt.Printf("Bootstrap API  : TCP %d\n", info.BootstrapPort)
	fmt.Println("Ports:")
	for _, port := range info.Ports {
		fmt.Printf("  %-3s %-5d %s\n", strings.ToUpper(port.Protocol), port.Port, port.Status)
	}
	if info.PublicKey != "" {
		fmt.Printf("Public key     : %s\n", info.PublicKey)
		fmt.Printf("Fingerprint    : %s\n", info.Fingerprint)
	} else {
		fmt.Println("Public key     : not generated yet")
	}
	fmt.Println("Private key    : protected (not displayed)")
	return nil
}

func clientAuditHandler(audit *auditStore) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if !strings.HasPrefix(strings.ToLower(r.Header.Get("Content-Type")), "application/json") {
			http.Error(w, "application/json required", http.StatusUnsupportedMediaType)
			return
		}
		host, _, err := net.SplitHostPort(r.RemoteAddr)
		if err != nil { host = r.RemoteAddr }
		ip := strings.Trim(host, "[]")
		if !audit.allowClientReport(ip) {
			http.Error(w, "rate limit exceeded", http.StatusTooManyRequests)
			return
		}
		var request clientAuditRequest
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<10))
		decoder.DisallowUnknownFields()
		if err := decoder.Decode(&request); err != nil {
			http.Error(w, "invalid event", http.StatusBadRequest)
			return
		}
		if request.Event != "session-authorized" && request.Event != "session-closed" {
			http.Error(w, "unsupported event", http.StatusBadRequest)
			return
		}
		validID := func(value string) bool {
			if len(value) == 0 || len(value) > 128 { return false }
			for _, char := range value {
				if !(char >= 'a' && char <= 'z' || char >= 'A' && char <= 'Z' ||
					char >= '0' && char <= '9' || char == '_' || char == '-' || char == '.') {
					return false
				}
			}
			return true
		}
		if !validID(request.SourceID) || !validID(request.TargetID) || !validID(request.SessionID) {
			http.Error(w, "invalid identity fields", http.StatusBadRequest)
			return
		}
		switch request.ConnectionType {
		case "", "unknown", "lan_direct", "p2p", "relay":
			if request.ConnectionType == "" { request.ConnectionType = "unknown" }
		default:
			http.Error(w, "invalid connection type", http.StatusBadRequest)
			return
		}
		if err := audit.recordClientEvent(request, ip); err != nil {
			http.Error(w, "failed to record event", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.WriteHeader(http.StatusAccepted)
	}
}

func bootstrapHandler(key string, audit *auditStore) http.Handler {
	payload := bootstrapInfo{
		SchemaVersion: 1, Name: "SindreDeskServer", Version: version,
		IDServerPort: idServerPort, RelayServerPort: relayPort,
		PublicKey: key, Fingerprint: keyFingerprint(key),
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		w.WriteHeader(http.StatusNoContent)
	})
	mux.HandleFunc("/v1/audit", clientAuditHandler(audit))
	mux.HandleFunc("/v1/server-info", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store, max-age=0")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		_ = json.NewEncoder(w).Encode(payload)
	})
	return mux
}

func startBootstrapServer(ctx context.Context, key string, audit *auditStore) (*http.Server, <-chan error, error) {
	listener, err := net.Listen("tcp", net.JoinHostPort("0.0.0.0", fmt.Sprint(bootstrapPort)))
	if err != nil {
		return nil, nil, fmt.Errorf("TCP %d bootstrap API 不可用: %w", bootstrapPort, err)
	}
	server := &http.Server{Handler: bootstrapHandler(key, audit), ReadHeaderTimeout: 3 * time.Second, IdleTimeout: 15 * time.Second}
	result := make(chan error, 1)
	go func() { result <- server.Serve(listener) }()
	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = server.Shutdown(shutdownCtx)
	}()
	return server, result, nil
}

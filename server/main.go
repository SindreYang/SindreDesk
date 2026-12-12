//go:build linux && amd64

package main

import (
	"context"
	"embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

//go:embed payload/*
var payload embed.FS

func publicKey(dir string) (string, error) {
	b, err := os.ReadFile(filepath.Join(dir, "id_ed25519.pub"))
	if err != nil {
		return "", err
	}
	key := strings.TrimSpace(string(b))
	raw, err := base64.StdEncoding.DecodeString(key)
	if err != nil || len(raw) != 32 {
		return "", errors.New("服务端公钥格式无效")
	}
	return key, nil
}

func stateDir() (string, error) {
	if p := os.Getenv("SINDREDESK_DATA_DIR"); p != "" {
		return filepath.Abs(p)
	}
	if os.Geteuid() == 0 {
		if info, err := os.Stat("/var/lib/sindredesk"); err == nil && info.IsDir() {
			return "/var/lib/sindredesk", nil
		}
	}
	p, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(p, "sindredesk-server"), nil
}

func extract(dir, name string) (string, error) {
	data, err := payload.ReadFile("payload/" + name)
	if err != nil {
		return "", fmt.Errorf("缺少内嵌 %s，请使用 build-server.sh 构建: %w", name, err)
	}
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, data, 0700); err != nil {
		return "", err
	}
	return p, nil
}

type childResult struct {
	name string
	err  error
}

// 停机与子进程退出可能同时就绪，不把计划内停机当作故障。
func childExitError(ctx context.Context, result childResult, beforeReady bool) error {
	if ctx.Err() != nil {
		return nil
	}
	action := "意外退出"
	if beforeReady {
		action = "就绪前退出"
	}
	if result.err != nil {
		return fmt.Errorf("%s %s: %w", result.name, action, result.err)
	}
	return fmt.Errorf("%s %s", result.name, action)
}

func start(ctx context.Context, path, dir string, results chan<- childResult, audit *auditStore, args ...string) error {
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Dir = dir
	name := filepath.Base(path)
	cmd.Stdout = &auditLineWriter{output: os.Stdout, audit: audit, component: name}
	cmd.Stderr = &auditLineWriter{output: os.Stderr, audit: audit, component: name + "_stderr"}
	cmd.Cancel = func() error { return cmd.Process.Signal(syscall.SIGTERM) }
	cmd.WaitDelay = 5 * time.Second
	if err := cmd.Start(); err != nil {
		return err
	}
	go func() { results <- childResult{name, cmd.Wait()} }()
	return nil
}

func run() error {
	dir, err := stateDir()
	if err != nil {
		return err
	}
	syscall.Umask(0077)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	info, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !info.IsDir() || info.Mode().Perm()&0077 != 0 {
		return errors.New("数据目录必须为非符号链接且权限为 0700 或更严格")
	}

	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "key":
			if len(os.Args) != 2 {
				return errors.New("用法: SindreDeskServer key")
			}
			key, err := publicKey(dir)
			if err != nil {
				return err
			}
			fmt.Println(key)
			return nil
		case "info":
			asJSON := len(os.Args) == 3 && os.Args[2] == "--json"
			if len(os.Args) > 3 || (len(os.Args) == 3 && !asJSON) {
				return errors.New("用法: SindreDeskServer info [--json]")
			}
			return printServerInfo(dir, asJSON)
		case "status":
			if len(os.Args) != 2 {
				return errors.New("用法: SindreDeskServer status")
			}
			if !serverRunning(dir) {
				return errors.New("服务未运行")
			}
			if !portsReady() {
				return errors.New("服务进程存在，但 TCP 服务端口未就绪")
			}
			fmt.Println("服务运行中；ID、Relay 与 Bootstrap TCP 端口可达")
			return nil
		case "connections":
			if len(os.Args) != 2 && !(len(os.Args) == 3 && os.Args[2] == "--json") {
				return errors.New("用法: SindreDeskServer connections [--json]")
			}
			events, err := readAuditEvents(dir, time.Time{})
			if err != nil {
				return err
			}
			if len(os.Args) == 3 {
				encoder := json.NewEncoder(os.Stdout)
				encoder.SetIndent("", "  ")
				return encoder.Encode(events)
			}
			start := len(events) - 30
			if start < 0 {
				start = 0
			}
			fmt.Printf("%-25s %-18s %-8s %-18s %-18s %-24s %-24s %s\n", "TIME", "EVENT", "TYPE", "SOURCE ID", "TARGET ID", "SOURCE IP", "TARGET IP", "STATUS")
			for _, event := range events[start:] {
				fmt.Printf("%-25s %-18s %-8s %-18s %-18s %-24s %-24s %s\n",
					event.Timestamp.Format(time.RFC3339), event.Event, event.ConnectionType,
					event.SourceID, event.TargetID, event.SourceIP, event.TargetIP, event.Status)
			}
			return nil
		case "export":
			return exportAudit(dir, os.Args[2:])
		case "help", "--help", "-h":
			printHelp()
			return nil
		case "version", "--version":
			fmt.Println(version)
			return nil
		default:
			return fmt.Errorf("未知命令 %q；运行 SindreDeskServer help 查看用法", os.Args[1])
		}
	}

	lock, err := os.OpenFile(filepath.Join(dir, ".lock"), os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return fmt.Errorf("无法获取数据目录锁: %w", err)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)

	if err := checkPortsAvailable(); err != nil {
		return err
	}
	audit := newAuditStore(dir)
	started, _ := json.Marshal(struct {
		PID       int       `json:"pid"`
		StartedAt time.Time `json:"started_at"`
	}{os.Getpid(), time.Now().UTC()})
	if err := os.WriteFile(filepath.Join(dir, "server.started"), started, 0600); err != nil {
		return err
	}
	defer os.Remove(filepath.Join(dir, "server.started"))

	bin, err := os.MkdirTemp(dir, ".bin-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(bin)
	hbbs, err := extract(bin, "hbbs")
	if err != nil {
		return err
	}
	hbbr, err := extract(bin, "hbbr")
	if err != nil {
		return err
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, cancel := context.WithCancel(ctx)
	results := make(chan childResult, 2)
	running := 0
	defer func() {
		cancel()
		for running > 0 {
			<-results
			running--
		}
	}()

	args := []string{"-k", "_"}
	if relay := strings.TrimSpace(os.Getenv("SINDREDESK_RELAY")); relay != "" {
		args = append(args, "-r", relay)
	}
	if err := start(ctx, hbbs, dir, results, audit, args...); err != nil {
		return err
	}
	running++

	timeout := time.NewTimer(20 * time.Second)
	defer timeout.Stop()
	tick := time.NewTicker(100 * time.Millisecond)
	defer tick.Stop()
	var key string
	for key == "" {
		select {
		case <-ctx.Done():
			return nil
		case result := <-results:
			running--
			return childExitError(ctx, result, true)
		case <-timeout.C:
			return errors.New("等待服务端公钥超时")
		case <-tick.C:
			key, _ = publicKey(dir)
		}
	}

	if err := start(ctx, hbbr, dir, results, audit, "-k", "_"); err != nil {
		return err
	}
	running++
	bootstrap, bootstrapErrors, err := startBootstrapServer(key, audit)
	if err != nil {
		return err
	}

	defer func() {
		cancel()
		shutdownCtx, stopShutdown := context.WithTimeout(context.Background(), 3*time.Second)
		defer stopShutdown()
		if err := bootstrap.Shutdown(shutdownCtx); err != nil {
			_ = bootstrap.Close()
		}
	}()

	readyDeadline := time.NewTimer(20 * time.Second)
	defer readyDeadline.Stop()
	for !portsReady() {
		select {
		case <-ctx.Done():
			return nil
		case result := <-results:
			running--
			return childExitError(ctx, result, true)
		case err := <-bootstrapErrors:
			return childExitError(ctx, childResult{"Bootstrap API", err}, true)
		case <-readyDeadline.C:
			return errors.New("等待 TCP 21115–21117、21120 就绪超时")
		case <-tick.C:
		}
	}

	fmt.Println("服务端公钥:", key)
	fmt.Println("数据目录:", dir)
	fmt.Println("TCP 21115–21117、21120 已就绪；等待连接")
	select {
	case <-ctx.Done():
		return nil
	case err := <-bootstrapErrors:
		return childExitError(ctx, childResult{"Bootstrap API", err}, false)
	case result := <-results:
		running--
		return childExitError(ctx, result, false)
	}
}

func printHelp() {
	fmt.Println("SindreDeskServer")
	fmt.Println("  info [--json]                  显示服务器信息")
	fmt.Println("  status                         查看运行状态")
	fmt.Println("  key                            显示服务器公钥")
	fmt.Println("  connections [--json]           查看连接审计")
	fmt.Println("  export --format json [--since 7d] [--output file]  导出连接记录")
	fmt.Println("  version                        显示版本")
}

func exportAudit(dir string, args []string) error {
	flags := flag.NewFlagSet("export", flag.ContinueOnError)
	format := flags.String("format", "json", "导出格式")
	sinceValue := flags.String("since", "", "时间范围，例如 24h、7d、30d")
	output := flags.String("output", "", "输出文件；默认输出到标准输出")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if *format != "json" {
		return errors.New("目前仅支持 --format json")
	}
	var since time.Time
	if *sinceValue != "" {
		value := strings.TrimSpace(*sinceValue)
		if strings.HasSuffix(value, "d") {
			days, err := strconv.Atoi(strings.TrimSuffix(value, "d"))
			if err != nil || days < 1 || days > 3650 {
				return errors.New("--since 天数必须为 1–3650")
			}
			since = time.Now().Add(-time.Duration(days) * 24 * time.Hour)
		} else {
			duration, err := time.ParseDuration(value)
			if err != nil || duration <= 0 {
				return errors.New("--since 例如 24h、7d 或 30d")
			}
			since = time.Now().Add(-duration)
		}
	}
	events, err := readAuditEvents(dir, since)
	if err != nil {
		return err
	}
	var writer io.Writer = os.Stdout
	var file *os.File
	if *output != "" {
		file, err = os.OpenFile(*output, os.O_CREATE|os.O_TRUNC|os.O_WRONLY|syscall.O_NOFOLLOW, 0600)
		if err != nil {
			return err
		}
		defer file.Close()
		_ = file.Chmod(0600)
		writer = file
	}
	encoder := json.NewEncoder(writer)
	encoder.SetIndent("", "  ")
	return encoder.Encode(events)
}

func portsReady() bool {
	for _, port := range []string{"21115", "21116", "21117", "21120"} {
		conn, err := net.DialTimeout("tcp", net.JoinHostPort("127.0.0.1", port), 150*time.Millisecond)
		if err != nil {
			return false
		}
		_ = conn.Close()
	}
	return true
}

func main() {
	if err := run(); err != nil {
		log.Fatal(err)
	}
}

func checkPortsAvailable() error {
	for _, port := range []string{"21115", "21116", "21117", "21120"} {
		listener, err := net.Listen("tcp", ":"+port)
		if err != nil {
			return fmt.Errorf("TCP %s 不可用: %w", port, err)
		}
		_ = listener.Close()
	}
	listener, err := net.ListenPacket("udp", ":21116")
	if err != nil {
		return fmt.Errorf("UDP 21116 不可用: %w", err)
	}
	return listener.Close()
}

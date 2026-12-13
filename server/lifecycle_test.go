//go:build linux && amd64

package main

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

func TestChildExitError(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	childErr := errors.New("child failed")

	if err := childExitError(ctx, childResult{"hbbs", nil}, true); err == nil || !strings.Contains(err.Error(), "就绪前退出") {
		t.Fatalf("就绪前即使子进程正常退出也应失败: %v", err)
	}
	if err := childExitError(ctx, childResult{"hbbr", childErr}, false); !errors.Is(err, childErr) {
		t.Fatalf("应保留意外退出的原因: %v", err)
	}
	cancel()
	for _, beforeReady := range []bool{true, false} {
		if err := childExitError(ctx, childResult{"hbbr", childErr}, beforeReady); err != nil {
			t.Fatalf("计划内停机不能报子进程故障: %v", err)
		}
	}
}

func TestCancelStopsAndReapsChild(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	results := make(chan childResult, 1)
	dir := t.TempDir()
	if err := start(ctx, "/bin/sleep", dir, results, newAuditStore(dir), "30"); err != nil {
		t.Fatal(err)
	}
	cancel()
	select {
	case result := <-results:
		if err := childExitError(ctx, result, false); err != nil {
			t.Fatal(err)
		}
	case <-time.After(8 * time.Second):
		t.Fatal("子进程未在限定时间内退出并被回收")
	}
}

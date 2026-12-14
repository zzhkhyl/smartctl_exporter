// Copyright 2026 The Prometheus Authors
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

//go:build windows

package main

import (
	"context"
	"log/slog"
	"testing"
	"time"

	"golang.org/x/sys/windows/svc"
)

func TestServiceHandlerReportsRunningAndStops(t *testing.T) {
	requests := make(chan svc.ChangeRequest)
	changes := make(chan svc.Status, 8)
	exporterStopped := make(chan struct{})

	handler := &serviceHandler{
		logger: slog.New(slog.DiscardHandler),
		run: func(ctx context.Context) error {
			<-ctx.Done()
			close(exporterStopped)
			return nil
		},
	}

	type result struct {
		svcSpecific bool
		exitCode    uint32
	}
	done := make(chan result, 1)
	go func() {
		svcSpecific, exitCode := handler.Execute(nil, requests, changes)
		done <- result{svcSpecific, exitCode}
	}()

	expectServiceState(t, changes, svc.StartPending)
	expectServiceState(t, changes, svc.Running)

	requests <- svc.ChangeRequest{Cmd: svc.Stop}

	expectServiceState(t, changes, svc.StopPending)
	expectServiceState(t, changes, svc.Stopped)

	select {
	case res := <-done:
		if res.svcSpecific || res.exitCode != 0 {
			t.Fatalf("Execute() = (%v, %d), want (false, 0)", res.svcSpecific, res.exitCode)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Execute did not return after Stop")
	}

	select {
	case <-exporterStopped:
	default:
		t.Fatal("exporter context was not cancelled on Stop")
	}
}

func expectServiceState(t *testing.T, changes <-chan svc.Status, want svc.State) {
	t.Helper()
	select {
	case got := <-changes:
		if got.State != want {
			t.Fatalf("service state = %v, want %v", got.State, want)
		}
	case <-time.After(5 * time.Second):
		t.Fatalf("timed out waiting for service state %v", want)
	}
}

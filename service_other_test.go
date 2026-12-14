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

//go:build !windows

package main

import (
	"context"
	"log/slog"
	"strings"
	"testing"
)

func TestRunAsServiceUnsupported(t *testing.T) {
	err := runAsService(slog.New(slog.DiscardHandler), func(context.Context) error {
		t.Fatal("run must not be called on a non-Windows platform")
		return nil
	})
	if err == nil || !strings.Contains(err.Error(), "only supported on Windows") {
		t.Fatalf("runAsService() = %v, want an only-supported-on-Windows error", err)
	}
}

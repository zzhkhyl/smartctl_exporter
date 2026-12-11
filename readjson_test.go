// Copyright The Prometheus Authors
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

package main

import (
	"log/slog"
	"slices"
	"testing"
)

func TestBuildSMARTctlArgsSSDStatisticsOptIn(t *testing.T) {
	oldSSDStatistics, oldPowerMode := *smartctlSSDStatistics, *smartctlPowerModeCheck
	t.Cleanup(func() {
		*smartctlSSDStatistics, *smartctlPowerModeCheck = oldSSDStatistics, oldPowerMode
	})

	device := Device{Name: "/dev/sda", Type: "sat", Label: "sda"}
	baseArgs := []string{"--json", "--info", "--health", "--attributes", "--capabilities", "--tolerance=verypermissive", "--nocheck=standby", "--format=brief", "--log=error"}

	*smartctlPowerModeCheck = "standby"
	*smartctlSSDStatistics = false
	want := append(slices.Clone(baseArgs), "--device=sat", "/dev/sda")
	if got := buildSMARTctlArgs(device); !slices.Equal(got, want) {
		t.Errorf("disabled: args = %q, want %q", got, want)
	}

	*smartctlSSDStatistics = true
	want = append(slices.Clone(baseArgs), "--log=devstat,7", "--device=sat", "/dev/sda")
	if got := buildSMARTctlArgs(device); !slices.Equal(got, want) {
		t.Errorf("enabled: args = %q, want %q", got, want)
	}

	// The opt-in switch must not change the configured power mode.
	*smartctlPowerModeCheck = "idle"
	want = append([]string{"--json", "--info", "--health", "--attributes", "--capabilities", "--tolerance=verypermissive", "--nocheck=idle", "--format=brief", "--log=error"}, "--log=devstat,7", "--device=sat", "/dev/sda")
	if got := buildSMARTctlArgs(device); !slices.Equal(got, want) {
		t.Errorf("custom power mode: args = %q, want %q", got, want)
	}
}

func TestJSONIsOk(t *testing.T) {
	logger := slog.New(slog.DiscardHandler)
	errorLogFailed := `{"string": "Read 16 entries from Error Information Log failed: PRP Offset Invalid (0x013)", "severity": "error"}`

	tests := []struct {
		name string
		json string
		want bool
	}{
		{
			name: "no messages",
			json: `{"smart_status": {"passed": true}}`,
			want: true,
		},
		{
			name: "warning only",
			json: `{"smartctl": {"messages": [{"string": "Warning: ATA error count 3", "severity": "warning"}]}}`,
			want: true,
		},
		{
			name: "error with S.M.A.R.T. status",
			json: `{"smartctl": {"messages": [` + errorLogFailed + `], "exit_status": 4}, "smart_status": {"passed": true}}`,
			want: true,
		},
		{
			name: "error without S.M.A.R.T. status",
			json: `{"smartctl": {"messages": [{"string": "Smartctl open device: /dev/sdz failed: No such device", "severity": "error"}], "exit_status": 2}}`,
			want: false,
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if got := jsonIsOk(logger, parseJSON(test.json)); got != test.want {
				t.Errorf("jsonIsOk() = %v, want %v", got, test.want)
			}
		})
	}
}

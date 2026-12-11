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
	"os"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/tidwall/gjson"
)

// The sample is a smartctl 7.5 --json report for a SATA SSD collected with
// --log=devstat,7; page 7 carries the real endurance used.
const sataSSDSample = "testdata/sat-Samsung_SSD_870_EVO-S5Y3NJ0R123456A-sda.json"

func TestATASSDPage7Statistics(t *testing.T) {
	data, err := os.ReadFile(sataSSDSample)
	if err != nil {
		t.Fatal(err)
	}
	device := Device{Name: "/dev/sda", Type: "sat", Label: "sda"}
	jsonCache.Store(device, JSONCache{JSON: gjson.ParseBytes(data), LastCollect: time.Now().Add(time.Hour)})
	t.Cleanup(func() { jsonCache.Delete(device) })

	registry := prometheus.NewPedanticRegistry()
	collector := &SMARTctlManagerCollector{
		Devices: []Device{device},
		logger:  slog.New(slog.DiscardHandler),
	}
	if err := registry.Register(collector); err != nil {
		t.Fatalf("register collector: %v", err)
	}
	families, err := registry.Gather()
	if err != nil {
		t.Fatalf("gather SATA SSD metrics: %v", err)
	}

	var found int
	for _, family := range families {
		if family.GetName() != "smartctl_device_statistics" {
			continue
		}
		for _, metric := range family.GetMetric() {
			labels := make(map[string]string)
			for _, label := range metric.GetLabel() {
				labels[label.GetName()] = label.GetValue()
			}
			if labels["statistic_table"] != "Solid State Device Statistics" ||
				labels["statistic_name"] != "Percentage Used Endurance Indicator" {
				continue
			}
			found++
			if got := metric.GetGauge().GetValue(); got != 12 {
				t.Errorf("Percentage Used Endurance Indicator = %v, want 12", got)
			}
			if labels["device"] != "sda" || labels["statistic_flags_long"] != "valid" {
				t.Errorf("unexpected labels: %v", labels)
			}
		}
	}
	if found != 1 {
		t.Fatalf("found %d Percentage Used Endurance Indicator metrics, want 1", found)
	}
}

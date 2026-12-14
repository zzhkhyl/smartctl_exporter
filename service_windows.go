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
	"fmt"
	"log/slog"
	"time"

	"golang.org/x/sys/windows/svc"
)

// serviceName must match the Name set by ServiceInstall in
// packaging/windows/smartctl_exporter.wxs.
const serviceName = "smartctl_exporter"

// runAsService hands control to the Windows Service Control Manager. run is
// the exporter's main loop; it must block until ctx is cancelled and then
// return after shutting its HTTP server down.
func runAsService(logger *slog.Logger, run func(context.Context) error) error {
	isService, err := svc.IsWindowsService()
	if err != nil {
		return fmt.Errorf("detect Windows service context: %w", err)
	}
	if !isService {
		return fmt.Errorf("--service requires the process to be started by the Windows Service Control Manager")
	}

	logger.Info("Running as Windows service", "name", serviceName)
	return svc.Run(serviceName, &serviceHandler{logger: logger, run: run})
}

type serviceHandler struct {
	logger *slog.Logger
	run    func(context.Context) error
}

// Execute implements svc.Handler. It starts the exporter, reports Running so
// the SCM (and therefore the MSI) stops waiting, and on Stop/Shutdown cancels
// the exporter context so the HTTP server shuts down gracefully.
func (h *serviceHandler) Execute(_ []string, requests <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	const accepted = svc.AcceptStop | svc.AcceptShutdown

	changes <- svc.Status{State: svc.StartPending}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	errCh := make(chan error, 1)
	go func() { errCh <- h.run(ctx) }()

	changes <- svc.Status{State: svc.Running, Accepts: accepted}

	for {
		select {
		case err := <-errCh:
			if err != nil {
				h.logger.Error("Exporter stopped with an error", "err", err)
				changes <- svc.Status{State: svc.Stopped, Win32ExitCode: 1}
				return false, 1
			}
			changes <- svc.Status{State: svc.Stopped}
			return false, 0
		case req := <-requests:
			switch req.Cmd {
			case svc.Interrogate:
				changes <- req.CurrentStatus
			case svc.Stop, svc.Shutdown:
				h.logger.Info("Windows service stop requested")
				changes <- svc.Status{State: svc.StopPending}
				cancel()
				select {
				case err := <-errCh:
					if err != nil {
						h.logger.Error("Error shutting down the exporter", "err", err)
					}
				case <-time.After(30 * time.Second):
					h.logger.Error("Timed out waiting for the exporter to shut down")
				}
				changes <- svc.Status{State: svc.Stopped}
				return false, 0
			default:
				h.logger.Warn("Unsupported service control request", "cmd", req.Cmd)
			}
		}
	}
}

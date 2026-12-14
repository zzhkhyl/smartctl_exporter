# Copyright 2022 The Prometheus Authors
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Needs to be defined before including Makefile.common to auto-generate targets
DOCKER_ARCHS ?= amd64 arm64
DOCKER_REPO  ?= prometheuscommunity

include Makefile.common

STATICCHECK_IGNORE =

DOCKER_IMAGE_NAME ?= smartctl-exporter

# Release archives for the fork: .tar.gz for linux/amd64 and linux/arm64, and
# .zip for windows/amd64. promu always writes a windows .tar.gz too; remove it
# (and any stale checksum file) before generating checksums, so the windows
# .tar.gz is neither published nor listed in sha256sums.txt.
.PHONY: release-tarballs
release-tarballs: promu
	@echo ">> building release tarballs"
	$(PROMU) crossbuild tarballs
	rm -f .tarballs/*windows*.tar.gz .tarballs/sha256sums.txt
	$(PROMU) checksum .tarballs

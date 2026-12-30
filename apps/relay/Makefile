.PHONY: help test vet build build-linux run probes deploy clean

BUILD_DIR := .build
BIN       := $(BUILD_DIR)/codans-relay

# Overridable on the command line; CI passes them from the DEPLOY_* secrets.
DEPLOY_HOST := root@162.243.195.13
DEPLOY_KEY  := ~/.ssh/deploy
DEPLOY_ROOT := /opt/codans-relay
# Extra ssh/scp options, e.g. "-o Port=2222 -o BatchMode=yes".
SSH_OPTS    :=
SSH         := ssh -i $(DEPLOY_KEY) $(SSH_OPTS)
SCP         := scp -i $(DEPLOY_KEY) $(SSH_OPTS)

help:
	@echo "apps/relay Makefile targets:"
	@echo "  test         - go vet + go test -race"
	@echo "  build        - Build codans-relay for this host into $(BUILD_DIR)/"
	@echo "  build-linux  - Build a static linux/amd64 binary at $(BIN)"
	@echo "  run          - Build and run locally on 127.0.0.1:3050 (data in ./data)"
	@echo "  probes       - Check deploy/healthcheck (the nanops-vm probe gate)"
	@echo "  deploy       - probes, build-linux, upload a release to $(DEPLOY_HOST), activate it"
	@echo "  clean        - Remove $(BUILD_DIR)/"

test:
	go vet ./...
	go test -race ./...

build:
	go build -o $(BUILD_DIR)/host/codans-relay ./cmd/codans-relay

run: build
	$(BUILD_DIR)/host/codans-relay -listen 127.0.0.1:3050 -data ./data

build-linux:
	GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o $(BIN) ./cmd/codans-relay

# Same shape as the other projects on the VM: one tarball to /tmp, then
# `bin/activate.sh <tarball> <name>` (release name = <UTC timestamp>-<short
# sha>), which extracts it under releases/, swaps `current`, restarts the
# unit, runs the probes in deploy/healthcheck and rolls back if one fails.
# activate.sh updates itself from each release; it is installed here only
# when the VM has none yet. The Caddy snippet is installed separately (see
# README), since reloading Caddy touches every site on the VM.
deploy: probes build-linux
	@set -e; \
	release="$$(date -u +%Y%m%d-%H%M%S)-$$(git rev-parse --short HEAD)"; \
	tarball="$(BUILD_DIR)/codans-relay-$$release.tgz"; \
	remote="/tmp/codans-relay-$$release.tgz"; \
	activate="$(DEPLOY_ROOT)/bin/activate.sh"; \
	stage="$(BUILD_DIR)/stage"; \
	rm -rf "$$stage" && mkdir -p "$$stage/deploy"; \
	cp $(BIN) "$$stage/"; \
	cp deploy/codans-relay.service deploy/codans-relay.caddy deploy/activate.sh deploy/healthcheck "$$stage/deploy/"; \
	git rev-parse HEAD > "$$stage/SHA"; \
	date -u +%Y-%m-%dT%H:%M:%SZ > "$$stage/BUILT_AT"; \
	COPYFILE_DISABLE=1 tar --no-xattrs -czf "$$tarball" -C "$$stage" .; \
	echo "==> uploading release $$release"; \
	$(SCP) "$$tarball" "$(DEPLOY_HOST):$$remote"; \
	$(SSH) $(DEPLOY_HOST) "test -x $$activate || { mkdir -p $(DEPLOY_ROOT)/bin && tar -xzOf $$remote ./deploy/activate.sh > $$activate && chmod 755 $$activate; }; bash $$activate $$remote $$release"

# The nanops-vm probe gate: no deploy without a valid deploy/healthcheck that
# has at least one loopback probe. The same rules as nanops' `check.py probes`,
# which lives in a private repo CI cannot read.
probes:
	@awk -v f=deploy/healthcheck ' \
	  /^[[:space:]]*(#|$$)/ { next } \
	  NF < 2 || NF > 3 { printf "%s:%d: want <name> <url> [<status>]\n", f, NR; bad = 1; next } \
	  $$1 !~ /^[a-z0-9-]+$$/ { printf "%s:%d: name %s must match [a-z0-9-]+\n", f, NR, $$1; bad = 1 } \
	  seen[$$1]++ { printf "%s:%d: duplicate name %s\n", f, NR, $$1; bad = 1 } \
	  $$2 !~ /^https?:\/\// { printf "%s:%d: %s is not an http(s) URL\n", f, NR, $$2; bad = 1 } \
	  NF == 3 && $$3 !~ /^[1-5][0-9][0-9]$$/ { printf "%s:%d: bad status %s\n", f, NR, $$3; bad = 1 } \
	  $$2 ~ /^http:\/\/127\.0\.0\.1:[0-9]+\// { loopback = 1 } \
	  END { if (!loopback) { printf "%s: no http://127.0.0.1:<port>/ probe\n", f; bad = 1 } exit bad }' deploy/healthcheck
	@echo "deploy/healthcheck: ok"

clean:
	rm -rf $(BUILD_DIR)

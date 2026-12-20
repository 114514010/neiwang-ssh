# neiwang-ssh 构建
GO ?= go
export GOTOOLCHAIN ?= local
VERSION := 1.3.0
LDFLAGS := -s -w
# -buildvcs=false：仓库里带 .git 时 Go 会把提交信息嵌进二进制，导致同一源码产出不同哈希
BUILDVCS := -buildvcs=false
DIST := dist

.PHONY: all linux arm64 mac test vet fmt clean vuln

all: linux arm64

linux:
	cd go && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 $(GO) build -trimpath $(BUILDVCS) -ldflags "$(LDFLAGS)" -o ../$(DIST)/publish-linux-amd64 .
	cd go && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 $(GO) build -trimpath $(BUILDVCS) -ldflags "$(LDFLAGS)" -o ../$(DIST)/sshdsrv-linux-amd64 ./sshdsrv

arm64:
	cd go && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 $(GO) build -trimpath $(BUILDVCS) -ldflags "$(LDFLAGS)" -o ../$(DIST)/publish-linux-arm64 .
	cd go && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 $(GO) build -trimpath $(BUILDVCS) -ldflags "$(LDFLAGS)" -o ../$(DIST)/sshdsrv-linux-arm64 ./sshdsrv

mac:
	cd go && GOOS=darwin GOARCH=arm64 $(GO) build -trimpath $(BUILDVCS) -ldflags "$(LDFLAGS)" -o ../$(DIST)/publish-darwin-arm64 .

vet:
	cd go && $(GO) vet ./...

test: vet
	./test-publish.sh

fmt:
	cd go && $(GO) fmt ./...

vuln:
	cd go && $(GO) run golang.org/x/vuln/cmd/govulncheck@latest ./...

clean:
	rm -rf $(DIST)

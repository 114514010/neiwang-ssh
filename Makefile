# 两个二进制都静态链接，拷到任何 linux 上就能跑
GO      ?= go

all: linux

linux:
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 $(GO) build -trimpath -ldflags "-s -w" -o dist/publish-linux-amd64 ./go
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 $(GO) build -trimpath -ldflags "-s -w" -o dist/sshdsrv-linux-amd64 ./go/sshdsrv

arm64:
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64 $(GO) build -trimpath -ldflags "-s -w" -o dist/publish-linux-arm64 ./go
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64 $(GO) build -trimpath -ldflags "-s -w" -o dist/sshdsrv-linux-arm64 ./go/sshdsrv

mac:
	$(GO) build -trimpath -ldflags "-s -w" -o dist/publish-darwin-amd64 ./go
	$(GO) build -trimpath -ldflags "-s -w" -o dist/sshdsrv-darwin-amd64 ./go/sshdsrv

test:
	cd go && $(GO) vet ./...

clean:
	rm -rf dist

.PHONY: all linux arm64 mac test clean

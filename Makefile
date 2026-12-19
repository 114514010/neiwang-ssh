GO      ?= go
LDFLAGS := -s -w
FLAGS   := -trimpath -ldflags "$(LDFLAGS)"

.PHONY: all clean amd64 arm64 test

all: amd64 arm64

amd64:
	cd go && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 $(GO) build $(FLAGS) -o ../dist/publish-linux-amd64 .

arm64:
	cd go && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 $(GO) build $(FLAGS) -o ../dist/publish-linux-arm64 .

test:
	./test-publish.sh

clean:
	rm -rf dist

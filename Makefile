# Build and install the `decache` command-line tool.
#   make install                 # installs to /usr/local/bin (may need sudo)
#   make install PREFIX=~/.local # installs to ~/.local/bin, no sudo
PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin

.PHONY: build install uninstall test

build:
	swift build -c release --product decache

install: build
	install -d "$(BINDIR)"
	install -m 755 "$$(swift build -c release --show-bin-path)/decache" "$(BINDIR)/decache"
	@echo "Installed $(BINDIR)/decache"

uninstall:
	rm -f "$(BINDIR)/decache"

test:
	swift test

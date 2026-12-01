# icectl Makefile
SHELL := /bin/bash
.RECIPEPREFIX := >
.DEFAULT_GOAL := help

PREFIX     ?= /usr/local
DESTDIR    ?=
SYSCONFDIR ?= $(if $(filter /usr/local /usr,$(PREFIX)),/etc,$(PREFIX)/etc)

VERSION  := $(shell cat VERSION)
BINDIR   := $(DESTDIR)$(PREFIX)/bin
LIBDIR   := $(DESTDIR)$(PREFIX)/lib/icectl
SHAREDIR := $(DESTDIR)$(PREFIX)/share/icectl
MANDIR   := $(DESTDIR)$(PREFIX)/share/man/man1
CONFFILE := $(DESTDIR)$(SYSCONFDIR)/icectl.conf

LIB_FILES := $(wildcard lib/*.sh) $(wildcard commands/*.sh)
SH_FILES  := bin/icectl $(LIB_FILES) tests/test_helper.bash

.PHONY: help lint test check install uninstall

help:
> @echo "icectl $(VERSION) - make targets:"
> @echo "  lint       shellcheck + shfmt -d"
> @echo "  test       run the bats suite"
> @echo "  check      lint, then test"
> @echo "  install    install to PREFIX (default /usr/local); honours DESTDIR"
> @echo "  uninstall  remove what install put there"
> @echo "Example: make install PREFIX=\$$HOME/.local"

lint:
> shellcheck -x $(SH_FILES)
> shfmt -i 2 -ci -d $(SH_FILES)
> @echo "lint ok"

test:
> bats tests

check: lint test

install:
> install -Dm755 bin/icectl $(BINDIR)/icectl
> install -Dm644 VERSION $(LIBDIR)/VERSION
> for f in $(LIB_FILES); do install -Dm644 "$$f" "$(LIBDIR)/$$f"; done
> install -Dm644 etc/inventory.example $(SHAREDIR)/inventory.example
> if [ -e "$(CONFFILE)" ]; then \
>   echo "kept existing $(CONFFILE)"; \
> else \
>   install -Dm644 etc/icectl.conf "$(CONFFILE)"; \
> fi
> if [ -f man/icectl.1 ]; then install -Dm644 man/icectl.1 $(MANDIR)/icectl.1; fi
> @echo "installed icectl $(VERSION) to $(DESTDIR)$(PREFIX)"

uninstall:
> rm -f $(BINDIR)/icectl $(MANDIR)/icectl.1 $(SHAREDIR)/inventory.example
> rm -rf $(LIBDIR)
> if [ -f "$(CONFFILE)" ] && cmp -s etc/icectl.conf "$(CONFFILE)"; then \
>   rm -f "$(CONFFILE)"; \
> elif [ -f "$(CONFFILE)" ]; then \
>   echo "kept modified $(CONFFILE)"; \
> fi
> rmdir --ignore-fail-on-non-empty -p $(SHAREDIR) $(MANDIR) $(BINDIR) 2>/dev/null || true
> @echo "uninstalled icectl from $(DESTDIR)$(PREFIX)"

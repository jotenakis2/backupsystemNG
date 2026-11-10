# Makefile — installation de backupsystemNG

PREFIX ?= /usr/local
DESTDIR ?=
LIBDIR ?= $(PREFIX)/lib/backupsystemNG
SHAREDIR ?= $(PREFIX)/share/backupsystemNG
BINDIR ?= $(PREFIX)/bin

.PHONY: all check test install uninstall dist clean

all: check

check:
	./check.sh

test:
	bash tests/run.sh

install:
	install -d $(DESTDIR)$(BINDIR)
	install -m 755 bin/backupsystem $(DESTDIR)$(BINDIR)/backupsystem
	install -d $(DESTDIR)$(LIBDIR)
	install -m 644 lib/*.sh $(DESTDIR)$(LIBDIR)/
	install -d $(DESTDIR)$(SHAREDIR)/templates
	install -m 644 share/templates/* $(DESTDIR)$(SHAREDIR)/templates/
	install -d $(DESTDIR)$(SHAREDIR)/systemd
	install -m 644 share/systemd/* $(DESTDIR)$(SHAREDIR)/systemd/
	install -d $(DESTDIR)$(PREFIX)/share/doc/backupsystemNG
	install -m 644 README.md CHANGELOG.md $(DESTDIR)$(PREFIX)/share/doc/backupsystemNG/

uninstall:
	rm -f $(DESTDIR)$(BINDIR)/backupsystem
	rm -rf $(DESTDIR)$(LIBDIR)
	rm -rf $(DESTDIR)$(SHAREDIR)
	rm -rf $(DESTDIR)$(PREFIX)/share/doc/backupsystemNG

dist:
	git archive --format=tar.gz --prefix=backupsystemNG-$(shell sed -n 's/^BSNG_VERSION="\(.*\)"/\1/p' bin/backupsystem)/ -o backupsystemNG.tar.gz HEAD

clean:
	rm -f backupsystemNG.tar.gz

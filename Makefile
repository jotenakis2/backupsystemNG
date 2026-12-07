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

# Confronte la liste de dépendances de doctor au code : une commande déclarée
# sans appel (fausse dépendance dure) ou appelée sans déclaration (le cas
# rclone) ressort ici. Hors de `check` : c'est un outil de développement, il
# demande python3.
audit-deps:
	@python3 tools/audit-deps.py

test:
	bash tests/run.sh

# la complétion fait partie de l'installation : un outil qui en livre une et
# ne l'installe pas laisse croire qu'il n'en a pas.
install: install-completion
	install -d $(DESTDIR)$(BINDIR)
	install -m 755 bin/backupsystem $(DESTDIR)$(BINDIR)/backupsystem
# `bsng` est le nom qu'on tape — et celui que portent déjà les outils livrés
# (bsng-mail, et les scripts du NAS). Un lien, pas une copie : une seule
# version à tenir, rien de plus à installer. Lien RELATIF, pour que l'arbre
# reste valide une fois déplacé (empaquetage, DESTDIR).
	ln -sfn backupsystem $(DESTDIR)$(BINDIR)/bsng
	install -m 755 share/bin/bsng-mail $(DESTDIR)$(BINDIR)/bsng-mail
	install -d $(DESTDIR)$(LIBDIR)
	install -m 644 lib/*.sh $(DESTDIR)$(LIBDIR)/
	install -m 644 share/lib/send_mailjet.py $(DESTDIR)$(LIBDIR)/send_mailjet.py
	install -d $(DESTDIR)$(SHAREDIR)/templates
	install -m 644 share/templates/* $(DESTDIR)$(SHAREDIR)/templates/
	install -d $(DESTDIR)$(SHAREDIR)/tui
	install -m 644 share/tui/*.conf $(DESTDIR)$(SHAREDIR)/tui/
	install -d $(DESTDIR)$(SHAREDIR)/nas
	install -m 644 share/nas/*.sh $(DESTDIR)$(SHAREDIR)/nas/
# L'icône et l'entrée de bureau : la TUI se lance depuis le menu, et un lanceur
# sans icône s'affiche avec un point d'interrogation générique. Le scalable est
# la source ; les PNG sont là pour les bureaux qui ne lisent pas le SVG.
	install -d $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps
	install -m 644 share/icons/backupsystemNG.svg \
		$(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/backupsystemNG.svg
	for s in 32 48 64 128 256; do \
		install -d $(DESTDIR)$(PREFIX)/share/icons/hicolor/$${s}x$${s}/apps; \
		install -m 644 share/icons/png/backupsystemNG-$$s.png \
			$(DESTDIR)$(PREFIX)/share/icons/hicolor/$${s}x$${s}/apps/backupsystemNG.png; \
	done
	install -d $(DESTDIR)$(PREFIX)/share/applications
	install -m 644 share/applications/backupsystemNG.desktop \
		$(DESTDIR)$(PREFIX)/share/applications/backupsystemNG.desktop
# Un second lanceur pour le mode --user : la TUI du compte n'a pas de sudo à
# demander, et les deux entrées portent le même nom dans un menu de bureau sans
# quoi on ne sait pas laquelle ouvre quel dépôt.
	install -m 644 share/applications/backupsystemNG-user.desktop \
		$(DESTDIR)$(PREFIX)/share/applications/backupsystemNG-user.desktop
	install -d $(DESTDIR)$(PREFIX)/share/man/man1
	install -m 644 share/man/backupsystem.1 $(DESTDIR)$(PREFIX)/share/man/man1/backupsystem.1
# Page française : man-db résout la forme « <langue>/man1/<page>.1 », PAS le
# suffixe « <page>.fr.1 » (vérifié avec --locale=fr : le suffixe est ignoré).
	install -d $(DESTDIR)$(PREFIX)/share/man/fr/man1
	install -m 644 share/man/backupsystem.fr.1 $(DESTDIR)$(PREFIX)/share/man/fr/man1/backupsystem.1
	install -d $(DESTDIR)$(PREFIX)/share/doc/backupsystemNG
	install -m 644 README.md README.fr.md CHANGELOG.md CHANGELOG-fr.md $(DESTDIR)$(PREFIX)/share/doc/backupsystemNG/
# Après une installation réelle, dire quoi faire ensuite : rien n'écrit dans
# /etc avant le premier `init`, et `config edit` part du gabarit livré quand le
# fichier manque. Le message se tait pendant un empaquetage (DESTDIR posé) —
# il n'y a personne à qui parler, et le chemin désignerait un arbre de staging.
ifeq ($(DESTDIR),)
	@printf '\nNext step\n'
	@printf '  sudo backupsystem config edit   # creates /etc/backupsystemNG/backupsystemNG.conf\n'
	@printf '                                  # if it does not exist yet, from the shipped\n'
	@printf '                                  # template — an existing file is never touched —\n'
	@printf '                                  # then opens it in $$EDITOR\n'
	@printf '  sudo backupsystem doctor        # checks this machine against that file\n\n'
endif
# Complétions : zsh veut « _backupsystem » dans un répertoire de $fpath ; bash
# veut le nom de la commande dans .../bash-completion/completions/.
install-completion:
	install -d $(DESTDIR)$(PREFIX)/share/zsh/site-functions
	install -m 644 share/completions/_backupsystem $(DESTDIR)$(PREFIX)/share/zsh/site-functions/_backupsystem
	install -d $(DESTDIR)$(PREFIX)/share/bash-completion/completions
	install -m 644 share/completions/backupsystem.bash $(DESTDIR)$(PREFIX)/share/bash-completion/completions/backupsystem

uninstall:
	rm -f $(DESTDIR)$(BINDIR)/backupsystem
	rm -f $(DESTDIR)$(BINDIR)/bsng
	rm -f $(DESTDIR)$(BINDIR)/bsng-mail
	rm -f $(DESTDIR)$(PREFIX)/share/applications/backupsystemNG.desktop
	rm -f $(DESTDIR)$(PREFIX)/share/applications/backupsystemNG-user.desktop
	rm -f $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/backupsystemNG.svg
	for s in 32 48 64 128 256; do \
		rm -f $(DESTDIR)$(PREFIX)/share/icons/hicolor/$${s}x$${s}/apps/backupsystemNG.png; \
	done
	rm -f $(DESTDIR)$(PREFIX)/share/zsh/site-functions/_backupsystem
	rm -f $(DESTDIR)$(PREFIX)/share/bash-completion/completions/backupsystem
	rm -rf $(DESTDIR)$(LIBDIR)
	rm -rf $(DESTDIR)$(SHAREDIR)
	rm -rf $(DESTDIR)$(PREFIX)/share/doc/backupsystemNG
	rm -rf $(DESTDIR)$(SHAREDIR)/tui
	rm -f $(DESTDIR)$(PREFIX)/share/man/man1/backupsystem.1
	rm -f $(DESTDIR)$(PREFIX)/share/man/fr/man1/backupsystem.1

# Archive des sources telles qu'elles sont versionnées (pas de fichiers
# oubliés, pas de résidus de tests). Le préfixe et le nom du fichier portent la
# version : deux archives ne se confondent pas dans ~/téléchargements.
VERSION ?= $(shell sed -n 's/^BSNG_VERSION="\(.*\)"/\1/p' bin/backupsystem)

dist:
	@command -v git >/dev/null || { echo "git requis pour dist" >&2; exit 1; }
	git archive --format=tar.gz --prefix=backupsystemNG-$(VERSION)/ \
		-o backupsystemNG-$(VERSION).tar.gz HEAD
	@echo "backupsystemNG-$(VERSION).tar.gz"

clean:
	rm -f backupsystemNG-*.tar.gz backupsystemNG.tar.gz

#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans des conditions
# shellcheck source=../lib.sh
#
# Cas : la complétion zsh propose les options d'un verbe APRÈS ce verbe.
#
# Constaté : `sudo backupsystem --go<TAB>` complétait, `sudo backupsystem backup
# --go<TAB>` non. Le fichier lisait le verbe dans `words[2]` APRÈS `_arguments`,
# qui retire de `words` le mot qu'il a consommé : le sous-parseur recevait
# « --go » comme nom de verbe, ne trouvait aucun bloc, et zsh proposait des
# fichiers. Aucun verbe n'était concerné — `verify --he`, `restore --lay` non
# plus.
#
# Le cas tape vraiment les touches, dans un pseudo-terminal : c'est la seule
# façon de vérifier une complétion. zsh complète EN PLACE (`--go` + `-snapshot`),
# donc on cherche le suffixe ajouté, pas la ligne entière.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

if ! command -v zsh >/dev/null 2>&1; then
	printf 'zsh absent : complétion zsh non vérifiée\n'
	exit 0
fi
if ! command -v python3 >/dev/null 2>&1; then
	printf 'python3 absent : complétion zsh non vérifiée\n'
	exit 0
fi

dir="${BSNG_ROOT:-$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}/share/completions"
python3 - "${dir}" <<'PY' || fail "la complétion zsh ne propose pas les options après le verbe"
import os
import pty
import select
import sys
import time

CASES = [
    ("backupsystem backup --go", "-snapshot"),
    ("backupsystem backup --onl", "y"),
    # `backup help` : le premier argument d'une commande peut être « help ».
    ("backupsystem backup he", "lp"),
    ("backupsystem verify --he", "alth"),
    ("backupsystem restore --lay", "out"),
    ("backupsystem prune --keep-system-l", "ast"),
    ("backupsystem delete lo", "gs"),
    # `--part` ne complète QUE là où la CLI l'accepte : verify, list, restore,
    # archive, push, delete. Après `backup`, il est refusé en 2 (« --part
    # selects the tree to READ ») — ce cas exigeait la complétion d'une option
    # que la CLI rejette, donc verrouillait un contrat faux.
    ("backupsystem verify --par", "t"),
    ("backupsystem delete --par", "t"),
    ("backupsystem list --snap", "shot"),
    # …et la VALEUR suit, une fois l'option écrite.
    ("backupsystem verify --part dat", "a"),
    # Valeurs d'une option GLOBALE, après le verbe : la spécification portait
    # deux fois « :mode:(…) », reste d'une édition.
    ("backupsystem init --transport mount", "point"),
]


def drain(fd, wait=1.0):
    out = b""
    end = time.time() + wait
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.1)
        if not r:
            continue
        try:
            chunk = os.read(fd, 65536)
        except OSError:
            break
        if not chunk:
            break
        out += chunk
    return out.decode("utf-8", "replace")


pid, fd = pty.fork()
if pid == 0:
    os.execvp("zsh", ["zsh", "-f", "-i"])
drain(fd, 1.0)
os.write(fd, f"fpath=({sys.argv[1]} $fpath)\n".encode())
drain(fd, 0.4)
os.write(fd, b"autoload -Uz compinit; compinit -u\n")
drain(fd, 0.6)

bad = []
for typed, suffix in CASES:
    os.write(fd, typed.encode())
    drain(fd, 0.4)
    os.write(fd, b"\t")
    seen = drain(fd, 1.0)
    if suffix not in seen:
        bad.append(typed)
    os.write(fd, b"\x03")
    drain(fd, 0.3)
os.write(fd, b"exit\n")
drain(fd, 0.3)
if bad:
    print("complétion incomplète après le verbe : " + ", ".join(bad))
    sys.exit(1)
PY

printf 'complétion zsh après le verbe : ok\n'

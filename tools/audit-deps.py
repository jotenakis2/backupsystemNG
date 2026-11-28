#!/usr/bin/env python3
"""Audit des dépendances : ce que le CODE appelle contre ce que doctor dÉCLARE.

Trois verdicts, chacun sur une preuve :
  NON DÉCLARÉE  une commande est invoquée par le produit et n'apparaît dans aucun
                groupe de doctor (le cas rclone d'avant) ;
  FAUSSE DURE   une commande est dans `core` et n'est invoquée nulle part côté
                client (le cas nproc/touch d'avant) ;
  MAUVAIS GROUPE une commande est déclarée dans un groupe mou alors que ses
                seuls appels sont ailleurs (ou l'inverse).

Le matcher lit une ligne shell et retient les mots en POSITION DE COMMANDE :
début de fragment après | ; && || ( ) ` $( et les mots-clés if/then/else/do/!,
plus le premier mot après sudo, run_cmd, xargs, exec.
"""
import collections
import os
import re
import sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(
    os.path.dirname(os.path.abspath(__file__))
)
CLIENT = ["lib", "bin", "share/bin"]
SERVER = ["share/nas"]

# Un mot de prose ne correspond à aucun binaire ; un nom d'outil, si. C'est le
# filtre qui manquait : « answer », « all », « arch » (dans un motif de case)
# n'existent pas comme commandes, « basename » et « blkid » oui.
CANDIDATES = set("""
age awk b2sum basename bash bc blkid blockdev btrfs cat chattr chgrp chmod
chown chroot cksum cmp col comm cp cut date dd df diff dirname du find findmnt
flock getcap getenforce getent grep gunzip gzip head hostname id install ionice
ip jq journalctl kill ls lsblk mkdir mktemp mount mountpoint mv nice nproc od
pgrep pkill ps python3 rclone readlink realpath restorecon rm rmdir rpm rsync sed
semanage seq setcap sha256sum shuf sleep sort ssh stat sudo sync systemctl
systemd-run tail tar tee test timedatectl touch tr tput udevadm umount uname
wc xargs xz zcat zstd
""".split())

KEYWORDS = {
    "if", "then", "else", "elif", "do", "while", "until", "!", "exec", "sudo",
    "command", "time", "env", "return", "local", "export", "readonly", "declare",
    "run_cmd", "xargs", "and", "or", "not",
}
SEPS = re.compile(r"\|\||&&|[|;()`]")


def strip_word(line):
    """Retire les mots-clés de tête et les affectations VAR=..."""
    toks = line.split()
    while toks:
        head = toks[0]
        if head in KEYWORDS:
            toks.pop(0)
            # sudo/xargs peuvent prendre des options
            while toks and toks[0].startswith("-") and toks[0] not in ("-", "--"):
                toks.pop(0)
            continue
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", head) or head in ("{", "}"):
            toks.pop(0)
            continue
        break
    return toks


QUOTED = re.compile(r"'(?:[^'\\]|\\.)*'|\"(?:[^\"\\]|\\.)*\"")


def commands_in(line):
    out = []
    line = QUOTED.sub(' "" ', line)
    for frag in SEPS.split(line):
        frag = frag.strip().lstrip("{").strip()
        if not frag:
            continue
        # le PREMIER mot, avant tout retrait : c'est lui que le shell exécute,
        # meme quand c'est aussi un mot-cle (xargs, nice, ionice, sudo).
        head = frag.split()[0].strip("\"'")
        if head in CANDIDATES:
            out.append(head)
        toks = strip_word(frag)
        if not toks:
            continue
        for tok in toks[:2]:
            word = tok.strip("\"'")
            if re.match(r"^[A-Za-z0-9_.+-]+$", word) and word not in (
                "if", "then", "else", "elif", "do", "while", "until", "!",
                "local", "return", "declare", "export", "readonly",
            ):
                out.append(word)
            if not tok.startswith("-"):
                break
    return out


def walk(paths):
    for base in paths:
        path = os.path.join(ROOT, base)
        if not os.path.isdir(path):
            continue
        for name in sorted(os.listdir(path)):
            p = os.path.join(path, name)
            if not os.path.isfile(p):
                continue
            if name.endswith(".sh") or name == "backupsystem":
                yield p
                continue
            # un script sans extension (`share/bin/bsng-mail`) : c'est son
            # shebang qui le dit, pas son nom — il porte un usage de python3.
            try:
                with open(p, "rb") as fh:
                    head = fh.readline(80)
            except OSError:
                continue
            if head.startswith(b"#!") and b"sh" in head:
                yield p


def scan(paths):
    """-> {cmd: {(file, func)}} et {cmd: {(file, func)}} pour les déclarations."""
    calls = collections.defaultdict(set)
    decls = collections.defaultdict(set)
    for path in walk(paths):
        rel = os.path.relpath(path, ROOT)
        cur = "(top)"
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if line.lstrip().startswith("#"):
                    continue
                m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\(\)", line)
                if m:
                    cur = m.group(1)
                low = line
                if re.search(r"\b(need_cmd|have_cmd)\s", low) or "command -v" in low:
                    for w in re.findall(r"[A-Za-z0-9_.+-]+", low):
                        if re.search(rf"\b{re.escape(w)}\b", low) and w not in {
                            "need_cmd", "have_cmd", "command", "-v", "if", "then",
                        }:
                            decls[w].add((rel, cur))
                for w in commands_in(low):
                    calls[w].add((rel, cur))
                # `tar -I 'zstd -T0 -10'` : le compresseur est dans une CHAINE,
                # invisible pour un matcher de position de commande.
                for m in re.finditer(r"(?:-I|--use-compress-program)[=\s]+[\"']?([a-z0-9_.+-]+)", low):
                    calls[m.group(1)].add((rel, cur))
    return calls, decls


def declared_groups():
    """Lit les _doc_deps de cmd_doctor.sh : groupe -> (kind, [cmds]).

    On reconstitue la ligne LOGIQUE (continuations par \\), puis on la decoupe
    en respectant les guillemets : un decoupage naif avalait les commentaires
    et les blocs voisins.
    """
    import shlex
    path = os.path.join(ROOT, "lib", "cmd_doctor.sh")
    lines = open(path, encoding="utf-8").read().splitlines()
    groups = {}
    i = 0
    while i < len(lines):
        if "_doc_deps '" in lines[i] or '_doc_deps "' in lines[i]:
            logical = lines[i].strip()
            while logical.endswith("\\"):
                logical = logical[:-1].strip()
                i += 1
                logical += " " + lines[i].strip()
            try:
                toks = shlex.split(logical)
            except ValueError:
                i += 1
                continue
            if len(toks) >= 3:
                label = toks[1].replace("dependencies · ", "")
                kind = toks[2]
                rest = toks[3:]
                if kind == "soft" and rest:
                    rest = rest[1:]  # la consequence est le 3e argument
                cmds = [t for t in rest
                        if re.fullmatch(r"[a-z0-9][a-z0-9_.+-]*", t)]
                if cmds:
                    groups[label] = (kind, cmds)
        i += 1
    return groups


def defined_functions():
    names = set()
    for path in walk(CLIENT + SERVER):
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\(\)", line)
                if m:
                    names.add(m.group(1))
    return names


def main():
    funcs = defined_functions()
    calls_c, decls_c = scan(CLIENT)
    calls_s, _ = scan(SERVER)
    groups = declared_groups()
    declared = {}
    for name, (kind, cmds) in groups.items():
        for c in cmds:
            declared.setdefault(c, []).append((name, kind))

    print("== groupes déclarés ==")
    for name, (kind, cmds) in groups.items():
        print(f"  {name:<22} {kind:<4} {len(cmds):>2}  {' '.join(cmds)}")
    print()

    core = set(groups.get("core", (None, []))[1])
    problems = 0

    print("== fausses dépendances dures (dans core, jamais appelées côté client) ==")
    for c in sorted(core):
        if not calls_c.get(c):
            where = sorted(f for f, _ in calls_s.get(c, ()))
            print(f"  {c:<12} aucun appel client"
                  + (f" (serveur : {', '.join(where)})" if where else ""))
            problems += 1
    print()

    print("== commandes appelées côté client et non déclarées ==")
    ignored = {  # appels au produit lui-même, fonctions, builtins, variables
        "backupsystem", "bsng", "printf", "echo", "cd", "source", ".", "set",
        "shift", "case", "esac", "for", "in", "while", "done", "exit", "return",
        "trap", "test", "[", "[[", "]]", "]", "true", "false", "read", "eval",
        "local", "declare", "unset", "wait", "break", "continue", "type", "let",
        "getopts", "umask", "ulimit", "hash", "exec", "builtin", "shopt",
        # builtin bash ou repli interne : leur absence n'a aucun effet visible
        "kill", "tput", "test", "[",
        # sudo est celui du SERVEUR (dest_rsh sudo -n -l) ; en local, c'est
        # l'appelant qui l'a déjà fourni (require_root n'appelle rien).
        "sudo", 
        "BSNG", "OPT", "CFG", "DEST", "EX_", "ui_", "log_", "die", "_",
    }
    import shutil
    for c in sorted(calls_c):
        if c not in CANDIDATES or not shutil.which(c):
            continue
        if c in declared or c in ignored or c in funcs:
            continue
        if c.startswith(("$", "-", '"')):
            continue
        if c.startswith(("BSNG", "OPT", "CFG", "DEST", "EX_")) or "." in c:
            continue
        if len(calls_c[c]) >= 1 and re.match(r"^[a-z][a-z0-9_.+-]*$", c):
            sites = sorted({f for f, _ in calls_c[c]})[:3]
            print(f"  {c:<12} {len(calls_c[c]):>3} site(s)  {', '.join(sites)}")
            problems += 1
    print()

    print("== déclarées molles : où sont réellement les appels ==")
    for c in sorted(declared):
        if c in core:
            continue
        cl = sorted({f"{f}:{fn}" for f, fn in calls_c.get(c, ())})
        sv = sorted({f"{f}:{fn}" for f, fn in calls_s.get(c, ())})
        groups_of = ",".join(n for n, _ in declared[c])
        if not cl and not sv:
            print(f"  {c:<12} AUCUN appel (groupe {groups_of})")
            problems += 1
        elif cl:
            print(f"  {c:<12} {groups_of:<16} client: {', '.join(cl[:4])}")
        else:
            print(f"  {c:<12} {groups_of:<16} serveur seulement: {', '.join(sv[:4])}")
    print()
    print(f"problèmes relevés : {problems}")


main()

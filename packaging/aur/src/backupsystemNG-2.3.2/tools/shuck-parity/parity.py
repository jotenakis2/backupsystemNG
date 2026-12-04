#!/usr/bin/env python3
"""Parité shellcheck <-> shuck : un fichier par règle, les deux outils dessus.

Le harnais ne juge pas du style : il répond à une seule question, règle par
règle — shuck produit-il *un* diagnostic sur la ligne que ShellCheck signale ?
Les règles visées sont celles qu'un gate réel utilise (correction, portabilité,
erreurs d'exécution), pas la doctrine de style de l'un ou de l'autre.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile

# code SC visé, nom de fichier, contenu. Chaque fixture est minimale : elle doit
# déclencher SON code à la ligne attendue, sans dépendance à l'extérieur.
FIXTURES: list[tuple[str, str, str]] = [
    ("SC2086", "unquoted_var.sh",
     'x="a b"\nprintf \'%s\\n\' $x\n'),
    ("SC2046", "unquoted_cmdsub.sh",
     "printf '%s\\n' $(printf 'a b')\n"),
    ("SC2068", "unquoted_array.sh",
     'a=(x y)\nprintf \'%s\\n\' ${a[@]}\n'),
    ("SC2206", "array_from_word.sh",
     'x="a b"\na=( $x )\nprintf \'%s\\n\' "${a[0]}"\n'),
    ("SC2145", "string_plus_array.sh",
     'a=(x y)\necho "vals: ${a[@]}"\n'),
    ("SC2034", "unused_var.sh",
     "unused_thing=1\n"),
    ("SC2154", "undefined_var.sh",
     'echo "$never_defined_anywhere"\n'),
    ("SC2155", "declare_and_assign.sh",
     'now() { local x=$(date +%s); echo "$x"; }\nnow\n'),
    ("SC2164", "cd_without_guard.sh",
     "cd /tmp\npwd\n"),
    ("SC2181", "question_dollar.sh",
     "ls / >/dev/null\nif [ $? -eq 0 ]; then echo ok; fi\n"),
    ("SC2162", "read_without_r.sh",
     'read line\necho "$line"\n'),
    ("SC2001", "sed_instead_of_expansion.sh",
     "x=abc\ny=$(echo \"$x\" | sed 's/a/A/')\nprintf '%s\\n' \"$y\"\n"),
    ("SC2002", "useless_cat.sh",
     "cat /etc/hostname | wc -l\n"),
    ("SC2006", "backticks.sh",
     "x=`date +%s`\nprintf '%s\\n' \"$x\"\n"),
    ("SC2016", "single_quotes_expression.sh",
     "echo '$HOME'\n"),
    ("SC2043", "single_item_loop.sh",
     "for i in one; do echo \"$i\"; done\n"),
    ("SC2044", "for_over_find.sh",
     "for f in $(find /tmp -maxdepth 0); do echo \"$f\"; done\n"),
    ("SC2064", "trap_double_quotes.sh",
     'f() { trap "rm -f $1" EXIT; }\nf /tmp/inexistant\n'),
    ("SC2115", "rm_var_slash.sh",
     'd=/tmp/parite-vide\nmkdir -p "$d"\nrm -rf "$d/"\n'),
    ("SC2128", "array_without_index.sh",
     'a=(x y)\necho "$a"\n'),
    ("SC2143", "grep_in_test.sh",
     "if [ -n \"$(grep root /etc/passwd)\" ]; then echo found; fi\n"),
    ("SC2153", "misspelled_var.sh",
     'my_value=1\necho "$MY_VALUE"\n'),
    ("SC2166", "dash_a_o.sh",
     '[ -n "${1:-}" -a -n "${2:-}" ] && echo both || true\n'),
    ("SC2178", "array_to_string.sh",
     'a=(x y)\na="string"\nprintf \'%s\\n\' "$a"\n'),
    ("SC2230", "which_instead_of_command.sh",
     "which bash\n"),
    ("SC2010", "ls_pipe_grep.sh",
     "ls / | grep bin\n"),
    ("SC2012", "ls_parse.sh",
     "ls -l / | awk '{print $9}'\n"),
    ("SC2126", "grep_wc_l.sh",
     "grep root /etc/passwd | wc -l\n"),
    ("SC2028", "echo_escape.sh",
     'echo "a\\nb"\n'),
    ("SC2059", "printf_format_var.sh",
     'fmt="%s\\n"\nprintf "$fmt" hello\n'),
    ("SC2219", "let_statement.sh",
     "let x=1\nprintf '%s\\n' \"$x\"\n"),
    ("SC2029", "ssh_local_expansion.sh",
     'ssh hote "echo $HOME"\n'),
    ("SC2069", "redirect_order.sh",
     "ls / 2>&1 >/dev/null\n"),
    ("SC2185", "find_without_path.sh",
     "find -name passwd\n"),
    ("SC2317", "unreachable.sh",
     'f() { return 0; echo "jamais"; }\nf\n'),
    ("SC1091", "dynamic_source.sh",
     'source "$HOME/.bashrc.d/x.sh"\n'),
    ("SC2030", "subshell_var.sh",
     "x=1\nprintf 'a\\n' | while read -r l; do x=2; printf '%s' \"$l\"; done\necho \"$x\"\n"),
    ("SC2013", "for_over_cat.sh",
     "for l in $(cat /etc/hostname); do echo \"$l\"; done\n"),
    ("SC2091", "dollar_around_command.sh",
     'x=1\n$(echo "$x")\n'),
    ("SC2188", "redirect_without_command.sh",
     "> /tmp/parite-touche\n"),
    ("SC2148", "no_shebang.sh", "PLACEHOLDER"),
    ("SC1009", "parse_error.sh", 'echo "abc\n'),
]

SHEBANG = "#!/usr/bin/env bash\n"


def write_fixtures(root: pathlib.Path) -> dict[str, pathlib.Path]:
    made: dict[str, pathlib.Path] = {}
    for code, name, body in FIXTURES:
        p = root / name
        if code == "SC2148":  # fichier SANS shebang : c'est le sujet
            p.write_text("foo=1\nprintf '%s\\n' \"$foo\"\n")
        elif code == "SC1009":
            p.write_text(body)  # pas de shebang : le parse échoue avant
        else:
            p.write_text(SHEBANG + "# fixture de parité, règle " + code + "\n" + body)
        made[code] = p
    return made


def shellcheck(path: pathlib.Path) -> dict[int, list[str]]:
    out = subprocess.run(
        ["shellcheck", "-S", "style", "--enable=all", "-f", "json", "--", str(path)],
        capture_output=True, text=True)
    try:
        data = json.loads(out.stdout or "[]")
    except json.JSONDecodeError:
        return {}
    found: dict[int, list[str]] = {}
    for d in data:
        found.setdefault(d["line"], []).append(f"SC{d['code']}")
    return found


SHUCK_CODES = ("C", "S", "X", "E")


def shuck(path: pathlib.Path, select: str | None) -> dict[int, list[str]]:
    cmd = ["shuck", "check", "--output-format", "json"]
    if select:
        cmd += ["--select", select]
    cmd += ["--", str(path)]
    out = subprocess.run(cmd, capture_output=True, text=True)
    try:
        data = json.loads(out.stdout or "[]")
    except json.JSONDecodeError:
        # pas de JSON : on retombe sur le format concise, une ligne par diagnostic
        found: dict[int, list[str]] = {}
        for line in out.stdout.splitlines():
            parts = line.split(":")
            if len(parts) >= 4 and parts[1].isdigit():
                found.setdefault(int(parts[1]), []).append(parts[3].strip())
        return found
    found: dict[int, list[str]] = {}
    for d in data:
        code = d.get("code") or d.get("rule") or "?"
        loc = d.get("location") or {}
        line = loc.get("row") or d.get("start", {}).get("line") or d.get("line") or 0
        found.setdefault(int(line), []).append(str(code))
    return found


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--keep", metavar="DIR",
                        help="écrit les fixtures dans DIR et les laisse sur place")
    args = parser.parse_args()

    root = pathlib.Path(args.keep) if args.keep else pathlib.Path(tempfile.mkdtemp(prefix="shuck-parity."))
    root.mkdir(parents=True, exist_ok=True)
    fixtures = write_fixtures(root)

    rows: list[tuple[str, str, str, str, str]] = []
    for code, path in fixtures.items():
        sc = shellcheck(path)
        target = None
        for line, codes in sc.items():
            if code.replace("b", "") in codes:
                target = line
                break
        if target is None:  # le code visé n'est même pas émis par shellcheck
            rows.append((code, path.name, "sc-absent", "-", "-"))
            continue
        sd = shuck(path, None).get(target, [])
        sa = shuck(path, "ALL").get(target, [])
        rows.append((code, path.name, str(target),
                     ",".join(sd) or "-", ",".join(sa) or "-"))

    width = max(len(r[0]) for r in rows) + 2
    print(f"{'SC':<{width}}{'fixture':<34}{'ligne':<7}{'shuck défaut':<20}{'shuck ALL'}")
    manquants: list[str] = []
    for code, name, line, sd, sa in rows:
        print(f"{code:<{width}}{name:<34}{line:<7}{sd:<20}{sa}")
        if sa == "-" or sa == "":
            manquants.append(code)

    print()
    print(f"{len(rows)} règles visées · couvertes par shuck --select ALL : "
          f"{len(rows) - len(manquants)} · manquantes : {len(manquants)}")
    if manquants:
        print("manquantes : " + " ".join(manquants))
    if not args.keep:
        shutil.rmtree(root, ignore_errors=True)
    return 0 if not manquants else 1


if __name__ == "__main__":
    sys.exit(main())

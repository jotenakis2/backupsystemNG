# Parité ShellCheck → shuck

`parity.py` répond à une seule question, règle par règle : **shuck produit-il un
diagnostic là où `shellcheck --enable=all` en produit un ?** Il ne juge pas le
style, et ne compare pas les doctrines (`S081`, `C158`… n'ont pas d'équivalent
et n'en ont pas besoin) : il mesure ce qu'un gate perdrait en changeant de
moteur.

```sh
tools/shuck-parity/parity.py              # jette les fixtures après le passage
tools/shuck-parity/parity.py --keep /tmp/p # les garde pour les regarder
```

Code de sortie : `0` si chaque règle visée est couverte, `1` sinon. Chaque
fixture est minimale, avec shebang et une ligne de commentaire pour ne pas
déclencher la doctrine d'en-tête de shuck.

## Instantané du 30/11/26

```
shellcheck 0.11.0      shuck 0.2.11
42 règles visées       38 couvertes par shuck --select ALL       4 manquantes
```

`shuck --select ALL` couvre la famille quoting (S001, S004, S008, S017, S021),
les variables (C001, C006, …), `cd` (C004), `$?` (C107), `read -r` (S002),
backticks (S005), `trap` (C008), `rm -rf "$d/"` (K001), `ls` (S013, S047),
`grep` (S019, P002), les erreurs de parse, et honore `# shellcheck disable=SCxxxx`
comme `# shellcheck shell=bash`.

Manquent, chacun avec sa reproduction dans `parity.py` :

| règle | ce que ShellCheck voit | chez shuck |
|---|---|---|
| SC2002 | `cat fichier \| cmd` (chat inutile) | aucune règle |
| SC2230 | `which cmd` au lieu de `command -v` | `S099`, `status: planned` |
| SC2185 | `find` sans chemin | aucune règle |
| SC2188 | `> fichier` sans commande | aucune règle |

Deux autres écarts, mesurés à la main parce qu'ils ne se lisent pas sur une
ligne :

- **SC2148 (pas de shebang)** — `S043` existe mais ne se déclenche pas : un
  fichier sans shebang, avec ou sans extension, sort en `rc=0` avec pour seul
  diagnostic `S081` (en-tête de fichier). ShellCheck le refuse en *error*.
- **famille errexit** — `SC2310` (`set -e` désactivé par un appel dans un `if`)
  n'a ni règle ni projet ; `SC2312` a `C162`, `status: planned`.

## Ce que cela dit du gate

38 règles sur 42, quoting comprise : shuck est beaucoup plus proche de
ShellCheck que la réputation du « pas de famille quoting » ne le laissait croire,
et `--select ALL` est indispensable pour l'atteindre.

Il reste quatre règles absentes et deux classes (shebang, errexit) : c'est
exactement la liste remontée en amont. Tant qu'elles manquent, le verdict du
gate reste `shellcheck --enable=all`, et shuck garde la boucle d'édition.

## Coût

Sur 137 fichiers de ce dépôt : `shuck check --select ALL` 158 ms,
`shellcheck --enable=all` 184 s, `./check.sh --lint` 38,5 s (passes parallèles
avec exclusions).

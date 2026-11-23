#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
#
# Cas 69 — l'aide tient ses colonnes, se colore sur un terminal, et reste nue
# partout ailleurs.
#
# `usage_main` était un bloc de texte rembourré à la main. « server-setup », 12
# caractères dans un champ de 12, laissait UNE espace devant sa description et se
# lisait « server-setupprepare » : les colonnes étaient décalées d'un cran pour
# cette ligne-là. Le rembourrage est maintenant calculé (`_help`), et les
# couleurs sont posées APRÈS lui — une séquence d'échappement compterait en
# octets et décalerait la colonne.
#
# Ce cas lit la SORTIE, trois fois : dans un tuyau (texte nu), sur un pseudo-TTY
# (colorée), et sur un TTY avec --no-color. Il vérifie l'alignement sur le texte
# DÉPOUILLÉ des séquences, sinon la version colorée ne serait jamais mesurée.
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init

ok() { printf 'ok: %s\n' "$*"; }

# Diagnostics d'alignement, lus sur l'entrée standard. awk plutôt que python :
# le harnais n'a que le socle POSIX + bash. Un désalignement est un RÉSULTAT,
# pas une erreur d'outil : le code de sortie d'awk est ignoré par l'appelant.
_align_report() {
	awk '
		BEGIN {
			n = split("COMMANDS|GLOBAL OPTIONS|BACKUP|VERIFICATION|CHROOT|INITIALISATION|RESTORE|ARCHIVE / CLOUD", names, "|")
			for (i = 1; i <= n; i++) known[names[i]] = 1
		}
		/^[A-Z][A-Z \/()]+$/ { cur = $0 ; next }
		{
			# seules les lignes du bloc courant, à deux colonnes, nous intéressent
			if (!(cur in known)) next
			if (substr($0, 1, 2) != "  ") next
			if (substr($0, 3, 1) == " ") next      # continuation : sa propre colonne
			rest = substr($0, 3)
			if (!match(rest, /  +/)) next
			col = 2 + RSTART + RLENGTH          # 1-based : premier caractère après le rembourrage
			if (cur in seen && seen[cur] != col) {
				printf("DESALIGNE %s col %d (attendu %d): %s\n", cur, col, seen[cur], substr($0, 1, 40))
			}
			if (!(cur in seen)) seen[cur] = col
		}
	'
}

# Séquences d'échappement d'une sortie.
_escapes() {
	printf '%s' "$1" | grep -c $'\033' || true
}

# --- 1. dans un tuyau : texte nu, colonnes alignées -------------------------
run_capture "${BSNG_BIN}" --no-color help
assert_eq 0 "${RC}" "help : ${OUTPUT}"

report=$(printf '%s\n' "${OUTPUT}" | _align_report)
if [[ ${report} == *DESALIGNE* ]]; then
	fail "aide désalignée : $(printf '%s' "${report}" | head -3 | tr '\n' '|')"
else
	ok "aucune description décalée dans un bloc d'options"
fi
assert_eq 0 "$(_escapes "${OUTPUT}")" "l'aide lue dans un tuyau ne porte aucune séquence d'échappement"

# Le défaut d'origine : la ligne la plus longue ne peut pas n'avoir qu'une
# espace devant sa description (c'est exactement ce que produisait un champ
# rembourré à la main, trop court pour « server-setup »).
case $(printf '%s\n' "${OUTPUT}" | grep -E '^  server-setup') in
*"  server-setup  "*) ok "server-setup a deux espaces devant sa description" ;;
*) fail "server-setup colle à sa description : $(printf '%s\n' "${OUTPUT}" | grep '^  server-setup')" ;;
esac

# --- 2. sur un terminal : colorée, et toujours alignée ----------------------
# `script` alloue un pty : le harnais tourne en TERM=dumb et sans TTY, sans lui
# aucun décor n'existe. Et `env -u NO_COLOR` est indispensable : tests/run.sh
# exporte NO_COLOR=1 pour tout le monde, donc le pty hériterait de l'extinction.
coloured=$(TERM=xterm-256color script -qec \
	"env -u NO_COLOR $(printf '%q ' "${BSNG_BIN}" help)" /dev/null 2>&1) || true
n=$(_escapes "${coloured}")
if ((n > 0)); then
	ok "aide colorée sur un terminal (${n} séquences)"
else
	fail "aucune couleur sur un terminal : $(printf '%s' "${coloured}" | head -3 | tr '\n' '|')"
fi
stripped=$(printf '%s\n' "${coloured}" | sed -E $'s/\033\\[[0-9;]*m//g' | tr -d '\r')
report=$(printf '%s\n' "${stripped}" | _align_report)
if [[ ${report} == *DESALIGNE* ]]; then
	fail "aide colorée désalignée une fois les séquences retirées : $(printf '%s' "${report}" | head -3 | tr '\n' '|')"
else
	ok "les colonnes tiennent aussi sous couleur"
fi

# Colorer les seuls titres passerait l'assertion ci-dessus : elle compte des
# séquences, pas celles des lignes d'options. La ligne la plus longue est donc
# regardée elle aussi.
case $(printf '%s\n' "${coloured}" | grep -E 'server-setup' | head -1) in
*$'\033'*) ok "les lignes d'options portent la palette, pas seulement les titres" ;;
*) fail "les lignes d'options ne sont pas colorées : $(printf '%s\n' "${coloured}" | grep 'server-setup' | head -1)" ;;
esac

# --- 3. les garde-fous du décor, sur un terminal aussi ----------------------
# Chacun passe par `script` : sans pty la couleur est déjà éteinte, et
# l'assertion ne prouverait rien du drapeau.
guard() { # $1 = libellé, $2 = commande (avec son env)
	local out
	out=$(TERM=xterm-256color script -qec "$2" /dev/null 2>&1) || true
	assert_eq 0 "$(_escapes "${out}")" "$1 : aucune séquence, même sur un TTY"
}
guard "--no-color" "env -u NO_COLOR $(printf '%q ' "${BSNG_BIN}") --no-color help"
guard "NO_COLOR=1" "env NO_COLOR=1 $(printf '%q ' "${BSNG_BIN}") help"
guard "TERM=dumb" "env -u NO_COLOR TERM=dumb $(printf '%q ' "${BSNG_BIN}") help"

printf 'aide : colonnes alignées, colorée seulement sur un terminal\n'

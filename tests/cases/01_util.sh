#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
# shellcheck disable=SC2310,SC2312 # assertions : fonctions et substitutions appelées dans les conditions
# shellcheck source=../lib.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"
# shellcheck source=../../lib/util.sh
source "${BSNG_ROOT}/lib/util.sh"

# --- tailles --------------------------------------------------------------
assert_eq "1024" "$(parse_bytes 1K)" "1K"
assert_eq "1073741824" "$(parse_bytes 1GiB)" "1GiB"
assert_eq "1048576" "$(parse_bytes '1 M')" "1 M"
assert_eq "1024" "$(parse_bytes 1024)" "octets bruts"
assert_eq "0" "$(parse_bytes 0)" "zéro"

run_capture parse_bytes "10XB"
assert_eq "1" "${RC}" "10XB doit être refusé"

# --- formatage ------------------------------------------------------------
assert_eq "512 B" "$(fmt_bytes 512)" "octets"
assert_eq "1.0 KiB" "$(fmt_bytes 1024)" "kio"
assert_eq "2.0 MiB" "$(fmt_bytes 2097152)" "mio"
# deux décimales : un compteur de progression doit bouger toutes les 5 s
assert_eq "2.00 MiB" "$(fmt_bytes 2097152 2)" "mio, deux décimales"
assert_eq "5.00 GiB" "$(fmt_bytes 5368709120 2)" "gio, deux décimales"
assert_eq "5.04 GiB" "$(fmt_bytes 5422395392 2)" "gio, tronqué (pas arrondi)"
assert_eq "2 MiB" "$(fmt_bytes 2097152 0)" "sans décimale"
assert_eq "2.0 MiB" "$(fmt_bytes 2097152 9)" "précision aberrante ramenée à 1"

# --- dates / identifiants -------------------------------------------------
assert_eq "2026-11-10" "$(snap_day 2026-11-10T02-00-00Z)" "jour"
assert_eq "2026-11" "$(snap_month 2026-11-10T02-00-00Z)" "mois"
is_snap_id "2026-11-10T02-00-00Z" || fail "id standard refusé"
is_snap_id "2026-11-10T02-00-00Z-tag" || fail "id avec tag refusé"
# identifiants locaux (format courant) : heure locale + décalage compact
is_snap_id "2026-11-10T03-00-00+0100" || fail "id local refusé"
is_snap_id "2026-07-10T03-00-00+0200-tag" || fail "id local avec tag refusé"
is_snap_id "2026-11-10T03-00-00+0100-2" || fail "id local avec suffixe anti-collision refusé"
if is_snap_id "2026-11-10T02-00-00"; then
	fail "un id sans fuseau ne doit pas être accepté"
fi
# snap_ts produit ce format local, décalage compris
ts=$(snap_ts)
case ${ts} in
*[+-][0-9][0-9][0-9][0-9]) ;;
*) fail "snap_ts sans décalage horaire : ${ts}" ;;
esac
is_snap_id "${ts}" || fail "snap_ts ne produit pas un id recevable : ${ts}"
if is_snap_id "latest"; then
	fail "latest ne doit pas être un id de snapshot"
fi

# --- accords : jamais « (s) » ---------------------------------------------
assert_eq "0 répertoire" "$(plural 0 répertoire)" "zéro reste au singulier"
assert_eq "1 répertoire" "$(plural 1 répertoire)" "un : singulier"
assert_eq "2 répertoires" "$(plural 2 répertoire)" "deux : pluriel régulier"
assert_eq "3 journaux" "$(plural 3 journal journaux)" "pluriel irrégulier"
assert_eq "1 journal" "$(plural 1 journal journaux)" "irrégulier au singulier"
assert_eq "2 entrées relevées" "$(plural 2 "entrée relevée" "entrées relevées")" "groupe accordé au pluriel"
assert_eq "1 entrée relevée" "$(plural 1 "entrée relevée" "entrées relevées")" "groupe accordé au singulier"

# --- chemins --------------------------------------------------------------
assert_eq "/a/b" "$(abspath /a/./b)" "normalisation"
assert_eq "/a/c" "$(abspath /a/b/../c)" "remontée"

# --- listes ---------------------------------------------------------------
assert_eq "home srv" "$(split_list 'home,srv' | tr '\n' ' ' | sed 's/ $//')" "virgules"
if is_true "non"; then
	fail "'non' ne doit pas être vrai"
fi
is_true "OUI" || fail "'OUI' doit être vrai"

printf 'config/util : ok\n'

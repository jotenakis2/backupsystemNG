#!/usr/bin/env bash
# shellcheck enable=all
# shellcheck shell=bash
#
# Cas 101 — chaque snapshot emporte son mode d'emploi et le relevé de la
# configuration qui l'a produit.
#
# Un arbre de sauvegarde doit se remonter sans la machine qui l'a écrit, donc
# sans la documentation du dépôt et sans son binaire. Deux fichiers à la racine
# du snapshot : RESTORE.md (rendu depuis le gabarit livré — une seule source,
# sinon il dérive du comportement réel de `restore`) et run-config.env (la
# configuration RÉSOLUE, en liste blanche : les clés qui expliquent le snapshot
# sont recopiées, les autres partent en `<set>`).
source "$(dirname -- "${BASH_SOURCE[0]}")/../lib.sh"

sandbox_init
# Des valeurs qui ne doivent JAMAIS se retrouver dans un snapshot : elles
# désignent une infrastructure ou une boîte.
conf_put EMAIL "secret@example.invalid"
conf_put SSH_HOST "root@nas.interne.invalid"
conf_put SSH_PATH "/volume/secret"
bsng --quiet backup >/dev/null
id_s=$(latest_id system)
id_d=$(latest_id data)

for pair in "system:${SYSSNAPS}:${id_s}" "data:${DATASNAPS}:${id_d}"; do
	fam=${pair%%:*}
	rest=${pair#*:}
	snaps=${rest%%:*}
	id=${rest##*:}
	root=${snaps}/${id}

	# 1. les trois fichiers sont là, à la racine du snapshot (pas dans meta/).
	assert_exists "${root}/RESTORE.md"
	assert_exists "${root}/RESTORE-fr.md"
	assert_exists "${root}/run-config.env"

	# 2. le gabarit est REMPLI : aucun jeton ne survit à l'écriture, dans
	#    AUCUNE des deux langues.
	if grep -q '@@' "${root}/RESTORE.md"; then
		fail "gabarit non rempli dans RESTORE.md (${fam}): $(grep -o '@@[A-Z_]*@@' "${root}/RESTORE.md" | sort -u | tr '\n' ' ')"
	fi
	if grep -q '@@' "${root}/RESTORE-fr.md"; then
		fail "gabarit non rempli dans RESTORE-fr.md (${fam}): $(grep -o '@@[A-Z_]*@@' "${root}/RESTORE-fr.md" | sort -u | tr '\n' ' ')"
	fi
	# 2 bis. Les marqueurs de mode ne survivent pas non plus : le document d'un
	#    snapshot système ne porte pas la section propre au mode --user.
	if grep -q '<!--' "${root}/RESTORE.md" "${root}/RESTORE-fr.md"; then
		fail "marqueur de gabarit laissé dans le document (${fam}): $(grep -h -o '<!--[^>]*-->' "${root}/RESTORE.md" "${root}/RESTORE-fr.md" | sort -u | tr '\n' ' ')"
	fi
	if grep -q 'account repository\|dépôt de compte' "${root}/RESTORE.md" "${root}/RESTORE-fr.md"; then
		fail "un snapshot système emporte la section --user (${fam})"
	fi

	# 3. il dit l'essentiel : les deux voies, et l'ordre system → data.
	assert_contains "rsync -aHAX" "$(cat "${root}/RESTORE.md")" "voie sans l'outil (${fam})"
	assert_contains "backupsystem restore" "$(cat "${root}/RESTORE.md")" "voie avec l'outil (${fam})"
	assert_contains "Before you boot" "$(cat "${root}/RESTORE.md")" "les contrôles avant démarrage (${fam})"
	assert_contains "${id}" "$(cat "${root}/RESTORE.md")" "l'identifiant du snapshot (${fam})"
	# La version française est bien française, et porte les mêmes commandes.
	assert_contains "Avant de démarrer" "$(cat "${root}/RESTORE-fr.md")" "les contrôles, en français (${fam})"
	assert_contains "backupsystem restore" "$(cat "${root}/RESTORE-fr.md")" "les commandes, en français (${fam})"
	assert_contains "RESTORE.md" "$(cat "${root}/RESTORE-fr.md")" "renvoi vers la version anglaise (${fam})"
	assert_contains "RESTORE-fr.md" "$(cat "${root}/RESTORE.md")" "renvoi vers la version française (${fam})"

	# 4. le relevé nomme les familles … et ne recopie aucun secret.
	assert_contains "DATA_ROOT=" "$(cat "${root}/run-config.env")" "DATA_ROOT relevé (${fam})"
	for secret in "secret@example.invalid" "nas.interne.invalid" "/volume/secret"; do
		if grep -qF -- "${secret}" "${root}/run-config.env"; then
			fail "valeur sensible recopiée dans run-config.env (${fam}): ${secret}"
		fi
	done
	assert_contains "SSH_HOST=<set>" "$(cat "${root}/run-config.env")" "SSH_HOST relevé comme <set> (${fam})"
	assert_contains "EMAIL=<set>" "$(cat "${root}/run-config.env")" "EMAIL relevé comme <set> (${fam})"
done

# 5. Les gabarits livrés sont la source unique : ils sont dans share/templates,
#    installés par le Makefile (share/templates/*), et ils portent les jetons.
assert_exists "${BSNG_ROOT}/share/templates/RESTORE.md"
assert_exists "${BSNG_ROOT}/share/templates/RESTORE-fr.md"
assert_contains "@@SNAPSHOT@@" "$(cat "${BSNG_ROOT}/share/templates/RESTORE.md")" "le gabarit porte ses jetons"
assert_contains "@@SNAPSHOT@@" "$(cat "${BSNG_ROOT}/share/templates/RESTORE-fr.md")" "le gabarit français porte ses jetons"

ok "chaque snapshot porte RESTORE.md et run-config.env, sans secret"

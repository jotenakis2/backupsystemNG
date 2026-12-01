# awesome-selfhosted

Entrée à ajouter dans la section **Backup** de
[`awesome-selfhosted`](https://github.com/awesome-selfhosted/awesome-selfhosted),
dans l'ordre alphabétique, avec la ligne exacte :

```markdown
- [backupsystemNG](https://github.com/jotenakis2/backupsystemNG) - Backs up the whole system and the data paths through rsync snapshots: plain file trees, no repository format, restorable with bare `rsync`. `GPL-3.0` `Bash`
```

## Avant d'ouvrir la PR

Leurs critères, à vérifier sur la version du moment de `CONTRIBUTING.md` : la
licence libre, l'activité (des releases récentes), une documentation en anglais
avec installation et usage, et un projet qui n'est ni un script personnel ni une
coquille. Les trois premiers sont remplis :

    licence      GPL-3.0-or-later, fichier LICENSE en place
    activité     v2.2.0 publiée, CHANGELOG bilingue, CI verte
    doc          README.md en anglais (README.fr.md à côté), RESTORE.md livré
                 dans chaque snapshot

Ce qui manque encore, et qui fait rejeter une PR sans discussion : **la preuve
d'usage**. Un dépôt à un seul auteur et zéro étoile se fait refuser comme
« personal project ». L'ordre raisonnable est donc : AUR publié, un ou deux
posts qui amènent des utilisateurs, puis la PR.

## Où d'autre, même famille

- **awesome-sysadmin** (section *Backup software*) : même entrée, même critères.
- **awesome-linux** / **awesome-cli-apps** : plus permissifs, moins de trafic.

Une PR par dépôt, une ligne, pas de reformulation marketing : ces listes
refusent le ton publicitaire et demandent une description factuelle.

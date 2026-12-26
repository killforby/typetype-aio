# Maintenance de TypeType AIO

*Maintainer notes, in French: how to publish an update and keep the changelog.*

Ce document décrit quoi faire quand il y a une mise à jour à publier, et comment tenir le journal des versions (`CHANGELOG.md`).

## 1. Deux sortes de mises à jour

| | Nouvelle version de TypeType | Changement de ce dépôt |
|---|---|---|
| Exemple | TypeType passe de 1.24.1 à 1.25.0 | Un correctif, un nouveau réglage dans le modèle |
| Qui s'en occupe | GitHub, tout seul | Toi, avec la procédure ci-dessous |
| Entrée dans `CHANGELOG.md` | Non | Oui, toujours |
| Page Releases | « TypeType 1.25.0 », créée toute seule | « Launcher 1.0.1 », créée toute seule à partir du changelog |

### Nouvelle version de TypeType : rien à faire

Chaque jour vers 5 h 17 UTC, GitHub regarde si TypeType a sorti une version. Si oui, il construit l'image avec cette version, la démarre pour de vrai (avec Redis puis Dragonfly, arrêt, second démarrage), la publie (`:1.25.0` et `:latest`) et crée la release « TypeType 1.25.0 ».

Si la construction est rouge, rien n'est publié et les utilisateurs restent sur la version précédente. Cela veut dire que TypeType a changé quelque chose que l'image ne suit pas toute seule (un nouveau service, un nouveau volume, une autre génération de PostgreSQL) ou que l'image ne démarre plus : il faut corriger avec la procédure ci-dessous.

**PostgreSQL.** Les fichiers d'une base PostgreSQL 17 ne se lisent pas avec PostgreSQL 18. Le jour où TypeType change de génération, la construction s'arrête exprès (`EXPECTED_PG_MAJOR` dans `tools/build.sh`). Ne change pas ce numéro sans avoir prévu la conversion des données des utilisateurs.

Pour lancer la construction à la main : onglet **Actions**, **Build image**, **Run workflow**.

### Changement de ce dépôt : cinq étapes

1. Choisir le numéro de version (partie 2)
2. Écrire l'entrée du changelog (partie 3)
3. Tester sur le serveur (partie 4)
4. Envoyer sur GitHub (partie 5)
5. Vérifier (partie 6)

## 2. Choisir le numéro de version

Le numéro a trois parties : `MAJEUR.MINEUR.CORRECTIF`. Il augmente toujours, et un numéro déjà publié ne se réutilise jamais.

| Ce qui change | Quelle partie augmente | Exemple |
|---|---|---|
| Un correctif, rien de nouveau pour l'utilisateur | la dernière | 1.0.0 devient 1.0.1 |
| Une nouveauté, sans rien à faire pour l'utilisateur | celle du milieu, la dernière revient à 0 | 1.0.1 devient 1.1.0 |
| L'utilisateur doit faire quelque chose avant ou après la mise à jour | la première, les autres reviennent à 0 | 1.1.0 devient 2.0.0 |

## 3. Écrire l'entrée du changelog

Le numéro de version du lanceur n'est écrit qu'à un seul endroit : le premier titre de version de `CHANGELOG.md`. GitHub le lit pour numéroter l'image et pour remplir la release.

### Les règles

- La nouvelle entrée se place **tout en haut**, juste au-dessus de la précédente.
- Le titre a exactement cette forme, avec la date du jour (année-mois-jour) : `## [1.0.1] - 2027-01-15`
- Les changements sont rangés sous `### Added` (nouveautés), `### Changed` (changements), `### Fixed` (corrections) ou `### Removed` (suppressions). N'écris que les rubriques utiles.
- Chaque changement est une ligne qui commence par `- `. Il en faut au moins une.
- Le texte est en anglais et s'adresse à l'utilisateur : ce qui change pour lui, pas le détail technique.
- Si l'utilisateur doit faire quelque chose, c'est la première ligne de l'entrée, sous la forme `**Action needed:** ce qu'il doit faire`.

### Un exemple

```markdown
## [1.1.0] - 2027-02-03

### Added

- New setting "Stop timeout" in the template.

### Fixed

- The storage of downloads is now prepared on a new install that uses an external PostgreSQL.

## [1.0.0] - 2026-12-24
```

### Ce qui ne va pas dans le changelog

- Une nouvelle version de TypeType : elle a sa propre release, créée toute seule.
- Une retouche du README seule : pas besoin de nouvelle version.

### Vérifier l'entrée

Depuis le dossier du projet :

```bash
tools/changelog.sh check && tools/changelog.sh version && tools/changelog.sh notes
```

La commande affiche le numéro lu puis le texte qui ira dans la release. En cas d'erreur, elle dit quelle ligne corriger.

## 4. Tester sur le serveur avant d'envoyer

Construis l'image depuis l'archive, sans rien publier, puis lance le contrôle de démarrage :

```bash
F=$(find /mnt/disk2 -maxdepth 3 -name 'typetype-aio.tar.gz' | head -n 1); echo "$F"
rm -rf /tmp/typetype-aio && cd /tmp && tar xzf "$F" && cd typetype-aio
bash tools/build.sh && bash tests/smoke.sh typetype-aio:test
```

Le contrôle doit finir par `All good`. Il ne touche pas à ton conteneur TypeType-AIO.

Pour essayer avec tes données : dans Unraid, ouvre le conteneur **TypeType-AIO**, **Edit**, remplace le champ **Repository** par `typetype-aio:test`, puis **Apply**. Regarde le journal et teste TypeType. Un simple redémarrage ne suffit pas : il garde l'ancienne image.

Une fois la mise à jour publiée, remets `ghcr.io/killforby/typetype-aio:latest` dans **Repository**.

## 5. Envoyer sur GitHub

### Créer un jeton d'accès

Git n'accepte pas le mot de passe du compte. Un jeton expire, il en faut donc un nouveau à chaque fois.

1. Ouvre https://github.com/settings/tokens
2. **Generate new token**, puis **Generate new token (classic)**
3. **Note** : `typetype-aio`, **Expiration** : 7 days
4. Coche `repo` et `workflow` (sans `workflow`, GitHub refuse l'envoi)
5. **Generate token**, puis copie-le : il ne s'affiche qu'une fois

Ne le colle nulle part ailleurs que dans le terminal, et supprime-le sur la même page une fois l'envoi fait.

### Envoyer

Dans le terminal d'Unraid. Change le numéro dans le message de la ligne `git commit`.

```bash
F=$(find /mnt/disk2 -maxdepth 3 -name 'typetype-aio.tar.gz' | head -n 1); echo "$F"
rm -rf /tmp/typetype-aio-pub
git clone https://github.com/killforby/typetype-aio.git /tmp/typetype-aio-pub && cd /tmp/typetype-aio-pub
git rm -rq . && tar xzf "$F" --strip-components=1
tools/changelog.sh check && tools/changelog.sh version
git add -A && git status --short
git config user.name "killforby"
git config user.email "killforby@users.noreply.github.com"
git commit -m "Version 2.0.1"
```

`git status --short` liste les fichiers modifiés : vérifie que c'est bien ce que tu attends. Puis, seule :

```bash
git push
```

- **Username** : `killforby`
- **Password** : le jeton (rien ne s'affiche pendant la saisie)

### Pour une petite retouche

Un fichier peut aussi se modifier directement sur github.com : ouvre-le, clique sur le crayon, puis **Commit changes**. C'est pratique pour le README ou le changelog. Les règles restent les mêmes.

## 6. Ce qui se passe après l'envoi, et quoi vérifier

GitHub lance la construction si l'envoi touche `Dockerfile`, `rootfs/`, `tests/`, `tools/`, `CHANGELOG.md` ou le fichier de construction. Elle dure plus longtemps qu'avant, car l'image contient tout TypeType. Un envoi qui ne touche que le README ne construit rien, c'est normal.

1. **Actions** : la construction doit finir avec une coche verte. Elle vérifie le changelog, construit l'image, la démarre pour de vrai, et ne publie rien si une étape échoue.
2. **Releases** : une release « Launcher 1.0.1 » apparaît, avec le texte du changelog.
3. **Sur le serveur** : Unraid propose la mise à jour du conteneur. Après l'avoir appliquée, la première ligne du journal affiche `TypeType AIO 2.0.1`. La commande `docker exec TypeType-AIO tt version` le confirme.

La release d'une version n'est créée qu'une fois. Si tu envoies un changement sans augmenter le numéro, l'image est reconstruite mais aucune release n'apparaît : augmente toujours le numéro.

## 7. En cas de problème

| Ce que tu vois | Ce que ça veut dire | Quoi faire |
|---|---|---|
| Rouge à l'étape « Build the image », ligne `[build] ERROR` | TypeType a changé un service, un volume ou la génération de PostgreSQL, ou une image officielle manque | Lis la ligne `[build] ERROR` : elle dit ce qui a changé |
| Rouge à l'étape « Start the image », ligne `[smoke] FAILED` | L'image ne démarre pas, ou un service s'arrête | Le journal du conteneur est affiché juste en dessous : cherche la première erreur |
| Rouge à l'étape « Free disk space » ou `no space left on device` | La machine de GitHub n'a plus assez de place pour l'image | Relance la construction ; si ça revient, il faut alléger l'étape de nettoyage |
| `changelog: ... is not a version heading` | Un titre `## ` n'a pas la bonne forme | Reprends la forme `## [1.0.1] - 2027-01-15` |
| `changelog: ... the newest version goes first` | La nouvelle entrée n'est pas en haut, ou le numéro existe déjà | Place-la au-dessus et augmente le numéro |
| `changelog: ... lists no change` | L'entrée n'a aucune ligne commençant par `- ` | Ajoute les changements |
| `refusing to allow a Personal Access Token ... workflow` | Le jeton n'a pas la case `workflow` | Refais un jeton avec `repo` et `workflow` |
| Aucune construction la nuit depuis longtemps | GitHub met en pause les planifications d'un dépôt sans activité depuis 60 jours | Onglet **Actions**, **Enable workflow** |
| Une mise à jour publiée pose problème | | Corrige et publie un nouveau numéro. Ne réutilise jamais l'ancien |

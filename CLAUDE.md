# Modifier matrx-screen

La personne qui te demande un changement n'est pas forcément développeuse : parle-lui simplement, fais la technique toi-même, et montre-lui le résultat sur son clavier.

## Préparer (une fois)

Installer le programme ne demande rien, mais le modifier demande `git` et `swiftc`, qui viennent avec les outils d'Apple. Si `xcode-select -p` échoue, lance `xcode-select --install` : une fenêtre s'ouvre, la personne accepte, et le téléchargement est long (plus d'un gigaoctet).

```sh
git clone https://github.com/mnapoli/matrx-screen.git ~/matrx-screen
```

Si le dossier existe déjà, il peut contenir des changements faits pour cette personne : regarde `git status` et `git log` avant tout `git pull`, et ne les écrase pas.

## Changer, essayer, installer

- `./build.sh` compile `matrx-screen` (Mac Apple et Intel).
- `./matrx-screen --print` affiche ce qui serait envoyé, sans toucher au clavier. Il ne s'arrête pas tout seul.
- `./install.sh` compile, remplace le programme installé et le relance. Les réglages sont gardés.
- Le journal est dans `~/Library/Logs/matrx-screen.log`.
- `--date 2027-01-01` fait croire au clavier qu'on est un autre jour, `--voice open|speaking|muted|deaf|off` remplace Discord. Deux programmes qui tournent en même temps se contredisent : arrête d'abord celui qui est installé (`launchctl bootout gui/$(id -u)/fr.mnapoli.matrx-screen`), puis `./install.sh` pour le remettre.

Garde les changements dans des commits locaux. Pour revenir à la version d'origine : refaire l'étape 2 de [INSTALL.md](INSTALL.md).

## Le code

- `main.swift` : le clavier (Raw HID), le volume, le CPU, la RAM, la batterie, l'envoi chaque seconde.
- `claude.swift` : les limites, lues dans la réponse de `claude -p "/usage"` toutes les 5 minutes.
- `discord.swift` : l'état du micro, par le socket local de l'app Discord ([RPC](https://docs.discord.com/developers/topics/rpc)). Discord ne l'autorise qu'à une application dont la personne connectée est propriétaire ou testeuse. Le secret et le jeton sont dans `~/Library/Application Support/matrx-screen/discord.json` : ne les affiche pas et ne les commite pas.

Rien ne tourne quand le clavier est débranché. Garde le programme léger : pas de dépendance, pas de travail inutile chaque seconde.

## Ce que le clavier comprend

Messages Raw HID de 32 octets, complétés par des zéros, vers l'interface usage page `0xFF60`, usage `0x61`. USB `FEED:0B05` pour le clavier avec le chien, `FEED:0B04` pour l'autre.

| Octets | Contenu |
|---|---|
| 0 | `0x4D` |
| 1 | version, `1` |
| 2 | type, voir plus bas |

| Type | Suite |
|---|---|
| 1, volume | pourcentage (255 = inconnu), coupé (0 ou 1) |
| 2, chaque seconde | CPU %, RAM %, batterie % (255 = aucune), heure, minute, jour, mois, année depuis 2000 |
| 3, limites Claude | 5 heures %, semaine % (255 = inconnu), minutes avant chaque remise à zéro (2 octets chacune, octet de poids fort en premier) |
| 4, vocal | état (0 inconnu, 1 hors salon, 2 micro ouvert, 3 micro coupé, 4 casque coupé), parle (0 ou 1) |

Sans message de type 2 pendant 5 secondes, le clavier considère que le programme est arrêté.

Le dessin (le chien, les textes, les couleurs des lumières) est dans le clavier, pas ici. On peut donc :

- **changer d'où viennent les infos** : par exemple l'état du micro d'une autre app que Discord, avec le type 4 ;
- mais pour **ajouter un affichage ou changer le chien**, il faut changer le firmware du clavier. Il est dans un autre dépôt, [matrx-firmware](https://github.com/mnapoli/matrx-firmware), avec son propre guide : [CLAUDE.md](https://github.com/mnapoli/matrx-firmware/blob/main/CLAUDE.md).

N'envoie pas d'autres types de messages sur cette interface : l'éditeur de touches Vial s'en sert aussi, et un message inconnu pourrait changer la disposition des touches.

## Publier une version (Matthieu)

```sh
./build.sh && gh release create vX.Y matrx-screen --title vX.Y --notes "…"
```

`install.sh` télécharge la dernière release quand il est lancé seul.

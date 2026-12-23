# Installer le programme du clavier sur un Mac

Cette page est pour Claude Code. La personne qui te l'a donnée a reçu un clavier fait à la main, avec un petit écran où vit un chien. Le chien marche déjà tout seul. Ce programme lui donne en plus l'heure, le volume, les limites d'utilisation de Claude et l'état du micro sur Discord.

Fais toi-même tout ce que tu peux. Pour le reste, guide la personne **une étape à la fois**, en français et sans jargon : elle n'a pas à comprendre la technique. Dis-lui en une phrase ce que tu vas faire avant de commencer.

## Ce qui est installé

- `~/.local/bin/matrx-screen` : le programme (Swift, 500 Ko, Mac Apple et Intel, macOS 13 ou plus récent). Pas de droits administrateur.
- `~/Library/LaunchAgents/fr.mnapoli.matrx-screen.plist` : le lance à l'ouverture de session.
- `~/Library/Logs/matrx-screen.log` : son journal.
- `~/Library/Application Support/matrx-screen/` : l'accès à Discord, lisible par ce compte seulement.

Il n'envoie rien sur internet, sauf à Discord pour obtenir l'accès, et à Claude à travers la commande `claude`. Il ne lit pas ce qui est tapé au clavier. Le code est dans ce dépôt, tu peux le lire.

## 1. Vérifier le Mac et le clavier

```sh
sw_vers -productVersion
ioreg -p IOUSB -l -w0 | grep '"idProduct" = 2821'
```

- Il faut macOS 13 ou plus récent.
- Si la deuxième commande n'affiche rien, demande de brancher le clavier, puis recommence.
- Si le Mac ouvre une fenêtre « Assistant réglages clavier », dis de la fermer sans rien choisir. Le clavier est réglé pour un Mac en français (AZERTY). Si les touches `@` et `<` sont inversées, le type choisi est « ISO » : dans Réglages Système > Clavier > Modifier le type de clavier, choisir « ANSI ».

## 2. Installer le programme

```sh
dir=$(mktemp -d)
curl -fsSL https://raw.githubusercontent.com/mnapoli/matrx-screen/main/install.sh -o "$dir/install.sh"
cat "$dir/install.sh"
```

Lis le script, puis lance-le :

```sh
sh "$dir/install.sh"
sleep 3; cat ~/Library/Logs/matrx-screen.log
```

Le journal doit contenir `keyboard connected`. macOS peut afficher une notification « Éléments en arrière-plan ajoutés » : c'est normal.

L'heure est maintenant sur l'écran du clavier. Demande à la personne de tourner la molette : le volume s'affiche en grand.

## 3. Les limites Claude

Le programme demande les limites à Claude Code en ligne de commande, toutes les 5 minutes. Ça ne consomme rien, et ça compte aussi l'usage de l'app et du site. L'app Claude ne suffit pas : il faut la commande `claude`, avec sa propre connexion.

Regarde si elle est déjà là :

```sh
ls -l ~/.local/bin/claude /opt/homebrew/bin/claude /usr/local/bin/claude 2>/dev/null
```

Sinon, installe-la (installation officielle) :

```sh
curl -fsSL https://claude.ai/install.sh | bash
```

Vérifie la connexion **avec un environnement vide**. Sans ça, la commande peut profiter de ta propre session et sembler connectée alors que le programme, lui, ne le sera pas. Remplace le chemin si `claude` est ailleurs :

```sh
env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin ~/.local/bin/claude auth status
```

Si `loggedIn` est `false`, préviens la personne qu'une page va s'ouvrir dans son navigateur, où elle doit se connecter avec le même compte que dans l'app Claude. Lance la commande en arrière-plan, puis attends qu'elle se termine :

```sh
env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin ~/.local/bin/claude auth login
```

Si la page donne un code à recopier, la commande doit tourner dans un terminal : demande à la personne d'ouvrir l'app Terminal, d'y coller `~/.local/bin/claude auth login` et d'y coller le code. Le code ne doit pas passer par la conversation.

Relance ensuite le programme et regarde le journal :

```sh
launchctl kickstart -k gui/$(id -u)/fr.mnapoli.matrx-screen
sleep 15; cat ~/Library/Logs/matrx-screen.log
```

Il doit contenir `claude: limits received`. Sinon, regarde ce que répond la même commande que le programme :

```sh
env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin ~/.local/bin/claude -p "/usage" --no-session-persistence --safe-mode
```

Il faut une ligne `Current week (all models): …% used`. Une ligne `Current session` manquante est normale quand Claude n'a pas servi depuis 5 heures.

## 4. Discord

Il faut l'app Discord pour Mac, ouverte et connectée. Discord dans le navigateur ne marche pas.

Discord ne donne l'état du micro qu'à une « application » créée par la personne elle-même. C'est gratuit, privé, et ça prend 2 minutes. C'est à elle de le faire, sur son compte. Ouvre-lui la page, puis donne-lui les étapes une par une :

```sh
open https://discord.com/developers/applications
```

1. Se connecter avec son compte Discord habituel.
2. **Nouvelle application**, un nom (« Clavier » par exemple), accepter les conditions, **Créer**.
3. Dans le menu de gauche, **OAuth2**.
4. Sous **Redirections**, ajouter exactement `http://localhost`, puis **enregistrer** avec la barre qui apparaît en bas.
5. Ne rien cocher dans « Générateur d'URL OAuth2 », et laisser « Client public » désactivé.
6. Sous **Clé secrète du client**, cliquer sur **Réinitialiser la clé secrète** (Discord peut demander un mot de passe ou un code). Garder la page ouverte : la clé ne s'affiche qu'une fois.

**La clé secrète ne doit jamais être collée dans la conversation.** Le programme la demande lui-même, dans une fenêtre du Mac. Préviens la personne que deux fenêtres vont s'ouvrir l'une après l'autre, la première pour l'**identifiant du client**, la seconde pour la **clé secrète**, puis que Discord va lui demander d'**autoriser** l'application : elle a 2 minutes pour accepter. Quand elle est prête, lance cette commande en arrière-plan (elle attend ses réponses), et attends la fin :

```sh
~/.local/bin/matrx-screen --discord </dev/null
```

- `Connecté à Discord` : c'est bon, le programme installé le voit tout seul en 10 secondes.
- `Pas de réponse de Discord` : l'app n'est pas ouverte, ou la demande n'a pas été acceptée. Recommencer.
- Une erreur qui parle de `redirect_uri` : la redirection n'est pas exactement `http://localhost`, ou n'a pas été enregistrée.
- Une erreur qui parle de `client` ou `invalid_client` : la clé secrète a été mal copiée. La réinitialiser et recommencer.

## 5. Vérifier ensemble

```sh
cat ~/Library/Logs/matrx-screen.log
```

Il doit y avoir `keyboard connected`, `claude: limits received` et `discord: connected`.

Demande ensuite à la personne d'aller dans un salon vocal Discord, puis de couper son micro et son casque. Les lumières du clavier suivent :

| Discord | Lumières | Le chien |
|---|---|---|
| Micro ouvert | vertes, plus fortes quand elle parle | porte un casque, aboie de temps en temps |
| Micro coupé | rouges | a un os dans la gueule |
| Casque coupé | bleues | a un os, sans casque |
| Hors d'un salon | jaunes | normal |

## 6. Lui expliquer le chien

- Il gagne une croquette toutes les 300 frappes.
- Pour s'en occuper : garder **fn**, choisir avec la **molette** (croquette, jouer, câlin), puis relâcher **fn**. Pour ne rien faire, relâcher sur « Annuler ».
- Il a faim ou s'ennuie seulement quand elle travaille, et il ne meurt jamais. Il grandit avec les jours.
- Il s'endort quand elle s'arrête de taper.

Il a aussi quelques surprises. Si tu en devines, ne les raconte pas.

## Plus tard

- Changer le programme (autre info, autre app que Discord…) : voir [CLAUDE.md](CLAUDE.md). Dis à la personne que c'est possible, et qu'il suffit de te le demander.
- Changer le chien, les touches ou les lumières : c'est le firmware du clavier, voir [matrx-firmware](https://github.com/mnapoli/matrx-firmware/blob/main/CLAUDE.md).
- Mettre à jour : refaire l'étape 2. Les réglages sont gardés.
- Désinstaller, réglages compris : télécharger `install.sh` comme à l'étape 2, puis `sh install.sh --remove`. L'application Discord se supprime sur la même page qu'à l'étape 4.
- Si l'écran ne montre plus l'heure : regarder le journal, puis `launchctl kickstart -k gui/$(id -u)/fr.mnapoli.matrx-screen`.

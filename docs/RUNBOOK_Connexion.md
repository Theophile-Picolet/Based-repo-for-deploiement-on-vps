# Runbook : configuration et sécurisation SSH d'un VPS Ubuntu

Atelier "Sécurisation simple d'un VPS" (Simplon). Rédigé le 16/12/2026.

## 1. Contexte

| Élément | Valeur |
|---|---|
| Serveur | VM `vm-29`, Ubuntu 24.04.5 LTS |
| Adresse IP publique | 141.95.126.70 |
| Port SSH (redirigé par l'hôte Proxmox) | 2229 |
| Utilisateur | `ubuntu` (sudo) |
| Poste client | macOS, terminal zsh |
| Clé SSH | `~/.ssh/briefCiCd` (ed25519) |
| Alias SSH | `briefCiCd` |

Contraintes de l'environnement :

- Le serveur physique est partagé avec les autres élèves. Seule la VM personnelle est modifiée.
- Le port SSH ne doit pas être changé : la redirection est gérée par l'infrastructure, une modification couperait l'accès.

## 2. Prérequis

- IP, port, utilisateur et mot de passe initial fournis pour la VM.
- Client `ssh` disponible sur le poste (`ssh` sans argument affiche l'aide).
- Les clés déjà présentes dans `~/.ssh` ne doivent pas être écrasées : la nouvelle clé reçoit un nom dédié.

## 3. Procédure

Les étapes 1 à 4 s'exécutent sur le poste local. Les étapes 5 à 7 s'exécutent sur le serveur.

### Étape 1 : générer la paire de clés (poste local)

```bash
ssh-keygen -t ed25519 -C "briefCiCd" -f ~/.ssh/briefCiCd
```

- `-t ed25519` : algorithme moderne.
- `-C` : commentaire d'identification.
- `-f` : nom de fichier dédié, pour ne pas écraser `id_ed25519`.
- La passphrase a été laissée vide (Entrée deux fois) : la clé privée n'est pas chiffrée. Quiconque obtient le fichier `~/.ssh/briefCiCd` peut se connecter au serveur, donc le fichier ne doit jamais quitter le poste.

Vérification :

```bash
ls ~/.ssh
```

Résultat attendu : `briefCiCd` (privée) et `briefCiCd.pub` (publique).
Empreinte de la clé : `SHA256:80oV5Rrfoai42YyLYUZz5CGwWBj7qrSUwxwCs2HD5vc`.

Erreur rencontrée : `ssh-keygen -t ed25519_briefCiCd` renvoie `unknown key type`. Le nom de la clé se donne avec `-f`, pas dans `-t`.

### Étape 2 : copier la clé publique sur le serveur (poste local)

```bash
ssh-copy-id -i ~/.ssh/briefCiCd.pub -p 2229 ubuntu@141.95.126.70
```

Le mot de passe de `ubuntu` est demandé une dernière fois. Résultat attendu : `Number of key(s) added: 1`.

### Étape 3 : raccourcir la commande avec `~/.ssh/config` (poste local)

```bash
nano ~/.ssh/config
```

```
Host briefCiCd
    HostName 141.95.126.70
    User ubuntu
    Port 2229
    IdentityFile ~/.ssh/briefCiCd
    IdentitiesOnly yes
```

### Étape 4 : tester la connexion par clé (poste local)

```bash
ssh briefCiCd
```

Résultat attendu : connexion sans mot de passe serveur et sans passphrase (la clé n'en a pas) et invite `ubuntu@vm-29:~$`.
Dans `/var/log/auth.log`, la ligne `Accepted publickey for ubuntu ... ED25519 SHA256:80oV5R...` confirme l'usage de la clé.

Ne passer à l'étape suivante que si ce test fonctionne.

### Étape 5 : désactiver l'authentification par mot de passe (serveur)

Garder une session SSH ouverte pendant toute la manipulation.

```bash
sudo nano /etc/ssh/sshd_config
```

Positionner, sans `#` devant :

```
PasswordAuthentication no
```

Vérifier la valeur effective (des fichiers de `/etc/ssh/sshd_config.d/` peuvent la surcharger) :

```bash
sudo sshd -T | grep -i passwordauthentication
```

Résultat attendu : `passwordauthentication no`.

Valider la syntaxe, puis redémarrer le service sans toucher au port :

```bash
sudo sshd -t
sudo systemctl restart ssh
```

`sshd -t` ne doit rien afficher.

### Étape 6 : vérifier le durcissement (second terminal, poste local)

```bash
ssh -o PubkeyAuthentication=no -p 2229 ubuntu@141.95.126.70
```

Résultat obtenu : `ubuntu@141.95.126.70: Permission denied (publickey).`, donc le mot de passe est refusé.

```bash
ssh briefCiCd
```

Résultat obtenu : connexion par clé toujours fonctionnelle.

### Étape 7 : installer et configurer fail2ban (serveur)

```bash
sudo apt install fail2ban
sudo nano /etc/fail2ban/jail.local
```

Contenu de `jail.local` (valeurs de l'énoncé : 5 échecs en 10 minutes, bannissement 1 heure) :

```
[sshd]
enabled = true
maxretry = 5
findtime = 10m
bantime = 1h
```

```bash
sudo systemctl restart fail2ban
sudo fail2ban-client status sshd
```

Résultat obtenu : jail `sshd` active, `Currently banned: 0`.

Les `SyntaxWarning` affichés pendant l'installation proviennent des fichiers de tests Python du paquet et sont sans effet.

Vérification du risque de blocage général : regarder d'où viennent les connexions.

```bash
sudo tail -n 20 /var/log/auth.log
```

Résultat obtenu : les connexions SSH arrivent avec l'adresse IP publique du poste client, et non avec celle de l'hôte Proxmox. fail2ban ne risque donc pas de bannir l'hôte. À confirmer en comparant cette adresse avec l'IP publique réelle du poste.

## 4. Retour arrière

- Perte d'accès par clé après l'étape 5 : utiliser la session SSH restée ouverte, remettre `PasswordAuthentication yes` dans `/etc/ssh/sshd_config`, puis `sudo systemctl restart ssh`.
- Si aucune session n'est ouverte : demander au formateur un accès par la console de l'hôte.
- Bon réflexe avant toute modification de `sshd_config` : `sudo cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak`.
- Adresse IP bannie par erreur : `sudo fail2ban-client set sshd unbanip <ip>`.

## 5. Dépannage

| Symptôme | Piste |
|---|---|
| Le mot de passe est encore demandé | `ssh -v briefCiCd` ; vérifier `IdentityFile`, les droits de `~/.ssh` (700) et de `authorized_keys` (600) sur le serveur |
| `Permission denied (publickey)` avec la clé | La clé publique n'est pas dans `~/.ssh/authorized_keys` du serveur ; relancer `ssh-copy-id` tant que le mot de passe est actif |
| `passwordauthentication yes` après modification | Un fichier de `/etc/ssh/sshd_config.d/` surcharge le réglage ; chercher avec `grep -ri passwordauthentication /etc/ssh/` |
| `unknown key type` | Mauvaise utilisation de `-t` ; utiliser `-t ed25519 -f <chemin>` |

## 6. Points ouverts

- Le serveur affiche `System restart required` et un noyau en attente (en cours : 6.8.0-147, attendu : 6.8.0-155). Un redémarrage de la VM reste à planifier.
- Les commandes `sudo apt update` et `sudo apt upgrade` demandées par l'énoncé ne figurent pas dans l'historique fourni.
- Le changement de mot de passe de l'utilisateur (`passwd`) conseillé par l'énoncé n'apparaît pas dans l'historique fourni.
- Le contenu exact de `jail.local` n'apparaît pas dans l'historique : les valeurs ci-dessus sont celles de l'énoncé.
- Non réalisés car hors de l'atelier ou à valider avec le formateur : pare-feu `ufw`, interdiction de la connexion `root`.

## 7. Maintenance

- Mises à jour régulières : `sudo apt update && sudo apt upgrade`.
- Consultation des bannissements : `sudo fail2ban-client status sshd`.
- Consultation des connexions : `sudo tail -n 50 /var/log/auth.log`.
- Rotation de la clé en cas de doute : générer une nouvelle paire, l'installer, puis retirer l'ancienne ligne de `~/.ssh/authorized_keys`.
- Ne jamais partager le fichier `briefCiCd` (clé privée), seul `briefCiCd.pub` peut être transmis.

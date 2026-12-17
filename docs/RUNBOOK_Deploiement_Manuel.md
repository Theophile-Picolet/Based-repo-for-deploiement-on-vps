# Runbook : déploiement manuel d'une application Docker Compose sur un VPS

Atelier "Déployer, automatiser et attaquer une API", partie 1 (déploiement manuel). Rédigé le 16/12/2026.

## 1. Contexte

| Élément | Valeur |
|---|---|
| Serveur | VM `vm-29`, Ubuntu 24.04.5 LTS (accès : alias SSH `briefCiCd`, voir `RUNBOOK_Connexion.md`) |
| Utilisateur | `ubuntu` (sudo) |
| Application | API Books (Express, TypeORM, PostgreSQL) |
| Repo d'origine | `Materiel-apprentissage/Based-repo-for-deploiement-on-vps` |
| Fork utilisé | `Theophile-Picolet/Based-repo-for-deploiement-on-vps` |
| Dossier sur le VPS | `~/apps/Based-repo-for-deploiement-on-vps` |
| Docker | 29.1.3 (paquet Ubuntu `docker.io`) |
| Docker Compose | 2.40.3 (paquet Ubuntu `docker-compose-v2`) |
| Nginx de l'hôte | 1.24.0 (paquet Ubuntu `nginx`) |
| Poste client | macOS, terminal zsh, Postman |

Contrainte de l'environnement : seul le port SSH (2229, redirigé par l'infrastructure) est joignable depuis l'extérieur, et aucun nom de domaine n'est disponible. Il n'y a donc pas de HTTPS ni d'accès public à l'API. Les tests se font par tunnel SSH (voir section 4).

## 2. Architecture

```
Internet --HTTPS--> Nginx de l'hôte (SSL) --> 127.0.0.1:7700
                                                  |
                          docker compose          v
                          nginx (container) --> api (Node) --> db (PostgreSQL)
                          adminer (127.0.0.1:8080)
```

- Le Nginx du container route `/auth`, `/books` et `/categories` vers l'API, limite le débit sur `/auth` et la taille des requêtes (config dans `default.conf`).
- Au démarrage, l'API joue les migrations, puis un seed idempotent, puis démarre.
- Docker ne publie que `127.0.0.1:7700` (Nginx du container) et `127.0.0.1:8080` (Adminer). L'API (3000) et la base (5432) restent dans le réseau Docker.
- Le Nginx de l'hôte est l'unique point d'entrée prévu vers Internet.

## 3. Prérequis

- Accès SSH au VPS (voir `RUNBOOK_Connexion.md`).
- Un compte GitHub et un fork du repo d'origine.
- Postman installé en local.
- Sur le VPS : Docker, le plugin Compose, Git, Nginx (installés à l'étape 5 de la procédure).

## 4. Procédure

Toutes les commandes s'exécutent sur le VPS (`ssh briefCiCd`), sauf indication contraire.

### Étape 1 : installer Docker et le plugin Compose

```bash
sudo apt update
sudo apt install -y docker.io
sudo apt install -y docker-compose-v2
sudo usermod -aG docker $USER
```

Se déconnecter puis se reconnecter en SSH pour que le groupe `docker` soit pris en compte. Vérification :

```bash
docker --version && docker compose version
docker run --rm hello-world
```

Résultat obtenu : Docker 29.1.3, Compose 2.40.3, message `Hello from Docker!` sans `sudo`.

- `-y` répond automatiquement "oui" à la confirmation d'apt.
- Le paquet `docker` d'Ubuntu n'est pas le moteur Docker. Le bon paquet est `docker.io`.
- `docker.io` n'inclut pas le plugin Compose : il faut `docker-compose-v2`.
- `usermod -aG docker` ajoute l'utilisateur au groupe `docker` (`-a` ajoute sans retirer les autres groupes). Ce groupe donne en pratique des droits équivalents à root : à réserver aux comptes de confiance.

### Étape 2 : vérifier la mémoire et ajouter du swap

```bash
free -h
df -h /
```

Constat : 1,9 Gi de RAM, aucun swap. Un build Node en parallèle de PostgreSQL peut être tué par l'OOM killer (erreur `Killed` ou `exit code 137`). Ajout d'un fichier swap de 4 Go :

```bash
sudo fallocate -l 4G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
free -h
```

Résultat obtenu : `Swap: 4.0Gi`. La ligne dans `/etc/fstab` rend le swap permanent après redémarrage. `chmod 600` réserve le fichier à root.

Le swap est un filet de sécurité : il est bien plus lent que la RAM.

### Étape 3 : récupérer le code

```bash
git --version
mkdir -p ~/apps && cd ~/apps
git clone https://github.com/Theophile-Picolet/Based-repo-for-deploiement-on-vps.git
cd Based-repo-for-deploiement-on-vps
ls -a
```

Utiliser l'URL HTTPS du fork. L'URL SSH (`git@github.com:...`) échoue avec `Permission denied (publickey)` parce que le VPS n'a pas de clé enregistrée sur GitHub. `ls -a` est nécessaire pour voir les fichiers cachés (`.env.example`, `.gitignore`, `.dockerignore`).

### Étape 4 : créer le fichier `.env`

```bash
cp .env.example .env
nano .env
chmod 600 .env
```

Variables à remplacer par des valeurs fortes et uniques :

| Variable | Rôle | Génération conseillée |
|---|---|---|
| `JWT_SECRET` | Clé de signature des jetons (32 caractères minimum) | `openssl rand -hex 32` |
| `DB_PASSWORD` | Mot de passe de PostgreSQL | `openssl rand -hex 16` |
| `SEED_ADMIN_PASSWORD` | Mot de passe de `admin@example.com` | `openssl rand -hex 16` |
| `SEED_USER_PASSWORD` | Mot de passe de `user@example.com` | `openssl rand -hex 16` |

- Utiliser des caractères alphanumériques évite les problèmes d'interprétation de `$`, `#` ou des guillemets par Docker Compose.
- `.env` n'est jamais commité (il est dans `.gitignore`). Les valeurs ne figurent pas dans ce runbook.
- `DB_PASSWORD` est fixé dans le volume `pgdata` au premier démarrage de PostgreSQL. Le modifier ensuite impose `docker compose down -v` (perte des données).

### Étape 5 : lancer les containers

```bash
docker compose up -d --build
docker compose ps
docker compose logs api
```

Résultat obtenu :

- 4 containers démarrés : `db` (healthy), `api`, `adminer`, `nginx`.
- Ports publiés : `127.0.0.1:7700->80` (nginx) et `127.0.0.1:8080->8080` (adminer).
- Logs de l'API : `Seed : utilisateur admin@example.com créé`, `Seed : utilisateur user@example.com créé`, `Seed terminé`, `Connecté à PostgreSQL (migrations à jour)`, `API démarrée sur http://localhost:3000`.

L'avertissement `Docker Compose is configured to build using Bake, but buildx isn't installed` est sans conséquence ici : le build a réussi.

Commande à lancer depuis le dossier qui contient `docker-compose.yml` et `.env`, sinon : `no configuration file provided: not found`.

### Étape 6 : tester depuis le serveur

```bash
curl -i http://127.0.0.1:7700/auth
curl -s http://127.0.0.1:7700/categories
```

Résultat obtenu : `HTTP/1.1 200 OK` avec `{"message":"Health check successful"}`, puis la liste des 4 catégories du seed.

### Étape 7 : installer et brancher le Nginx de l'hôte

Le Nginx de l'hôte n'était pas installé sur cette VM (`nginx: command not found`, et `/etc/nginx` absent). Installation :

```bash
sudo apt install -y nginx
nginx -v
systemctl status nginx --no-pager
```

Avec la configuration par défaut, `curl -i http://127.0.0.1/categories` renvoie `404 Not Found` : Nginx sert une page statique et ne transmet rien à l'application.

Sauvegarde puis modification :

```bash
sudo cp /etc/nginx/sites-available/default /etc/nginx/sites-available/default.bak
sudo nano /etc/nginx/sites-available/default
```

Bloc de proxy (conforme au sujet), placé dans le bloc `server` qui écoute sur le port 80, en remplacement de l'ancien `location /` :

```nginx
location / {
    proxy_pass http://127.0.0.1:7700;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
}
```

Validation :

```bash
sudo nginx -t && sudo systemctl reload nginx
curl -i http://127.0.0.1/categories
```

Résultat obtenu : `nginx: configuration file ... test is successful`, puis `HTTP/1.1 200 OK` avec la liste des catégories. La chaîne Nginx hôte, Nginx container, API, base fonctionne.

`nginx -t` valide la syntaxe sans rien casser, et le reload ne s'exécute que si le test passe.

### Étape 8 : vérifier depuis le poste local (tunnel SSH)

Sur le Mac, laisser ce terminal ouvert :

```bash
ssh -L 8081:127.0.0.1:80 -L 8080:127.0.0.1:8080 briefCiCd
```

- `http://localhost:8081/categories` dans le navigateur : traverse le Nginx de l'hôte.
- Postman : `baseUrl` = `http://localhost:8081`. Se connecter avec `POST /auth/login` (compte `admin@example.com` et `SEED_ADMIN_PASSWORD` du `.env`), puis `GET /books` avec le jeton (`Authorization: Bearer <token>`). La collection `postman_books_api.collection.json` du dépôt regroupe ces requêtes.
- Adminer : `http://localhost:8080`, serveur `db`, utilisateur `postgres`, mot de passe `DB_PASSWORD`, base `app`. Tables à examiner : `users`, `categories`, `books`, `migrations`. La colonne `password_hash` doit contenir un hash (argon2), jamais un mot de passe lisible.

Adminer donne un accès complet à la base : consulter sans modifier.

## 5. Retour arrière

- Config Nginx cassée : `sudo cp /etc/nginx/sites-available/default.bak /etc/nginx/sites-available/default && sudo nginx -t && sudo systemctl reload nginx`.
- Arrêter l'application en gardant les données : `docker compose down`.
- Repartir de zéro (supprime la base) : `docker compose down -v`, puis `docker compose up -d --build`.
- Désactiver le swap : `sudo swapoff /swapfile`, supprimer la ligne `/swapfile ...` de `/etc/fstab`, puis `sudo rm /swapfile`.

## 6. Dépannage

| Symptôme | Cause et piste |
|---|---|
| `docker: command not found` | Docker n'est pas installé : `sudo apt install -y docker.io` |
| `docker: unknown command: docker compose` | Plugin Compose absent : `sudo apt install -y docker-compose-v2` |
| `permission denied` sur la socket Docker | Utilisateur absent du groupe `docker`, ou session non rechargée : `usermod -aG docker $USER` puis reconnexion |
| `git clone` : `Permission denied (publickey)` | URL SSH utilisée : cloner avec l'URL HTTPS |
| `.env.example` introuvable avec `ls` | Fichier caché : `ls -a` |
| `no configuration file provided: not found` | Commande lancée hors du dossier du projet |
| `Killed` ou `exit code 137` pendant le build | Manque de mémoire : ajouter du swap (étape 2) |
| `nano /etc/nginx/sites-available/default` : dossier inexistant | Nginx non installé (étape 7) |
| `404 Not Found` sur `http://127.0.0.1/categories` | Config Nginx par défaut : ajouter le `location /` avec `proxy_pass` |
| `502 Bad Gateway` | Containers arrêtés : `docker compose ps`, puis `docker compose logs api` |
| L'API ne se connecte plus à la base après un changement de `DB_PASSWORD` | Mot de passe déjà fixé dans le volume `pgdata` : `docker compose down -v` |

## 7. Points ouverts

- HTTPS et nom de domaine : non réalisés. Aucun domaine n'est associé à la VM, et seul le port SSH est joignable de l'extérieur. Il faudrait un domaine, les ports 80 et 443 ouverts vers la VM, et un certificat (certbot) pour valider le critère `https://<domaine>/categories` de l'étape 4.7 du sujet. À voir avec le formateur.
- Secrets du `.env` : lors de la rédaction, le contenu du `.env` a été affiché dans le terminal puis collé hors du serveur. Plusieurs valeurs sont faibles ou dérivées (le `JWT_SECRET` n'est pas une sortie de `openssl rand -hex 32`, le mot de passe admin est très court, le mot de passe utilisateur est resté celui de l'exemple). À régénérer avant tout usage réel : modifier `.env`, puis `docker compose down -v` et `docker compose up -d --build` (le seed ne change pas le mot de passe d'un compte déjà créé).
- Droits du `.env` : le fichier créé par `cp` est lisible par les autres utilisateurs du système. Appliquer `chmod 600 .env`.
- Connexion Postman en tant qu'admin et `GET /books` avec jeton : à consigner une fois exécutés (le `curl` sur `/categories` et la connexion à Adminer sont les seuls tests confirmés ici).
- Redémarrage de la VM : le serveur affiche `System restart required` et un noyau en attente (en cours : 6.8.0-147, attendu : 6.8.0-155). À planifier.
- Pare-feu `ufw` : non configuré dans cet atelier. Docker contourne souvent `ufw` pour les ports qu'il publie : c'est une raison de plus de publier sur `127.0.0.1`.
- `docker-buildx` n'est pas installé (avertissement au build). Optionnel.

## 8. Maintenance

- Voir l'état : `docker compose ps`. Voir les logs : `docker compose logs -f api`.
- Mettre à jour le code : `git pull`, puis `docker compose up -d --build`.
- Redémarrer un service : `docker compose restart api`.
- Mises à jour système : `sudo apt update && sudo apt upgrade`.
- Sauvegarder la base : `docker compose exec db pg_dump -U postgres app > backup.sql`.
- Ne jamais commiter `.env`, ni coller son contenu dans un outil externe.

## 9. Réponses aux questions de compréhension

### 1. Pourquoi le port 7700 est-il publié sur 127.0.0.1 et pas sur 0.0.0.0 ? Qu'est-ce qui changerait ?

`127.0.0.1:7700:80` publie le port uniquement sur l'interface locale du VPS : seuls les processus de la machine peuvent l'atteindre, comme le Nginx de l'hôte. Avec `0.0.0.0`, n'importe qui pourrait joindre `IP:7700` depuis Internet et contourner le Nginx de l'hôte (HTTPS, règles de filtrage), avec un trafic en clair. Docker écrit lui-même ses règles de pare-feu et contourne souvent `ufw` : fermer le port avec `ufw` ne protège donc pas toujours un port publié sur `0.0.0.0`. La même logique s'applique à Adminer (`127.0.0.1:8080`), accessible seulement par tunnel SSH.

### 2. Où sont stockées les données de PostgreSQL ? Que se passe-t-il avec `docker compose down -v` ?

Les données sont dans le volume nommé `pgdata`, monté sur `/var/lib/postgresql/data` dans le container `db`. Docker gère ce volume sur le disque de l'hôte, hors du container. `docker compose down` supprime les containers et le réseau mais conserve le volume : les données survivent. `docker compose down -v` supprime aussi le volume : toute la base est perdue (utilisateurs, livres, catégories). Au prochain `up`, PostgreSQL repart de zéro, les migrations sont rejouées, le seed recrée les données initiales et le mot de passe de la base est relu depuis `.env`.

### 3. Que se passe-t-il si on redémarre `api` ? Le seed recrée-t-il les utilisateurs ?

Le seed est relancé au démarrage mais ne recrée rien : il est idempotent. Pour chaque utilisateur, `users.existsBy({ email })` est testé et, s'il existe, le code passe au suivant (`continue`). Il en va de même pour les catégories et les livres. Les logs n'affichent donc pas `Seed : utilisateur ... créé` au second démarrage. Conséquence : changer `SEED_ADMIN_PASSWORD` dans `.env` après le premier lancement ne modifie pas le mot de passe du compte admin existant.

### 4. Pourquoi les migrations plutôt que `synchronize: true` en production ?

`synchronize: true` aligne la base sur les entités à chaque démarrage, automatiquement. Un renommage ou une suppression de champ peut supprimer une colonne et ses données, sans validation ni retour arrière. Les migrations sont des scripts versionnés dans Git : relisibles avant exécution, rejouables, identiques sur tous les environnements, et TypeORM note celles déjà appliquées dans la table `migrations`. Le projet est configuré ainsi (`synchronize: false`, `migrationsRun: true` dans `src/data-source.ts`).

### 5. Pourquoi `.env` n'est-il pas dans Git ? Comment l'application le reçoit-elle ?

Le `.env` contient des secrets (`JWT_SECRET`, `DB_PASSWORD`, mots de passe du seed). Dans Git, ils resteraient dans l'historique même après suppression et seraient visibles par quiconque lit le repo, surtout s'il est public comme un fork. Avec le `JWT_SECRET`, un attaquant pourrait forger des jetons admin. On versionne seulement `.env.example`, un modèle sans vraies valeurs, et chaque environnement a son propre `.env`.

Docker Compose lit `.env` dans le dossier du projet et remplace les `${...}` de `docker-compose.yml`. Ces valeurs sont passées au container `api` comme variables d'environnement (clé `environment:`), et le code les lit via `process.env` (`src/config.ts`). La syntaxe `${VAR:?message}` fait échouer le démarrage si une variable est absente.

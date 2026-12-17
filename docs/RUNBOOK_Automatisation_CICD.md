# Runbook : automatisation du déploiement (script bash et GitHub Actions)

Atelier "Déployer, automatiser et attaquer une API", partie 2 (CI/CD avec un script bash et une GitHub Action). Rédigé le 16/12/2026. Fait suite à `RUNBOOK_Deploiement_Manuel.md`.

## 1. Contexte

| Élément | Valeur |
|---|---|
| Serveur | VM `vm-29`, Ubuntu 24.04 (accès : voir `RUNBOOK_Connexion.md`) |
| Repo | Fork `Theophile-Picolet/Based-repo-for-deploiement-on-vps` |
| Dossier sur le VPS | `/home/ubuntu/apps/Based-repo-for-deploiement-on-vps` |
| Script | `deploy.sh` à la racine du repo |
| Workflow | `.github/workflows/deploy.yml` |
| Action SSH | `appleboy/ssh-action` v1.2.5, figée par le commit `0ff4204d59e8e51228ff73bce53f80d53301dee2` |
| Branche de travail | `dev`, fusionnée dans `main` par Pull Request |

Chaîne de déploiement :

```
git push (main) --> GitHub Actions --SSH (port 2229)--> VPS : bash deploy.sh --> docker compose
```

Contrainte de l'environnement : seul le port SSH est joignable depuis l'extérieur et aucun domaine n'est disponible. L'API n'est consultable que par tunnel SSH, et le contrôle de santé du script se fait depuis le VPS lui-même (`127.0.0.1:7700`).

## 2. Prérequis

- Le déploiement manuel fonctionne (voir `RUNBOOK_Deploiement_Manuel.md`).
- Un fork sur GitHub, avec les Actions activées (onglet Actions, bouton d'activation si GitHub le demande, et "Actions permissions" qui autorise les actions tierces).
- Le dépôt local pointe vers le fork : `origin` = `git@github.com:Theophile-Picolet/Based-repo-for-deploiement-on-vps.git`.
- Sur le VPS, le clone du fork utilise l'URL HTTPS (fork public, aucun identifiant nécessaire).

## 3. Procédure

### Étape 1 : récupérer la branche `dev` du fork en local

Le premier dossier local pointait vers le repo d'origine (`Materiel-apprentissage/...`) et ne contenait que `main`. Un nouveau clone du fork, directement sur `dev`, évite de modifier les remotes :

```bash
cd ~/Documents/Dev/Git/BriefCiCd
git clone -b dev git@github.com:Theophile-Picolet/Based-repo-for-deploiement-on-vps.git Based-repo-fork
```

Le `.env` n'est pas versionné : il n'existe pas dans ce clone et n'y est pas nécessaire pour la suite.

### Étape 2 : écrire `deploy.sh`

Le script automatise 4.2 à 4.5 du déploiement manuel. Correspondance avec le cahier des charges :

| Exigence | Réalisation dans `deploy.sh` |
|---|---|
| S'arrêter à la première erreur | `set -euo pipefail` (`-e` arrêt sur erreur, `-u` variable non définie = erreur, `pipefail` un pipeline échoue si une de ses commandes échoue) |
| Fonctionner depuis n'importe quel dossier | `cd "$(dirname "${BASH_SOURCE[0]}")"` |
| Échouer clairement si `.env` est absent | Test `[ -f .env ]`, message d'erreur sur la sortie d'erreur, code 1 |
| Mettre à jour depuis `main` sans rien écraser | Refus si la branche courante n'est pas `main` ou s'il y a des modifications locales suivies par Git ; puis `git pull --ff-only origin main` |
| Ne pas arrêter les autres containers | `docker compose up -d --build`, sans `down` ni arrêt global |
| Prendre en compte `default.conf` | `docker compose up -d --force-recreate --no-deps nginx` |
| Vérifier que l'application répond | Boucle de 30 essais (2 s d'écart) sur `http://127.0.0.1:7700/auth`, puis `docker compose ps` et `docker compose logs --tail=50 api nginx` et code 1 si échec |
| Nettoyer sans toucher aux volumes | `docker image prune -f` (jamais `--volumes`) |

Deux choix à retenir :

- Tout le script est dans une fonction `main()` appelée à la dernière ligne, suivie de `exit`. Bash lit un script au fur et à mesure : si `git pull` modifie `deploy.sh` pendant son exécution, la fonction est déjà entièrement chargée.
- Le container `nginx` est recréé à chaque déploiement, pour deux raisons : `default.conf` est monté en volume et le container ne voit pas le nouveau fichier après un `git pull`, et l'adresse interne de l'API change quand elle est recréée. Coût : une coupure de moins d'une seconde. L'hypothèse sur l'adresse interne n'a pas été vérifiée dans `default.conf`.

### Étape 3 : committer et fusionner dans `main`

Messages au format Conventional Commits :

```bash
git add deploy.sh
git commit -m "feat(deploy): ajout du script de déploiement automatisé"
git push origin dev
```

Fusion de `dev` dans `main` par Pull Request sur le fork. Le bit exécutable posé en local (`chmod +x deploy.sh`) est conservé par Git.

### Étape 4 : tester le script à la main sur le VPS

```bash
ssh briefCiCd
cd ~/apps/Based-repo-for-deploiement-on-vps
git pull
chmod +x deploy.sh
bash deploy.sh
bash deploy.sh
```

Les deux exécutions doivent donner le même résultat (le second build est plus rapide grâce au cache Docker) et la base de données reste intacte, puisque le script ne supprime aucun volume. Chaque exécution se termine par `Déploiement terminé`.

`chmod` change les droits d'un fichier ; `+x` ajoute le droit d'exécution, ce qui permet de lancer `./deploy.sh` sans passer par `bash`.

### Étape 5 : créer la clé SSH de la CI

Sur le poste local, dans `~/.ssh` (jamais dans un dépôt) :

```bash
ssh-keygen -t ed25519 -C "briefCiCd-ci" -f ~/.ssh/briefCiCd_ci -N ""
```

- `-N ""` : pas de passphrase, car une CI ne peut pas la saisir.
- `-f` : nom dédié pour ne pas écraser les autres clés.

Installation de la clé **publique** sur le VPS, à la fin de `~/.ssh/authorized_keys` (avec `>>`, jamais `>`, pour ne pas écraser la clé d'accès existante) :

```bash
echo 'ssh-ed25519 AAAA... briefCiCd-ci' >> ~/.ssh/authorized_keys
```

Test de la clé seule (le `-o IdentitiesOnly=yes` évite que SSH essaie une autre clé) :

```bash
ssh -i ~/.ssh/briefCiCd_ci -o IdentitiesOnly=yes -p 2229 ubuntu@<ip-du-vps> 'echo ok'
```

Pourquoi une clé dédiée plutôt que la clé d'accès personnelle : la clé privée est copiée dans les secrets GitHub, donc si elle fuit on la révoque sans perdre son propre accès ; l'empreinte dans `/var/log/auth.log` permet de distinguer la CI d'une connexion personnelle ; la clé de la CI peut être restreinte ou renouvelée indépendamment.

Principe général : la clé privée reste chez celui qui se connecte (ici GitHub, via le secret), la clé publique est chez celui qui reçoit (le VPS). Le poste local sert seulement à fabriquer la paire. Une fois le secret enregistré, la copie privée locale peut être supprimée.

### Étape 6 : créer les secrets GitHub

Fork, Settings, Secrets and variables, Actions, "New repository secret" :

| Secret | Contenu |
|---|---|
| `SSH_HOST` | adresse publique du VPS (voir `RUNBOOK_Connexion.md`) |
| `SSH_PORT` | `2229` |
| `SSH_USER` | `ubuntu` |
| `SSH_PRIVATE_KEY` | contenu complet de `~/.ssh/briefCiCd_ci`, lignes `BEGIN` et `END` incluses |
| `SSH_KNOWN_HOSTS` | une ligne obtenue avec `ssh-keyscan -p 2229 -t <type> <ip>`, de la forme `[ip]:2229 <type> AAAA...` |
| `APP_DIR` | `/home/ubuntu/apps/Based-repo-for-deploiement-on-vps` |

- Un secret n'est plus consultable après sa création, seulement remplaçable.
- Avec un port SSH non standard, `known_hosts` utilise la forme `[ip]:port`.
- L'authenticité de la ligne `known_hosts` se vérifie en comparant deux empreintes : `ssh-keyscan -p 2229 -t <type> <ip> | ssh-keygen -lf -` sur le poste local et `ssh-keygen -lf /etc/ssh/ssh_host_<type>_key.pub` sur le VPS.

### Étape 7 : écrire le workflow

`.github/workflows/deploy.yml` (le nom du dossier doit être exact). Correspondance avec le cahier des charges :

| Exigence | Réalisation |
|---|---|
| Push sur `main` et exécution manuelle | `on: push: branches: [main]` et `workflow_dispatch` |
| Action SSH à version figée | `appleboy/ssh-action@0ff4204d...` (commit SHA de la v1.2.5) |
| Charger la clé et les hôtes connus | Étape "Configurer SSH" : écrit `SSH_KNOWN_HOSTS` dans `~/.ssh/known_hosts` et calcule l'empreinte SHA256 ; l'action reçoit la clé privée et cette empreinte (`fingerprint`) |
| Connexion avec ip, user, clé, port | Paramètres `host`, `port`, `username`, `key` à partir des secrets |
| Lancer `deploy.sh` dans le bon dossier | Script distant : `set -euo pipefail`, `cd "<APP_DIR>"`, `bash deploy.sh` |
| Job rouge si le script échoue | Le code de sortie de `deploy.sh` est celui de l'action |
| Pas de déploiements parallèles | `concurrency: group: deploy-production`, `cancel-in-progress: false` |

Précisions :

- `appleboy/ssh-action` n'a pas d'option pour lire un fichier `known_hosts` : elle ne propose que `fingerprint`. L'empreinte est donc calculée à partir du secret.
- `permissions: {}` : le job ne lit pas le code du repo, il se connecte seulement au VPS.
- `cancel-in-progress: false` : un déploiement en cours n'est jamais interrompu ; GitHub garde au plus un run en attente derrière lui.
- Pourquoi figer la version et non `@master` : une branche ou un tag peut être déplacé. Si le dépôt de l'action est compromis, un workflow en `@master` exécuterait du code non relu, avec accès à la clé SSH et au serveur. Un commit SHA est immuable. Le numéro de version a été relevé sur l'API GitHub (dernière release publiée), pas déduit de mémoire.

Commit :

```bash
git add .github/workflows/deploy.yml
git commit -m "ci(github): ajout du workflow de déploiement sur push main"
git push origin dev
```

Le workflow n'est reconnu qu'une fois présent sur `main` (fusion de `dev` dans `main`). Cette fusion est elle-même un push sur `main`, donc le premier déploiement automatique démarre aussitôt.

## 4. Validation (5.4 du sujet)

### Validation 1 : une modification visible

- Ajout de livres dans `BOOKS` de `src/seed.ts` (commit `feat(seed): ajout des livres Neuromancien et Le Meilleur des mondes`), fusion dans `main`.
- Suivi du run dans l'onglet Actions : vert.
- Vérification par tunnel SSH avec Postman (`Login admin`, puis `GET /books`) : les nouveaux livres sont présents.

Le seed est idempotent (test `existsBy` sur le titre et l'auteur) : il ajoute les nouveaux livres sans créer de doublons.

Tunnel à lancer sur le poste local (pas sur le VPS), dans un terminal qui reste ouvert :

```bash
ssh -N -L 8081:127.0.0.1:80 briefCiCd
```

Dans Postman, `baseUrl` = `http://localhost:8081`.

### Validation 2 : casser volontairement le `Dockerfile`

- Faute introduite : `RUN npm ci` remplacé par `RUN npm cii`, commitée (`test(ci): casse volontairement le Dockerfile`) sur une branche de test, puis fusionnée dans `main`.
- Résultat attendu et constaté : le job passe au rouge (erreur du build Docker dans les logs) et l'ancienne version continue de répondre.
- Explication : `docker compose up -d --build` construit l'image avant de remplacer les containers ; en cas d'échec, `set -e` arrête le script et les anciens containers ne sont pas touchés.
- Remise en état : commit `test(ci): revert volontaire du Dockerfile`, puis nouveau run vert.

Limite à connaître : le `git pull` a lieu avant le build. Après un déploiement en échec, le dossier du VPS contient déjà le code cassé alors que les containers en marche sont ceux de l'ancienne version. Corriger par un nouveau commit sur `main` (`git revert`), jamais par une réécriture de l'historique.

## 5. Retour arrière

- Déploiement cassé sur `main` : `git revert <commit>` (ou `git revert -m 1 <commit>` pour un commit de merge), push sur `main`, le workflow redéploie.
- Relancer un déploiement sans nouveau commit : onglet Actions, workflow `Deploy`, "Run workflow" (ou "Re-run all jobs" sur un run existant).
- Retirer l'accès de la CI : supprimer la ligne `briefCiCd-ci` de `~/.ssh/authorized_keys` sur le VPS, puis supprimer le secret `SSH_PRIVATE_KEY`.
- Déployer à la main : sur le VPS, `cd` dans le dossier du projet puis `bash deploy.sh`.

## 6. Dépannage

| Symptôme | Cause et piste |
|---|---|
| `ssh: handshake failed: ssh: host key fingerprint mismatch` | L'empreinte calculée à partir de `SSH_KNOWN_HOSTS` n'est pas celle de la clé que le serveur présente à l'action. Un serveur a plusieurs clés d'hôte (ed25519, ecdsa, rsa) et le client de l'action peut en négocier une autre que celle enregistrée. Remplacer le secret par la ligne d'un autre type (`ssh-keyscan -p 2229 -t ecdsa <ip>`, sinon `rsa`). Cette erreur survient avant l'authentification : fail2ban ne bannit pas |
| `git push` sans effet, GitHub indique qu'il n'y a rien à fusionner | Le fichier modifié n'a pas été commité : un push n'envoie que des commits. Vérifier avec `git status` (fichier en ` M`), puis `git add`, `git commit`, `git push` |
| Pull Request sans différence ou mauvaise cible | Sur un fork, GitHub propose souvent le repo d'origine comme base. Choisir le fork et sa branche `main` |
| Le workflow ne se lance pas | Actions désactivées sur le fork, ou workflow absent de `main` |
| Le bouton "Run workflow" n'apparaît pas | `workflow_dispatch` n'est lu que depuis la branche par défaut |
| `deploy.sh` refuse de s'exécuter (modifications locales) | Un fichier suivi par Git est modifié sur le VPS. Le déploiement est volontairement annulé pour ne rien écraser |
| `/books` répond 401 dans le navigateur | La route demande un en-tête `Authorization: Bearer <token>` que la barre d'adresse n'envoie pas. Utiliser Postman ou `curl` |
| Postman : `Could not get response` ou connexion refusée | Tunnel SSH fermé. Le relancer (sur le poste local) |
| `Address already in use` au lancement du tunnel | Un ancien tunnel tourne encore sur ce port : le fermer ou changer le port local |
| Livre ajouté au seed absent de l'API | Vérifier dans l'ordre : le commit est sur `main` et sur le VPS (`grep` dans `src/seed.ts`), l'API a été recréée (`docker compose ps`), le livre est en base (`docker compose exec db psql -U postgres -d app -c "SELECT title FROM books;"`), le jeton Postman n'a pas expiré (1 h) |

## 7. Points ouverts

- Pas de HTTPS ni de domaine : l'API reste accessible uniquement par tunnel SSH.
- Le contrôle de santé ne teste que `/auth` (réponse de l'API). Il ne vérifie ni la base ni les routes protégées.
- La clé privée de la CI est sans passphrase et stockée dans les secrets GitHub : à renouveler régulièrement et à révoquer au moindre doute.
- La clé du type retenu pour `SSH_KNOWN_HOSTS` après l'erreur de fingerprint est à consigner ici une fois confirmée.
- Les secrets du `.env` signalés comme faibles dans `RUNBOOK_Deploiement_Manuel.md` restent à régénérer s'ils ne l'ont pas été.
- Étape suivante du sujet : rejouer des attaques Postman automatiquement dans la CI (Newman).

## 8. Maintenance

- Suivre un déploiement : onglet Actions du fork ; logs du script distant dans l'étape "Déployer sur le VPS".
- Voir l'état sur le serveur : `docker compose ps`, `docker compose logs -f api`.
- Mettre à jour la version de `appleboy/ssh-action` : relever la dernière release, remplacer le SHA (et le commentaire de version) dans `deploy.yml`, tester avec "Run workflow".
- Rotation de la clé de la CI : générer une nouvelle paire, ajouter la clé publique dans `authorized_keys`, remplacer `SSH_PRIVATE_KEY`, puis retirer l'ancienne ligne.
- Ne jamais commiter `.env` ni une clé privée, ni les coller dans un outil externe.

## 9. Réponses aux questions du sujet

### Que se passe-t-il si `deploy.sh` est modifié par le `git pull` qu'il exécute ?

Bash lit un script au fur et à mesure de son exécution. Si le fichier change en cours de route, bash peut continuer à lire à une position qui ne correspond plus au nouveau contenu : mélange d'ancien et de nouveau code, commandes tronquées ou exécutées de façon inattendue. La parade utilisée : tout le script est dans une fonction `main()` appelée à la dernière ligne, suivie de `exit`. La fonction est entièrement chargée en mémoire avant le `git pull`, donc le fichier modifié n'est plus relu. La nouvelle version du script ne s'applique qu'au déploiement suivant.

### Que se passe-t-il pour les données avec `docker compose down -v` à chaque déploiement ?

`-v` supprime les volumes déclarés, dont `pgdata` qui contient la base PostgreSQL. À chaque déploiement, tous les utilisateurs, livres et catégories seraient effacés, puis recréés par le seul seed, qui ne remet que les données initiales. C'est pourquoi `deploy.sh` n'utilise ni `down`, ni `down -v`, et que le nettoyage se limite à `docker image prune -f`.

### À quoi servent `chmod` et `+x` ?

`chmod` (change mode) modifie les droits d'un fichier. `+x` ajoute le droit d'exécution. Sans lui, `./deploy.sh` est refusé (`Permission denied`) ; `bash deploy.sh` fonctionne quand même, puisque bash lit simplement le fichier. Git mémorise le bit exécutable : posé avant le commit, il arrive tel quel sur le VPS avec `git pull`.

### Pourquoi figer la version de l'action (pas `@master`) ?

Une branche (`@master`) ou un tag peut être déplacé à tout moment par le propriétaire du dépôt de l'action, ou par un attaquant qui le compromet. Le workflow exécuterait alors du code que personne n'a relu, avec accès à la clé SSH et au serveur de production (attaque sur la chaîne d'approvisionnement). Un commit SHA est immuable. Il garantit aussi des déploiements reproductibles : une mise à jour de l'action devient une décision, pas un effet de bord.

### Pourquoi `-u` et `pipefail` en plus de `-e` ?

- `-u` : une variable non définie (faute de frappe, secret absent) devient une erreur au lieu d'une chaîne vide. Avec une commande comme `rm -rf "$DIR/"`, une variable vide serait dangereuse.
- `pipefail` : dans `cmd1 | cmd2`, le code de retour est par défaut celui de la dernière commande seulement. Avec `pipefail`, l'échec de `cmd1` fait échouer le pipeline et `-e` arrête le script.

### Comment l'ancienne version reste-t-elle disponible si le build échoue ?

`docker compose up -d --build` construit d'abord la nouvelle image, puis remplace les containers. Si le build échoue, `set -e` arrête le script avant tout remplacement : les containers en cours continuent de servir l'ancienne version, et le job passe au rouge.

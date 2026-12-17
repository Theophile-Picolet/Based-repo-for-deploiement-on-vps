# API Books (Express + TypeORM + PostgreSQL)

API REST de gestion de livres, support de l'atelier **Déploiement, CI/CD et tests de pénétration**.
👉 Le sujet de l'atelier est dans [`ATELIER.md`](./ATELIER.md).

## Lancer en local

    cp .env.example .env        # puis adapte les valeurs
    docker compose up --build

Au démarrage, le container `api` joue les **migrations** puis le **seed** (idempotent), puis démarre l'API.
L'application est exposée sur http://localhost:7700 (via Nginx).

Les données sont conservées dans le volume `pgdata`. Pour repartir de zéro :

    docker compose down -v

## Comptes de test (créés par le seed)

| Email               | Rôle  | Mot de passe                |
| ------------------- | ----- | --------------------------- |
| `admin@example.com` | admin | `SEED_ADMIN_PASSWORD` du `.env` |
| `user@example.com`  | user  | `SEED_USER_PASSWORD` du `.env`  |

## Essayer

    # Connexion -> récupère un jeton JWT
    curl -s -X POST localhost:7700/auth/login -H "Content-Type: application/json" \
      -d '{"email":"user@example.com","password":"<SEED_USER_PASSWORD>"}'

    # Catégories : publiques
    curl -s localhost:7700/categories

    # Livres : jeton obligatoire
    curl -s localhost:7700/books -H "Authorization: Bearer <token>"

## Voir les données

    docker compose exec db psql -U postgres -d app -c "SELECT email, is_admin FROM users;"

Adminer est disponible sur http://localhost:8080 (serveur `db`, utilisateur `postgres`, base `app`).

## Travail réalisé dans l'atelier

L'atelier comporte trois parties. Chacune a son runbook, qui détaille la procédure, les validations, le dépannage et les réponses aux questions du sujet.

| Partie | Objectif | Runbook |
|---|---|---|
| Sécurisation du VPS | Accès SSH par clé, fail2ban | [`RUNBOOK_Connexion.md`](./docs/RUNBOOK_Connexion.md) |
| 1. Déploiement manuel | Déployer la stack Docker Compose sur un VPS | [`RUNBOOK_Deploiement_Manuel.md`](./docs/RUNBOOK_Deploiement_Manuel.md) |
| 2. Automatisation | `deploy.sh` et GitHub Actions à chaque push sur `main` | [`RUNBOOK_Automatisation_CICD.md`](./docs/RUNBOOK_Automatisation_CICD.md) |
| 3. Pentest en CI | Collection Postman exécutée par Newman à chaque PR | [`RUNBOOK_Pentest.md`](./docs/RUNBOOK_Pentest.md) |

### Architecture

Seul le port SSH du VPS est joignable depuis l'extérieur et aucun nom de domaine n'est disponible : l'API est consultée par un tunnel SSH. Deux Nginx se suivent. Celui de l'hôte relaie le trafic, celui du conteneur applique les règles de l'application (limite de débit sur `/auth`, taille maximale du corps, routes autorisées).

```
Mac --tunnel SSH (port 2229)--> VPS
    Nginx de l'hôte (80) --> 127.0.0.1:7700
    Nginx du conteneur (7700) --> api:3000 (réseau Docker interne) --> db:5432
```

La chaîne d'intégration continue :

```
push sur main                  --> GitHub Actions "Deploy"       --SSH--> VPS : bash deploy.sh
pull_request, push sur main    --> GitHub Actions "Pentest API"  : stack éphémère + Newman
```

### Partie 1 : déploiement manuel

Le déploiement manuel est décrit dans [`RUNBOOK_Deploiement_Manuel.md`](./docs/RUNBOOK_Deploiement_Manuel.md) : installation de Docker, ajout d'un swap de 4 Go, clone du fork, `.env`, `docker compose up -d --build`, Nginx de l'hôte, puis vérification de l'API et d'Adminer par tunnel SSH.

Vérification de l'API depuis le Mac, par le tunnel (`ssh -N -L 8081:127.0.0.1:80 <alias>`) :

![Catégories servies par l'API via le tunnel SSH](docs/captures/auto-02-categories-via-tunnel.png)

### Partie 2 : automatisation du déploiement

Un push sur `main` déclenche [`.github/workflows/deploy.yml`](./.github/workflows/deploy.yml), qui se connecte au VPS en SSH avec une clé dédiée et exécute [`deploy.sh`](./deploy.sh). Le script est idempotent : il refuse un arbre de travail modifié ou une autre branche que `main`, fait un `git pull --ff-only`, reconstruit avec `docker compose up -d --build` (sans jamais supprimer les volumes) et vérifie la santé de l'API avant de conclure. Le détail des choix (action figée par SHA, empreinte de la clé d'hôte, `concurrency`, secrets) est dans [`RUNBOOK_Automatisation_CICD.md`](./docs/RUNBOOK_Automatisation_CICD.md).

Un déploiement réussi :

![Run Deploy réussi](docs/captures/auto-01-deploy-run-vert.png)

Validation 1, une modification visible : deux livres ajoutés au seed sont apparus sur le VPS après la fusion de la PR, sans intervention manuelle.

![GET /books dans Postman après le déploiement](docs/captures/auto-03-postman-books-nouveau-livre.png)

Validation 2, une erreur volontaire : le `Dockerfile` a été cassé (`npm cii` au lieu de `npm ci`) dans une PR fusionnée sur `main`. Le déploiement échoue sans interrompre la version en ligne, car les anciens conteneurs restent actifs tant que le build n'a pas réussi.

![PR qui casse volontairement le Dockerfile](docs/captures/auto-04-pr4-dockerfile-casse.png)

![Log du job en échec : commande npm inconnue](docs/captures/auto-06-deploy-rouge-npm-cii.png)

Un `git revert` de la modification fait repasser le déploiement au vert :

![Déploiement 4 en échec, déploiement 5 (revert) en cours](docs/captures/auto-07-runs-deploy4-rouge.png)

### Partie 3 : tests de pénétration automatisés

La collection Postman [`postman/pentest.postman_collection.json`](./postman/pentest.postman_collection.json) attaque l'API en local ou sur un runner GitHub, jamais sur le VPS. Elle contient 62 requêtes organisées en six dossiers : préparation (logins, jetons), authentification, jetons JWT, contrôle d'accès (matrice anonyme / user / admin), validation des entrées, force brute. Chaque assertion décrit le comportement attendu : un test rouge signale une faille. L'environnement [`postman/pentest.postman_environment.json`](./postman/pentest.postman_environment.json) ne contient aucun mot de passe, ils sont passés à Newman avec `--env-var`.

Premier test dans Postman, au vert puis volontairement cassé (URL erronée, la route répond 404) :

![Script du premier test et réponse 200](docs/captures/pentest-01-postman-script-et-reponse.png)

![Test cassé volontairement : 404 et 0 test sur 2](docs/captures/pentest-02-postman-test-rouge-404.png)

![Résultats des tests au vert](docs/captures/pentest-03-postman-test-vert.png)

La même collection s'exécute en ligne de commande avec Newman. Le code de sortie (0 si tout passe) est ce qui fait réussir ou échouer le job de CI :

    npx newman run postman/pentest.postman_collection.json \
      -e postman/pentest.postman_environment.json \
      --env-var "adminPassword=<SEED_ADMIN_PASSWORD>" \
      --env-var "userPassword=<SEED_USER_PASSWORD>"

![Newman en local : 102 assertions, 0 échec](docs/captures/pentest-05-newman-local-vert.png)

Le workflow [`.github/workflows/pentest.yml`](./.github/workflows/pentest.yml) se déclenche sur chaque PR et sur chaque push vers `main`. Il génère un `.env` jetable (secrets aléatoires, masqués dans les logs), démarre la stack, attend l'API avec une boucle `curl`, lance Newman (version figée) puis publie un rapport JUnit et détruit la stack, même en cas d'échec. Exécution sur la PR n°6, avec la première version de la collection :

![Workflow Pentest API vert sur la PR](docs/captures/pentest-04-ci-pentest-vert-pr6.png)

Les scénarios, les codes attendus, les protections du code qui les justifient et la question « quelle erreur de code ferait échouer ce test ? » sont détaillés dans [`RUNBOOK_Pentest.md`](./docs/RUNBOOK_Pentest.md). Aucune faille n'a été détectée.

### Limites

- **Pas de HTTPS public** : seul le port SSH est exposé et aucun domaine n'est disponible. L'accès à l'API se fait par tunnel SSH.
- **Test rouge du pentest** : la procédure (retrait de `requireAdmin` sur une route, PR qui doit échouer) est décrite dans la section 4 de [`RUNBOOK_Pentest.md`](./docs/RUNBOOK_Pentest.md).
- Les points ouverts de chaque partie sont listés à la fin de son runbook.

#!/usr/bin/env bash
#
# deploy.sh : met à jour et relance l'application sur le VPS.
# Usage : bash deploy.sh   (depuis n'importe quel dossier)
#
# Étapes : vérifications, mise à jour du code (branche main), build et relance
# des containers du projet, contrôle de santé, nettoyage des images orphelines.
#
# -e : arrêt à la première commande en erreur
# -u : une variable non définie est une erreur
# -o pipefail : un pipeline échoue si l'une de ses commandes échoue
set -euo pipefail

# Tout le script est dans une fonction appelée à la toute fin. Bash lit un script
# au fur et à mesure : si "git pull" modifie ce fichier pendant son exécution,
# la fonction est déjà entièrement chargée en mémoire et rien ne se mélange.
main() {
  local branch="main"
  local health_url="http://127.0.0.1:7700/auth"
  local max_attempts=30

  log() { echo "[deploy $(date '+%H:%M:%S')] $*"; }
  fail() { echo "[deploy ERREUR] $*" >&2; exit 1; }

  # 1. Se placer dans le dossier du script, quel que soit le dossier d'appel.
  cd "$(dirname "${BASH_SOURCE[0]}")"
  log "Dossier du projet : $(pwd)"

  # 2. Le fichier .env est indispensable (secrets, non versionné).
  [ -f .env ] || fail ".env absent dans $(pwd). Copie .env.example vers .env et renseigne les valeurs."

  # 3. Mise à jour du code, sans écraser de travail local.
  [ "$(git rev-parse --abbrev-ref HEAD)" = "$branch" ] \
    || fail "La branche courante n'est pas '$branch'. Déploiement annulé."

  if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    git status --short --untracked-files=no >&2
    fail "Des modifications locales non commitées existent. Déploiement annulé pour ne rien écraser."
  fi

  log "Mise à jour depuis origin/$branch"
  # --ff-only : refuse la mise à jour si l'historique local a divergé (pas de merge implicite).
  git pull --ff-only origin "$branch"

  # 4. Build puis relance des seuls containers de ce projet. Si le build échoue,
  # le script s'arrête ici et les anciens containers continuent de tourner.
  log "Build et lancement des containers"
  docker compose up -d --build

  # 5. default.conf est monté en volume : après un git pull le fichier est remplacé
  # et le container nginx garde l'ancienne version. On le recrée, ce qui lui fait
  # aussi relire l'adresse du container api (qui change quand l'api est recréée).
  log "Recréation du container nginx"
  docker compose up -d --force-recreate --no-deps nginx

  # 6. Vérifier que l'application répond, sinon afficher les logs et échouer.
  log "Vérification de $health_url"
  local attempt
  for attempt in $(seq 1 "$max_attempts"); do
    # Dans un "if", un échec de curl ne déclenche pas set -e.
    if curl -fsS -o /dev/null "$health_url"; then
      log "L'application répond (essai $attempt/$max_attempts)"
      break
    fi
    if [ "$attempt" -eq "$max_attempts" ]; then
      docker compose ps >&2
      docker compose logs --tail=50 api nginx >&2
      fail "L'application ne répond pas après $max_attempts essais."
    fi
    sleep 2
  done

  # 7. Nettoyage : seulement les images orphelines. Pas de --volumes : la base est conservée.
  log "Nettoyage des images orphelines"
  docker image prune -f

  log "Déploiement terminé"
}

main "$@"
exit

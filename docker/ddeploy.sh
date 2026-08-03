#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
#  Sebyone S.r.l. — https://sebyone.it
#  Docker parametric deploy tool
# -----------------------------------------------------------------------------
#  File     : ddeploy.sh
#  Version  : 1.0.0
#  Author   : Paolo Lo Giacco <p.logacco@sebyone.it>
#  License  : proprietary — © 2026 Sebyone S.r.l. All rights reserved.
# -----------------------------------------------------------------------------
#  Parametric deploy script — pulls a project and (re)builds/runs it via Docker
#  Compose. È la controparte "container" di deploy.sh (bare-metal): stessa
#  architettura, ma la configurazione per-progetto sta in un file `.ddep`.
#
#      ./ddeploy.sh <project> [--no-build] [--no-git]
#
#  Carica la configurazione da  <script-dir>/conf/<project>.ddep  (un file bash
#  che viene `source`d, definisce COMPOSE_FILE, SERVICE, ENV_FILE, … — vedi
#  conf/example.ddep). Un solo script, molti progetti.
# =============================================================================

DDEPLOY_VERSION="1.0.0"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_DIR="${DDEPLOY_CONF_DIR:-$SCRIPT_DIR/conf}"

log()  { echo "[$(date +'%F %T')] $*"; }
err()  { echo "[$(date +'%F %T')] ERROR: $*" >&2; }
die()  { err "$*"; exit 1; }

# Un elemento di POST_UP può portare un tag "db:" che lo marca come comando che
# tocca il database (migrazioni, seed). pu_is_db / pu_cmd separano i due, così
# --no-db salta esattamente quelli.
pu_is_db() { [[ "$1" =~ ^[[:space:]]*db:[[:space:]]* ]]; }
pu_cmd()   { local c="$1"; c="${c#"${c%%[![:space:]]*}"}"; echo "${c#db:}" | sed 's/^[[:space:]]*//'; }

# ── Argument parsing ──────────────────────────────────────────────────────────
usage() {
  echo "Usage: $0 <project> [--no-build] [--no-git] [--no-db]" >&2
  echo "  loads config from: $CONF_DIR/<project>.ddep" >&2
  echo "  --no-build  riavvia i container senza ricostruire l'immagine" >&2
  echo "  --no-git    non fa git pull: usa il codice già presente in locale" >&2
  echo "  --no-db     salta i comandi POST_UP marcati 'db:' (es. migrazioni)" >&2
  if compgen -G "$CONF_DIR/*.ddep" >/dev/null 2>&1; then
    echo "  available projects:" >&2
    for f in "$CONF_DIR"/*.ddep; do echo "    - $(basename "${f%.ddep}")" >&2; done
  fi
}

PROJECT=""
SKIP_BUILD="no"
SKIP_GIT="no"
SKIP_DB="no"
for arg in "$@"; do
  case "$arg" in
    -v|--version) echo "ddeploy.sh v$DDEPLOY_VERSION — Sebyone S.r.l."; exit 0 ;;
    -h|--help)    usage; exit 0 ;;
    --no-build)   SKIP_BUILD="yes" ;;
    --no-git)     SKIP_GIT="yes" ;;
    --no-db)      SKIP_DB="yes" ;;
    -*)           die "unknown option: $arg" ;;
    *)
      [[ -n "$PROJECT" ]] && die "unexpected extra argument: $arg (project already '$PROJECT')"
      PROJECT="$arg"
      ;;
  esac
done

if [[ -z "$PROJECT" ]]; then
  usage
  exit 2
fi

# Accetta un nome nudo o un percorso a un file .ddep.
if [[ "$PROJECT" == *.ddep && -f "$PROJECT" ]]; then
  CONF_FILE="$PROJECT"
else
  CONF_FILE="$CONF_DIR/${PROJECT%.ddep}.ddep"
fi
[[ -f "$CONF_FILE" ]] || die "config file not found: $CONF_FILE"

# ── Defaults (overridable by the .ddep) ───────────────────────────────────────
# Percorsi RELATIVI sono risolti rispetto a PROJECT_ROOT (default: la root del
# repo, 3 livelli sopra questo script: tools/devops/docker → root).
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"

# Repository (git pull opzionale). Se REPO_SSH_KEY è valorizzata, viene usata.
REPO_SSH_URL=""
REPO_SSH_KEY=""
BRANCH="main"
DO_GIT_PULL="yes"          # può essere spento dal .ddep o con --no-git

# Compose / servizio
COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"   # path al compose (assoluto o relativo a PROJECT_ROOT)
COMPOSE_PROJECT_NAME=""                          # -p di compose (default: nome dedotto)
SERVICE="app"                                    # servizio principale (per exec/health)
ENV_FILE=".env"                                  # env file, relativo a PROJECT_ROOT
DOCKER_NETWORK=""                                # rete esterna richiesta (creata se assente)

# Passi
DO_BUILD="yes"             # build dell'immagine (spento da --no-build)
BUILD_ARGS=""              # arg extra per 'compose build'
UP_FLAGS="-d"             # flag per 'compose up'
PRUNE_AFTER="no"           # 'docker image prune -f' a fine deploy

SITE_URL=""

# ── POST_UP: comandi eseguiti NEL container dopo 'up', in ordine ───────────────
# Ognuno è lanciato con `docker compose exec -T <SERVICE> <cmd>`. Prefissa con
# "db:" i comandi che toccano il database: --no-db li salta.
#     POST_UP=(
#       "db: php artisan migrate --force"
#       "php artisan config:cache"
#     )
POST_UP=()

# ── HEALTHCHECK: comandi di verifica dopo POST_UP ─────────────────────────────
# Lanciati con `docker compose exec -T <SERVICE> <cmd>`; un fallimento aborta.
#     HEALTHCHECK=( "php artisan about" )
HEALTHCHECK=()

# shellcheck source=/dev/null
log "Loading config: $CONF_FILE"
source "$CONF_FILE"

# --no-build / --no-git dalla CLI hanno la precedenza sui default/.ddep
[[ "$SKIP_BUILD" == "yes" ]] && DO_BUILD="no"
[[ "$SKIP_GIT"   == "yes" ]] && DO_GIT_PULL="no"

# ── Risoluzione percorsi relativi rispetto a PROJECT_ROOT ─────────────────────
resolve() { case "$1" in /*) echo "$1";; *) echo "$PROJECT_ROOT/$1";; esac; }
COMPOSE_FILE_ABS="$(resolve "$COMPOSE_FILE")"
ENV_FILE_ABS="$(resolve "$ENV_FILE")"

# ── Docker compose: rileva 'docker compose' (v2) o 'docker-compose' (v1) ──────
detect_compose() {
  if docker compose version >/dev/null 2>&1; then
    DC=(docker compose)
  elif command -v docker-compose >/dev/null 2>&1; then
    DC=(docker-compose)
  else
    die "Docker Compose non trovato: installa Docker (con il plugin compose) o docker-compose."
  fi
}

# ── Validazione config richiesta ──────────────────────────────────────────────
: "${SERVICE:?SERVICE must be set in $CONF_FILE}"
[[ -f "$COMPOSE_FILE_ABS" ]] || die "COMPOSE_FILE non trovato: $COMPOSE_FILE_ABS"

log "ddeploy.sh v$DDEPLOY_VERSION"
log "Project     : $PROJECT"
log "Project root: $PROJECT_ROOT"
log "Compose file: $COMPOSE_FILE_ABS"
log "Service     : $SERVICE   (env: $ENV_FILE_ABS)"
log "Build       : $DO_BUILD   Git pull: $DO_GIT_PULL"
log "POST_UP     : ${#POST_UP[@]} command(s)${SKIP_DB:+$( [[ $SKIP_DB == yes ]] && echo ' — DB commands skipped (--no-db)' )}"
log "Healthcheck : ${#HEALTHCHECK[@]} command(s)"

# ── Pre-flight ────────────────────────────────────────────────────────────────
command -v docker >/dev/null 2>&1 || die "docker non trovato sul PATH."
detect_compose
docker info >/dev/null 2>&1 || die "il daemon Docker non risponde (è avviato? l'utente ha i permessi?)."

# .env richiesto (compose lo legge come env_file)
if [[ ! -f "$ENV_FILE_ABS" ]]; then
  err "env file mancante: $ENV_FILE_ABS"
  die "Crealo (es. 'cp $SCRIPT_DIR/.env.production.example $ENV_FILE_ABS' e compila i segreti)."
fi

# Rete esterna: la creiamo se dichiarata e assente (idempotente).
if [[ -n "$DOCKER_NETWORK" ]]; then
  if docker network inspect "$DOCKER_NETWORK" >/dev/null 2>&1; then
    log "Rete esterna presente: $DOCKER_NETWORK"
  else
    log "Creo la rete esterna: $DOCKER_NETWORK"
    docker network create "$DOCKER_NETWORK" >/dev/null
  fi
fi

# Compose args comuni (project name + file + env)
COMPOSE_ARGS=(-f "$COMPOSE_FILE_ABS")
[[ -n "$COMPOSE_PROJECT_NAME" ]] && COMPOSE_ARGS+=(-p "$COMPOSE_PROJECT_NAME")
# env-file esplicito così 'up'/'build' vedono le stesse variabili anche fuori dalla dir del compose
COMPOSE_ARGS+=(--env-file "$ENV_FILE_ABS")

dc() { "${DC[@]}" "${COMPOSE_ARGS[@]}" "$@"; }

# ── Git pull (opzionale) ──────────────────────────────────────────────────────
if [[ "$DO_GIT_PULL" == "yes" ]]; then
  if [[ -d "$PROJECT_ROOT/.git" ]]; then
    log "Aggiorno il codice: git fetch + reset --hard origin/$BRANCH"
    if [[ -n "$REPO_SSH_KEY" ]]; then
      [[ -f "$REPO_SSH_KEY" ]] || die "SSH key non trovata: $REPO_SSH_KEY"
      export GIT_SSH_COMMAND="ssh -i '$REPO_SSH_KEY' -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
    fi
    [[ -n "$REPO_SSH_URL" ]] && git -C "$PROJECT_ROOT" remote set-url origin "$REPO_SSH_URL"
    git -C "$PROJECT_ROOT" fetch --prune origin
    git -C "$PROJECT_ROOT" checkout "$BRANCH"
    git -C "$PROJECT_ROOT" reset --hard "origin/$BRANCH"
    log "Checkout at commit $(git -C "$PROJECT_ROOT" rev-parse --short HEAD)"
  else
    err "DO_GIT_PULL=yes ma $PROJECT_ROOT non è un repo git — salto il pull."
  fi
fi

# ── Build ─────────────────────────────────────────────────────────────────────
if [[ "$DO_BUILD" == "yes" ]]; then
  log "Build dell'immagine"
  # shellcheck disable=SC2086
  dc build $BUILD_ARGS
else
  log "--no-build: salto la build dell'immagine"
fi

# ── Up ────────────────────────────────────────────────────────────────────────
log "Avvio dei container (up $UP_FLAGS)"
# shellcheck disable=SC2086
dc up $UP_FLAGS

# ── Post-up (comandi nel container) ───────────────────────────────────────────
if [[ "${#POST_UP[@]}" -gt 0 ]]; then
  [[ "$SKIP_DB" == "yes" ]] && log "--no-db: i comandi POST_UP marcati 'db:' saranno saltati"
  log "Esecuzione comandi post-up in '$SERVICE'"
  for entry in "${POST_UP[@]}"; do
    [[ -z "$entry" ]] && continue
    cmd="$(pu_cmd "$entry")"
    [[ -z "$cmd" ]] && continue
    if pu_is_db "$entry" && [[ "$SKIP_DB" == "yes" ]]; then
      log "  (skip, --no-db) $cmd"
      continue
    fi
    log "  \$ ($SERVICE) $cmd"
    if ! dc exec -T "$SERVICE" sh -lc "$cmd"; then
      die "comando post-up fallito: $cmd
  Fix: eseguilo a mano con 'dc exec $SERVICE sh -lc \"$cmd\"' per vedere l'errore,
  correggi, poi rilancia il deploy — oppure adegua POST_UP in $CONF_FILE."
    fi
  done
fi

# ── Healthcheck ───────────────────────────────────────────────────────────────
if [[ "${#HEALTHCHECK[@]}" -gt 0 ]]; then
  log "Healthcheck in '$SERVICE'"
  for entry in "${HEALTHCHECK[@]}"; do
    [[ -z "$entry" ]] && continue
    log "  \$ ($SERVICE) $entry"
    if ! dc exec -T "$SERVICE" sh -lc "$entry"; then
      die "healthcheck fallito: $entry
  Il container è su ma la verifica non passa. Guarda i log: 'dc logs $SERVICE'."
    fi
  done
fi

# ── Pulizia immagini orfane (opzionale) ───────────────────────────────────────
if [[ "$PRUNE_AFTER" == "yes" ]]; then
  log "Pulizia immagini orfane (docker image prune -f)"
  docker image prune -f >/dev/null || true
fi

log "=== Deploy Docker di '$PROJECT' completato ==="
[[ -n "$SITE_URL" ]] && log "Sito: $SITE_URL"

#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
#  Sebyone S.r.l. — https://sebyone.it
#  Parametric deploy tool for TEST / STAGING / LOCAL environments
#  — bare-metal (nginx/systemd) and Docker Compose
# -----------------------------------------------------------------------------
#  File     : deployer.sh
#  Version  : 3.6.2
#  Author   : Paolo Lo Giacco <p.logiacco@sebyone.it>
#  License  : proprietary — © 2026 Sebyone S.r.l. All rights reserved.
# -----------------------------------------------------------------------------
#  SCOPE — NOT FOR PRODUCTION.
#  This tool deploys a project straight from its GitHub development repository
#  (git clone / fetch + reset --hard on a branch) onto test, staging and local
#  environments. That is deliberately a development workflow: it publishes
#  whatever a branch currently holds, not a versioned, signed, reproducible
#  artifact.
#
#  Production is installed from RELEASE PACKAGES, not from a development repo:
#  a build produces a versioned artifact, that artifact is what gets tested,
#  approved and installed, and the same bytes go to every production host. Do
#  not point this tool at a production environment — a `git reset --hard` on a
#  moving branch gives no guarantee about what is being published.
# -----------------------------------------------------------------------------
#  One script, many projects, two runtimes. The configuration file decides which:
#
#      ./deployer.sh <project>            deploy
#      ./deployer.sh <project> --rollback go back to the previous deploy
#      ./deployer.sh --update             fetch the latest deployer.sh
#
#  The config is a bash file `source`d from  <script-dir>/.deps/<project>.<ext> :
#
#      .deps/<project>.dep    MODE=bare   — app on the server (nginx + PHP-FPM /
#                                           systemd), provisioned in TARGET_PATH
#      .deps/<project>.ddep   MODE=docker — app in containers (Docker Compose)
#
#  The extension picks the mode; a `.dep` may also set MODE explicitly. Steps
#  common to both modes (config loading, git checkout, rollback state, POST_*,
#  verification, --update) are shared — only the runtime-specific steps branch.
#  See .deps/example.dep and .deps/example.ddep.  (.deps is a dotted directory:
#  it is hidden from a plain `ls` — use `ls -a`.)
# =============================================================================

DEPLOYER_VERSION="3.6.2"

# Canonical source of the tool: --update fetches this file and replaces itself.
# The path carries the target platform (linux/debian): the tool is built and
# tested for Debian, and a future port lives beside it, not on top of it.
# DEPLOYER_UPDATE_URL overrides it — needed when the private repo is reachable
# only through a URL carrying a token.
DEPLOYER_UPDATE_URL="${DEPLOYER_UPDATE_URL:-https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh}"

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
CONF_DIR="${DEPLOYER_CONF_DIR:-$SCRIPT_DIR/.deps}"
# Rollback bookkeeping: one small file per project, written before the first
# change and read by --rollback. Kept next to the tool so it survives a
# `reset --hard` inside the project tree.
STATE_DIR="${DEPLOYER_STATE_DIR:-$SCRIPT_DIR/.state}"

log()  { echo "[$(date +'%F %T')] $*"; }
err()  { echo "[$(date +'%F %T')] ERROR: $*" >&2; }
die()  { err "$*"; exit 1; }

# A POST_INSTALL/POST_UP entry may carry a leading "db:" tag marking it as a
# command that touches the database (migration, seed, …), optionally with a
# LABEL that puts it in a named set:
#
#     "db: php artisan migrate"          -> set "default"
#     "db:seed php artisan db:seed"      -> set "seed"
#
# so a run can ask for one set instead of all of them. A label is letters,
# digits, '_' and '-': the first ':' after "db" opens it, the first space closes
# it. Without a label the entry belongs to "default", which is what every
# existing config does — nothing has to be rewritten.
cmd_is_db() { cmd_db_label "$1" >/dev/null; }

# The set an entry belongs to; fails when the entry is not a db: command.
cmd_db_label() {
  local c="${1#"${1%%[![:space:]]*}"}"
  [[ "$c" =~ ^db:([A-Za-z0-9_-]+)[[:space:]] ]] && { echo "${BASH_REMATCH[1]}"; return 0; }
  [[ "$c" =~ ^db:[[:space:]] ]] && { echo "default"; return 0; }
  return 1
}

# The command itself, with the whole tag removed.
cmd_strip() {
  local c="${1#"${1%%[![:space:]]*}"}"
  if [[ "$c" =~ ^db:[A-Za-z0-9_-]+[[:space:]] ]]; then
    c="${c#db:}"; c="${c#*[[:space:]]}"
  else
    c="${c#db:}"
  fi
  echo "$c" | sed 's/^[[:space:]]*//'
}

# One-line description of what --no-db / --db:<label> do to this run.
# $@ = the entries being summarised, so the note stays silent when a config has
# no db: command at all.
db_selection_note() {
  if [[ "$SKIP_DB" == "yes" ]]; then echo " — DB commands skipped (--no-db)"; return 0; fi
  if [[ ${#DB_ONLY[@]} -gt 0 ]]; then echo " — only DB set(s): ${DB_ONLY[*]}"; return 0; fi
  # Mention the opt-in rule only if a labelled set actually exists here.
  local entry lbl
  for entry in "$@"; do
    [[ -z "$entry" ]] && continue
    lbl="$(cmd_db_label "$entry")" || continue
    if [[ "$lbl" != "default" ]]; then
      echo " — DB set 'default' only (labelled sets are opt-in: --db:<label>)"
      return 0
    fi
  done
  return 0
}

# --list-db: which db: sets a project declares, and what is in them. Answers
# "what can I pass to --db:?" without opening the config and reading tags by eye.
# ── --new: write a first configuration, asking for what it cannot guess ───────
# Interactive on purpose: this runs once per project, by a person, and the
# prompts are where the defaults get explained. It never overwrites an existing
# config — losing a working one to a typo'd project name is not worth the
# convenience.
# Reads from stdin, not /dev/tty: that keeps it usable interactively AND when
# the answers are piped in, which is how it gets tested and scripted.
ask() {   # $1 = prompt, $2 = default (may be empty), echoes the answer
  local prompt="$1" def="${2:-}" reply=""
  if [[ -n "$def" ]]; then
    printf '  %s [%s]: ' "$prompt" "$def" >&2
  else
    printf '  %s: ' "$prompt" >&2
  fi
  read -r reply || true
  echo >&2
  echo "${reply:-$def}"
}

new_config() {

  local name mode ext target repo key branch stack owner user group conf
  echo "deployer.sh v$DEPLOYER_VERSION — new project configuration"
  echo "  Answer the prompts; [value] is the default, Enter accepts it."
  echo

  name="${PROJECT:-}"
  [[ -n "$name" ]] || name="$(ask 'Project name (base name of the config file)')"
  [[ -n "$name" ]] || die "a project name is required"
  [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid project name '$name' — use letters, digits, '.', '_' or '-'"

  mode="$(ask 'Mode: bare (nginx/systemd) or docker (compose)' 'bare')"
  case "$mode" in
    bare)   ext="dep" ;;
    docker) ext="ddep" ;;
    *) die "invalid mode '$mode' — use 'bare' or 'docker'" ;;
  esac

  conf="$CONF_DIR/$name.$ext"
  [[ -e "$conf" ]] && die "$conf already exists — refusing to overwrite.
  Fix: edit it, remove it first, or choose another project name."

  repo="$(ask 'Git repository (SSH URL)' 'git@github.com:sebyone/'"$name"'.git')"
  [[ -n "$repo" ]] || die "REPO_SSH_URL is required"
  branch="$(ask 'Branch to publish' 'main')"
  key="$(ask 'SSH deploy key (empty = use the default agent/key)' '')"
  [[ -n "$key" && ! -f "$key" ]] && err "note: $key does not exist yet — create it before deploying"

  if [[ "$mode" == "bare" ]]; then
    target="$(ask 'TARGET_PATH (absolute path to deploy into)' "/opt/www/$name")"
    [[ "$target" == /* ]] || die "TARGET_PATH must be absolute (got '$target')"
    stack="$(ask 'STACK (php-laravel php-nginx static-nginx node-spring-nginx python-nginx none)' 'php-nginx')"
    case "$stack" in
      php-laravel|php-nginx|static-nginx|node-spring-nginx|python-nginx|none) ;;
      *) die "unknown STACK '$stack' — see --help for the supported profiles" ;;
    esac
    owner="$(ask 'Owner of the writable dirs, user:group' 'www-data:www-data')"
    user="${owner%%:*}"; group="${owner#*:}"
    [[ -n "$user" && -n "$group" ]] || die "owner must be 'user:group' (got '$owner')"
  else
    target="$(ask 'PROJECT_ROOT (absolute path to the project checkout)' "/opt/www/$name")"
    [[ "$target" == /* ]] || die "PROJECT_ROOT must be absolute (got '$target')"
    stack="$(ask 'SERVICE (compose service POST_UP/HEALTHCHECK run in)' 'app')"
    owner="$(ask 'COMPOSE_FILE (absolute, or relative to PROJECT_ROOT)' 'docker-compose.yml')"
  fi

  if [[ "$DRY_RUN" == "yes" ]]; then
    log "(dry-run) would write $conf"
    return 0
  fi

  state_init >/dev/null 2>&1 || true
  mkdir -p "$CONF_DIR" || die "cannot create $CONF_DIR"
  {
    echo "# ============================================================================="
    echo "# $name — generated by deployer.sh v$DEPLOYER_VERSION on $(date +'%F %T')"
    echo "# Review every value before the first deploy. Full reference: docs/DEPLOYER.md"
    echo "# ============================================================================="
    echo
    echo "MIN_DEPLOYER_VERSION=\"$DEPLOYER_VERSION\""
    echo "CONF_REVISION=\"1\"      # raise it whenever you change this file"
    echo
    echo "REPO_SSH_URL=\"$repo\""
    echo "REPO_SSH_KEY=\"$key\""
    echo "BRANCH=\"$branch\""
    echo
    if [[ "$mode" == "bare" ]]; then
      echo "STACK=\"$stack\""
      echo "TARGET_PATH=\"$target\""
      echo "TARGET_USER=\"$user\""
      echo "TARGET_GROUP=\"$group\""
      echo
      echo "# Provisioning, as root, in TARGET_PATH. Prefix with 'db:' what touches"
      echo "# the database ('db:<label>' puts it in a named set — see --list-db)."
      echo "POST_INSTALL=("
      echo "  # \"npm ci && npm run build\""
      echo "  # \"db: php artisan migrate --force\""
      echo ")"
      echo
      echo "# Checks run as TARGET_USER, after permissions: what the live app will see."
      echo "VERIFY=("
      echo "  # \"php tools/testenv.php --no-mail\""
      echo ")"
      echo
      echo "NGINX_VHOST=\"\"        # vhost to check for (the deploy does not write it)"
    else
      echo "PROJECT_ROOT=\"$target\""
      echo "SERVICE=\"$stack\""
      echo "COMPOSE_FILE=\"$owner\""
      echo "ENV_FILE=\".env\""
      echo "ENV_FILE_REQUIRED=\"yes\""
      echo
      echo "# Commands run inside the container after 'up'. Prefix with 'db:' what"
      echo "# touches the database ('db:<label>' puts it in a named set)."
      echo "POST_UP=("
      echo "  # \"db: php artisan migrate --force\""
      echo ")"
      echo
      echo "HEALTHCHECK=("
      echo "  # \"php artisan about\""
      echo ")"
    fi
    echo
    echo "# Checks made from the HOST with curl: they prove vhost, TLS and routing."
    echo "HTTP_CHECK=("
    echo "  # \"https://$name.example.com/ 200\""
    echo ")"
    echo
    echo "# What puts the previous code back in service after a rollback."
    echo "ROLLBACK_CMDS=()"
    echo
    echo "SITE_URL=\"\""
  } >"$conf" || die "cannot write $conf"
  chmod 600 "$conf" 2>/dev/null || true

  log "Written: $conf (mode 600)"
  echo
  log "It is a skeleton: POST_INSTALL, VERIFY and HTTP_CHECK are empty."
  log "Next:"
  log "  1. edit $conf — add the build/migration steps the project needs"
  log "  2. $0 $name --dry-run     # validate config and pre-flight"
  log "  3. $0 $name --init        # clone the code, then set up vhost/.env"
  log "  4. $0 $name --no-db       # first deploy, database untouched"
  return 0
}

# ── --import: take the config the project versions with its code ──────────────
# The project's copy is the source of the deploy STEPS; the copy in CONF_DIR
# holds what belongs to THIS machine (paths, keys, owner). So an import merges:
# the project's file is the base, and the server-specific values already in use
# are carried over — otherwise every import would wipe them and the next deploy
# would run against the wrong paths.
conf_declared_revision() {   # $1 = config file; read WITHOUT sourcing it
  sed -n 's/^[[:space:]]*CONF_REVISION[[:space:]]*=[[:space:]]*"\{0,1\}\([^"#[:space:]]*\)"\{0,1\}.*/\1/p' "$1" | head -n1
}

# Merge ONE project config into CONF_DIR. $1 = source file, $2 = mode of that
# file ("bare"/"docker"), $3 = destination. Shared by --import and --import-all:
# the merge rule must not drift between the two.
#
# The project's file supplies the deploy STEPS; the values that describe THIS
# machine are carried over from the config already in use, or an import would
# point the deploy at paths taken from someone else's server.
merge_one_config() {   # src mode dst  -> 0 written, 1 failed
  local src="$1" mode="$2" dst="$3"
  local -a keep
  if [[ "$mode" == "bare" ]]; then
    keep=(TARGET_PATH TARGET_USER TARGET_GROUP REPO_SSH_KEY NGINX_VHOST SITE_URL)
  else
    keep=(PROJECT_ROOT ENV_FILE REPO_SSH_KEY DOCKER_NETWORK SITE_URL)
  fi

  local k cur out kept=""
  out="$(cat "$src")" || { err "cannot read $src"; return 1; }
  for k in "${keep[@]}"; do
    cur="$(sed -n "s/^[[:space:]]*$k[[:space:]]*=[[:space:]]*\(.*\)$/\1/p" "$dst" 2>/dev/null | head -n1)"
    [[ -n "$cur" ]] || continue
    if grep -qE "^[[:space:]]*$k[[:space:]]*=" <<<"$out"; then
      out="$(sed "s|^[[:space:]]*$k[[:space:]]*=.*|$k=$cur|" <<<"$out")"
    else
      out="$out"$'
'"$k=$cur"
    fi
    kept="$kept $k"
  done
  [[ -n "$kept" ]] && log "  kept from the config in use:$kept"

  local rev; rev="$(conf_declared_revision "$src")"
  [[ -n "$rev" ]] && log "  incoming CONF_REVISION: $rev"

  if [[ "$DRY_RUN" == "yes" ]]; then
    log "  (dry-run) would write $dst"
    return 0
  fi
  # Two backups on purpose. The timestamped one accumulates, so a series of
  # imports stays recoverable — a plain .bak would be overwritten by the next
  # import and only the last version would survive. The plain .bak is kept too,
  # always pointing at the most recent, so anything that looks for that name
  # (including muscle memory) still finds it.
  if [[ -e "$dst" ]]; then
    local stamp; stamp="$(date +'%Y-%m-%dT%H-%M-%S')"
    cp -p "$dst" "$dst.$stamp.bak" || { err "cannot back up $dst"; return 1; }
    cp -p "$dst" "$dst.bak"        || { err "cannot back up $dst"; return 1; }
    log "  backup: $(basename "$dst").$stamp.bak (and .bak)"
  fi
  printf '%s
' "$out" >"$dst" || { err "cannot write $dst"; return 1; }
  chmod 600 "$dst" 2>/dev/null || true
  log "  imported into $dst (mode 600)"
  return 0
}

import_config() {
  local src="" dst="$CONF_DIR/$PROJECT.${CONF_FILE##*.}"
  local ext="${CONF_FILE##*.}" d

  for d in "tools/devops/.deps" "tools/devops/deps" "tools/.deps" "tools/deps"; do
    if [[ -f "$REPO_DIR/$d/$PROJECT.$ext" ]]; then src="$REPO_DIR/$d/$PROJECT.$ext"; break; fi
  done
  [[ -n "$src" ]] || die "no $PROJECT.$ext found under $REPO_DIR/tools/
  Looked in: tools/devops/.deps, tools/devops/deps, tools/.deps, tools/deps
  Fix: clone the project first ('$0 $PROJECT --init'), or add the config to it."

  log "Source     : ${src#"$REPO_DIR"/}  (in the project)"
  log "Destination: $dst  (used by this deployer)"
  merge_one_config "$src" "$MODE" "$dst" || exit 1
  log "The project's copy is untouched: it stays versioned with the code."
  echo
  log "Review it, then: $0 $PROJECT --dry-run"
  return 0
}

# ── --import-all: a monorepo exposes several projects ─────────────────────────
# A repository can carry more than one deployable project, each with its own
# tools/devops/.deps — in the root AND inside sub-projects:
#
#     repo/tools/devops/.deps/app.dep
#     repo/web/app/tools/devops/.deps/app-web.dep
#     repo/mobile/tools/devops/.deps/app-mobile.dep
#
# --import-all walks the checkout, finds every config under a tools/devops
# (or the same variants --import accepts) and merges each one into CONF_DIR,
# with the same rule: the project supplies the steps, the config in use keeps
# the values that describe this machine.
#
# It does NOT deploy. Publishing several projects in a row would leave a mixed
# state on the first failure — some live, some not — and the rollback is
# per-project. The configs land, the operator decides what to publish.
import_all() {   # $1 = checkout to scan
  local root="$1"
  [[ -n "$root" ]] || die "--import-all needs the path of a checkout.
  Fix: $0 --import-all /opt/www/<progetto>"
  [[ -d "$root" ]] || die "not a directory: $root"

  log "=== IMPORT-ALL from $root ==="
  log "Scanning for project configs under tools/devops/…"

  # -prune on the usual noise: a node_modules can hold thousands of entries and
  # nothing deployable.
  local -a found=()
  while IFS= read -r f; do
    [[ -n "$f" ]] && found+=("$f")
  done < <(find "$root" \
             \( -name node_modules -o -name .git -o -name vendor -o -name target \) -prune -o \
             \( -path "*/tools/devops/.deps/*" -o -path "*/tools/devops/deps/*" \
                -o -path "*/tools/.deps/*"     -o -path "*/tools/deps/*" \) \
             \( -name "*.dep" -o -name "*.ddep" \) -print 2>/dev/null | sort)

  if [[ ${#found[@]} -eq 0 ]]; then
    err "no project config found under $root"
    err "  Looked for *.dep / *.ddep in: tools/devops/.deps, tools/devops/deps,"
    err "  tools/.deps, tools/deps — at any depth."
    err "  Fix: clone the project first, or add the configs to it."
    return 1
  fi

  log "Found ${#found[@]} config(s):"
  local f
  for f in "${found[@]}"; do log "  ${f#"$root"/}"; done
  echo

  mkdir -p "$CONF_DIR" 2>/dev/null || die "cannot create $CONF_DIR"

  local name ext mode dst done_n=0 skip_n=0 fail_n=0
  local -a seen=()
  for f in "${found[@]}"; do
    name="$(basename "$f")"; ext="${name##*.}"; name="${name%.*}"
    [[ "$name" == "example" ]] && continue
    case "$ext" in
      ddep) mode="docker" ;;
      *)    mode="bare" ;;
    esac
    dst="$CONF_DIR/$name.$ext"

    log "${f#"$root"/}  ->  $name ($mode)"

    # Same name twice in the repo: importing both would make one silently win.
    if [[ " ${seen[*]:-} " == *" $name.$ext "* ]]; then
      err "  duplicate $name.$ext in this repository — skipped."
      err "  Fix: keep one copy, or rename the project."
      skip_n=$((skip_n + 1)); continue
    fi
    seen+=("$name.$ext")

    if merge_one_config "$f" "$mode" "$dst"; then
      done_n=$((done_n + 1))
    else
      fail_n=$((fail_n + 1))
    fi
    echo
  done

  log "=== Import-all: $done_n imported, $skip_n skipped, $fail_n failed ==="
  # A project carrying both .dep and .ddep is legitimate here — both get
  # imported — but a deploy will then ask for --bare / --docker.
  log "The project's copies are untouched: they stay versioned with the code."
  echo
  log "Next:"
  log "  $0 --list                  # the projects now configured"
  log "  $0 --check                 # are they compatible with this version?"
  log "  $0 <project> --dry-run     # then publish them one at a time"
  [[ "$fail_n" -gt 0 ]] && return 1
  return 0
}

list_db_sets() {
  local -a entries=()
  local which="POST_INSTALL"
  if [[ "$MODE" == "docker" ]]; then
    which="POST_UP"; entries=("${POST_UP[@]:-}")
  else
    entries=("${POST_INSTALL[@]:-}")
  fi

  local entry lbl total=0
  local -a labels=()
  echo "DB SETS of '$PROJECT' ($MODE, $which)"
  for entry in "${entries[@]:-}"; do
    [[ -z "$entry" ]] && continue
    lbl="$(cmd_db_label "$entry")" || continue
    total=$((total + 1))
    # First time this label is seen: print it as a heading.
    if [[ ! " ${labels[*]:-} " == *" $lbl "* ]]; then
      labels+=("$lbl")
      if [[ "$lbl" == "default" ]]; then
        echo "  $lbl   (runs without any --db: flag)"
      else
        echo "  $lbl   (opt-in: --db:$lbl)"
      fi
    fi
    echo "      \$ $(cmd_strip "$entry")"
  done

  if [[ "$total" -eq 0 ]]; then
    echo "  (none: no 'db:'-tagged command in $which)"
    return 0
  fi
  echo
  echo "  Default set only   : $0 $PROJECT"
  echo "  Skip every set     : $0 $PROJECT --no-db"
  echo "  One set            : $0 $PROJECT --db:${labels[0]}"
  if [[ ${#labels[@]} -gt 1 ]]; then
    local all=""
    for lbl in "${labels[@]}"; do all="$all --db:$lbl"; done
    echo "  Several sets       : $0 $PROJECT --db:${labels[0]} --db:${labels[1]}"
    echo "  Every set          : $0 $PROJECT$all"
  fi
  return 0
}

# A --db:<label> naming a set the config does not declare is almost always a
# typo: without this the run would silently skip every db: command and look
# like it worked. Warn, but do not abort — the rest of the deploy is valid.
warn_unknown_db_sets() {
  [[ ${#DB_ONLY[@]} -gt 0 ]] || return 0
  local -a declared=()
  local entry lbl want
  for entry in "$@"; do
    [[ -z "$entry" ]] && continue
    lbl="$(cmd_db_label "$entry")" || continue
    [[ " ${declared[*]:-} " == *" $lbl "* ]] || declared+=("$lbl")
  done
  for want in "${DB_ONLY[@]}"; do
    if [[ ! " ${declared[*]:-} " == *" $want "* ]]; then
      err "--db:$want — no such DB set in this config (declared: ${declared[*]:-none})"
      err "  Nothing from that set will run. See: $0 $PROJECT --list-db"
    fi
  done
  return 0
}

# Why a db: entry was skipped, for the log line.
db_skip_reason() {
  if [[ "$SKIP_DB" == "yes" ]]; then echo "--no-db"
  elif [[ ${#DB_ONLY[@]} -eq 0 ]]; then echo "db set '$1' is opt-in: pass --db:$1"
  else echo "db set '$1' not selected"
  fi
}

# Decide whether a db: entry runs, given --no-db and any --db:<label> asked for.
# Returns 0 to run it, 1 to skip. Non-db entries never get here: they always run.
#   --no-db              -> skip every db: command
#   no --db:<label>      -> run them all (the behaviour before labels existed)
#   one or more --db:x   -> run ONLY the sets named, so "rerun just the seed"
#                           does not drag the migrations along with it
cmd_db_selected() {   # $1 = label of the entry
  [[ "$SKIP_DB" == "yes" ]] && return 1
  # No --db: flag -> only the "default" set. The labelled sets are opt-in: a
  # seed or a fixtures reload must not fire on every deploy just because it is
  # declared in the config. Asking for them by name is the whole point of
  # giving them a name.
  if [[ ${#DB_ONLY[@]} -eq 0 ]]; then
    [[ "$1" == "default" ]] && return 0
    return 1
  fi
  local want
  for want in "${DB_ONLY[@]}"; do
    [[ "$want" == "$1" ]] && return 0
  done
  return 1
}

# ── Argument parsing ──────────────────────────────────────────────────────────
# Short form, on stderr: printed when the invocation is wrong (no project, bad
# option). `--help` prints the full reference below instead.
usage() {
  cat >&2 <<EOF
Usage: $0 <project> [options]
       $0 --update | --check | --list | --help | --version
       $0 <project> --list-db | --new | --import | --checkout | --env-refresh
       $0 --import-all <checkout>
  loads config from: $CONF_DIR/<project>.dep (bare) or .ddep (docker)
  commands: --new --import --import-all --init --checkout --env-refresh
            --rollback --history --list-db --check --update
  options: --bare --docker --no-db --db:<label> --no-git --no-build --no-rollback
           --dry-run
           (run '$0 --help' for the full description)
EOF
  list_projects
}

# Full help, on stdout so it can be piped to less/grep.
show_help() {
  cat <<EOF
deployer.sh v$DEPLOYER_VERSION — Sebyone S.r.l.

  Parametric deploy tool for TEST, STAGING and LOCAL environments: one script,
  many projects, two runtimes. Each project is described by a configuration
  file, and its extension picks the mode:
    <project>.dep    bare    app provisioned on the server (nginx + PHP-FPM / systemd)
    <project>.ddep   docker  app in containers (Docker Compose)

  NOT FOR PRODUCTION. It deploys straight from a GitHub development repository
  (fetch + reset --hard on a branch), so it publishes whatever that branch holds
  right now — not a versioned, reproducible artifact. Production is installed
  from release packages: build a versioned artifact, test and approve that
  artifact, install the same bytes on every production host.

  Author   : Paolo Lo Giacco <p.logiacco@sebyone.it>
  Company  : Sebyone S.r.l. — https://sebyone.it
  License  : proprietary — © 2026 Sebyone S.r.l. All rights reserved.
  Source   : https://github.com/sebyone/devops-deployer

USAGE
  $0 <project> [options]        deploy a project
  $0 <project> --init           first local checkout: clone the repo, stop there
  $0 <project> --checkout       update the code to the tip of BRANCH, stop there
  $0 <project> --env-refresh    rebuild the .env files from their examples
                                (see the --init section below)
  $0 <project> --rollback       go back to the previous successful deploy
  $0 <project> --history        show the recorded deploy history
  $0 <project> --list-db        list the DB sets the config declares
  $0 [<project>] --new          write a first config, asking for what it needs
  $0 <project> --import         take the config the project versions with its code
  $0 --import-all <checkout>    import EVERY project config a repository exposes
  $0 --update                   update this script, then check the configs
  $0 --check                    check the configs against this version
  $0 --list                     list the projects that have a config in .deps
  $0 --help                     this help
  $0 --version                  print the version

  <project> is the base name of a config in the .deps directory, or a path to a
  .dep/.ddep file. --list prints exactly those base names, with the mode each
  extension selects; the shipped example.* templates are left out.

OPTIONS
  Both modes
    --bare          use <project>.dep  and deploy in bare mode
    --docker        use <project>.ddep and deploy in docker mode
                    Only needed when BOTH files exist for the same project name:
                    the mode is then ambiguous and the run stops until one is
                    picked. Mutually exclusive, and they must agree with the
                    extension when a config path is passed directly.
    --no-db         code-only update: skip the DB-touching commands — the
                    'db:'-tagged entries of POST_INSTALL / POST_UP (migrations,
                    seed). The database is left untouched.
    --db:<label>    run ONLY the named DB set(s), skipping the others. A tagged
                    entry belongs to a set: "db: ..." is the set 'default',
                    "db:seed ..." is the set 'seed'. Repeat the flag for more
                    than one (--db:seed --db:fixtures). Untagged commands always
                    run.
                    With NO --db: flag only the 'default' set runs: the labelled
                    sets are opt-in, so a seed or a fixtures reload does not fire
                    on every deploy just because it is declared.
                    See --list-db for what a config declares.
    --no-git        deploy the code already on disk, without fetching.
    --rollback      redeploy the commit of the previous successful deploy. It is
                    recorded too, so a second --rollback goes one step further
                    back rather than returning to the faulty commit.
    --no-rollback   on failure leave the tree at the failed version instead of
                    restoring the previous commit (default is to restore).
    --history       show the recorded deploys and the --rollback target.
    --dry-run       print the steps without changing anything.
  Docker mode only
    --no-build      restart the containers without rebuilding the image.

DEPLOY STEPS
  bare      pre-flight (permissions, binaries, SSH) -> clone/update -> runtime
            dirs -> composer -> POST_INSTALL -> permissions -> VERIFY (as
            TARGET_USER) -> nginx -t + reload -> HTTP_CHECK -> email
  docker    pre-flight (docker, compose, daemon, compose file, env, network) ->
            checkout -> build -> up -> POST_UP -> HEALTHCHECK (in container) ->
            HTTP_CHECK (from the host) -> prune

  Any failure after the code has been replaced triggers the rollback: the
  previously live commit is restored and put back in service. Migrations are NOT
  undone — declare that in ROLLBACK_CMDS if the project needs it.

--init — FIRST LOCAL CHECKOUT, AND NOTHING ELSE
  $0 <project> --init

  Clones the repository into TARGET_PATH (bare) or PROJECT_ROOT (docker) and
  STOPS there: no composer, no virtualenv, no POST_INSTALL, no migrations, no
  nginx reload. A deploy clones too when the tree is missing, but then runs
  everything to the end — and on the first round that is usually not what you
  want, because the vhost, the systemd unit or the .env are not in place yet.
  --init puts the code on disk so those can be prepared against something real.

  Uses BRANCH from the config, and honours --bare / --docker when both configs
  exist for the same project name.

  Three outcomes:
    fresh directory      clones, prints the commit, then lists WHAT IS STILL
                         MISSING: which of POST_INSTALL / VERIFY / HTTP_CHECK
                         (or POST_UP / HEALTHCHECK) are still empty, the vhost
                         and systemd unit to install (bare), the env file and
                         compose to create (docker) — and the commands to re-run.
    already a checkout   says so with branch and commit, reminds you to check the
                         configuration, exits 0. Safe in a provisioning script
                         that runs more than once.
    non-empty, not git   fails with exit 1 rather than cloning into it.

  --dry-run prints the git clone without running it. The checkout is NOT written
  to the deploy history: nothing has been published, so --rollback must not treat
  it as a target.

  Typical first publication:
    $0 <project> --dry-run     # validate config and pre-flight
    $0 <project> --init        # code on disk, nothing executed
    # install vhost / systemd unit / .env
    $0 <project> --no-db       # first deploy, database untouched
    $0 <project>               # full deploy

--checkout — UPDATE THE CODE, DEPLOY NOTHING
  $0 <project> --checkout

  Moves the working tree to the tip of BRANCH — fetch + reset --hard, the same
  code path a deploy uses — and stops. No composer, no virtualenv, no
  POST_INSTALL, no migrations, no nginx reload.

  Where --init differs: --init clones only when the tree is MISSING and does
  nothing on an existing checkout. --checkout updates an existing one (and
  clones it too, if absent).

  Useful to stage the code before a maintenance window, to look at what is about
  to be published, or to re-align a tree someone edited by hand.

  Nothing is recorded in the deploy history and no rollback is triggered on
  failure: nothing was built or migrated, so there is no half-deployed state to
  undo and --rollback must not treat it as a target. --dry-run prints the git
  commands without touching the tree.

  To publish what it brought down, skip the fetch:
    $0 <project> --no-git

--env-refresh — REBUILD THE .env FILES FROM THEIR EXAMPLES
  $0 <project> --env-refresh

  When an example gains a key, every environment needs that key added by hand,
  without losing the values already in use. This rebuilds each .env with the
  STRUCTURE of its example — keys, order, comments — and the VALUES of the
  existing .env.

  Every example in the checkout is handled, so a monorepo is covered in one go:
    .env-example  .env.example  *.env-example  *.env.example
  Each .env is written next to its example, with the suffix removed.
    repo/.env.example          ->  repo/.env
    repo/backend/.env-example  ->  repo/backend/.env

  Per key:
    in both          the existing VALUE is kept, verbatim
    only in example  the example's line is used (placeholder to fill in)
    only in .env     DROPPED — the file matches the example. The key is named
                     in the output and stays in the timestamped backup.

  The files are read line by line and never sourced: an .env holds secrets and
  sourcing it would execute it as root. Quoting, spaces and '#' inside a value
  are preserved as written. A missing .env is created from the example.

  Backups as for --import: a timestamped copy that accumulates, plus a plain
  .bak. The result is written mode 600. --dry-run reports without writing.

  It is NOT part of a deploy: it would rewrite the .env files on every publish.
  Run it when an example changes, then deploy.

STACKS (bare mode only — set STACK in the .dep)
  A stack is a PROFILE: it fills in the step toggles and the writable dirs for a
  class of project. Anything the config sets explicitly always wins, so a stack
  is a starting point, never a constraint. Docker mode ignores STACK entirely.

    STACK               composer  venv  nginx  writable dirs (default)
    php-laravel         yes       no    yes    storage bootstrap/cache
    php-nginx           yes       no    yes    storage vendor
    static-nginx        no        no    yes    (none)
    node-spring-nginx   no        no    yes    (none)
    python-nginx        no        YES   yes    (none)
    none                no        no    no     (none)

  php-laravel   Laravel on nginx + PHP-FPM. Creates storage/framework/{cache,
                sessions,views}, storage/logs and bootstrap/cache before the
                post-install: they are git-ignored, so a fresh clone lacks them
                and the first 'artisan' fails without them. vendor/ is populated
                by composer as root and only read at runtime, so it is
                deliberately NOT writable.
    php-nginx   Generic PHP on nginx + PHP-FPM. Writable: storage and vendor.
 static-nginx   Static site: no composer, no build. nginx is reloaded, nothing
                else runs.
node-spring-nginx
                SvelteKit (adapter-node) + Spring Boot behind an nginx reverse
                proxy. No composer: build (npm/maven) and 'systemctl restart'
                live in POST_INSTALL; nginx only proxies. Artifacts are read by
                the systemd unit's user, so no writable repo dir by default.
 python-nginx   Python service (FastAPI/uvicorn, Flask) with its own systemd
                unit behind nginx. No composer, but DO_VENV is ON: the deploy
                creates the virtualenv and installs the requirements into it —
                see VIRTUALENV below. The unit and the restart still go in
                POST_INSTALL. No writable dir ON PURPOSE — the deploy does
                'git reset --hard', so state kept inside the tree is reverted at
                every publish (and a TRACKED file is actively overwritten with
                the committed copy). Keep SQLite, uploads and caches OUTSIDE the
                tree and symlink them in.
         none   No assumptions: every step comes from the config. Use it when no
                profile fits — permissions still run, nginx does not.

  Override any default per project: DO_COMPOSER, DO_VENV, DO_PERMISSIONS,
  DO_NGINX, DO_EMAIL, WRITABLE_DIRS (replaces the stack's list),
  WRITABLE_DIRS_EXTRA (adds to it), RUNTIME_DIRS. Prerequisites for each stack
  (packages, nginx vhost, systemd units) are in docs/DEPLOYER.md.

VIRTUALENV (DO_VENV="yes" — on by default only for python-nginx)
  Creates the venv if missing, then installs the requirements into it. A
  redeploy reuses the existing venv and only reinstalls the requirements.

    VENV_PATH          .venv          relative to TARGET_PATH, or absolute
    VENV_PYTHON        python3        interpreter used to CREATE the venv
    VENV_REQUIREMENTS  requirements.txt  relative to TARGET_PATH, or absolute
    VENV_PIP_FLAGS     --upgrade --disable-pip-version-check

  Needs python3-venv on the server; VENV_PYTHON is checked by the pre-flight.
  The venv is NOT activated for the later steps — that would leak into every
  command. Call the interpreter by path instead, in POST_INSTALL and in the
  systemd unit:

    POST_INSTALL=( ".venv/bin/python manage.py migrate" )
    ExecStart=/opt/www/app/.venv/bin/uvicorn main:app

  A .venv inside the tree survives 'git reset --hard' only because it is
  git-ignored. If yours is not, put VENV_PATH outside TARGET_PATH.

CONFIGURATION
  Start one with '--new': it asks for name, mode, repository, branch, SSH key,
  target path, stack and owner, then writes a commented skeleton (mode 600). It
  never overwrites an existing config.

  '--import' brings in the config a project versions with its code (looked up
  under tools/devops/.deps, tools/devops/deps, tools/.deps, tools/deps). The
  project's file supplies the deploy STEPS; the values that describe THIS machine
  — TARGET_PATH, TARGET_USER/GROUP, REPO_SSH_KEY, NGINX_VHOST, SITE_URL (docker:
  PROJECT_ROOT, ENV_FILE, DOCKER_NETWORK) — are carried over from the config in
  use, so an import does not point the deploy at the wrong paths. The project's
  copy is left untouched.

  Both commands back up before overwriting: a timestamped copy that accumulates
  (<project>.dep.2026-10-31T09-14-22.bak), so a series of imports stays
  recoverable, plus a plain .bak always pointing at the most recent one.

  '--import-all <checkout>' does the same for EVERY config a repository exposes,
  at any depth — a monorepo can carry one project per sub-directory, each with
  its own tools/devops:

      repo/tools/devops/.deps/app.dep
      repo/web/app/tools/devops/.deps/app-web.dep
      repo/mobile/tools/devops/.deps/app-mobile.dep

  It takes the path of a CHECKOUT, not a project name, and skips node_modules,
  .git, vendor and target while scanning. Same merge rule, one config at a time.
  It does NOT deploy: publishing several projects in a row would leave a mixed
  state on the first failure, and the rollback is per-project. The configs land,
  you decide what to publish.

  A config may declare the oldest tool it works with, and its own revision:
    MIN_DEPLOYER_VERSION="2.2.0"   compatibility with THIS script
    CONF_REVISION="3"              revision of the config file itself
  Both optional. A config without MIN_DEPLOYER_VERSION is assumed compatible; a
  deploy refuses to run one that asks for a newer version, --check reports on
  every config, and --update runs that same check against the version it just
  installed. CONF_REVISION is printed at every deploy and recorded in the
  history, so --history shows which revision published what.

  One file per project, next to the tool:
    $CONF_DIR/<project>.dep     bare
    $CONF_DIR/<project>.ddep    docker
  Note the leading dot: .deps is hidden from a plain 'ls' — use 'ls -a'. Start
  from the example.dep / example.ddep templates shipped there. Configs are bash
  files, sourced and run as root: keep them mode 600, owned by root.
  If both <project>.dep and <project>.ddep exist, the mode is ambiguous and the
  run stops: pick one with --bare or --docker.

ROLLBACK & HISTORY
  One line per successful deploy in:
    $STATE_DIR/<project>.history
  Format: <timestamp> <commit> <branch> <mode> [rev.<CONF_REVISION>]
  It sits next to the tool, not inside the project, so it survives the
  'git reset --hard' of the deploy. Keep it if you move the installation, or you
  lose the history and with it --rollback.

ENVIRONMENT
  DEPLOYER_CONF_DIR    config directory   (default: $SCRIPT_DIR/.deps)
  DEPLOYER_STATE_DIR   deploy state dir   (default: $SCRIPT_DIR/.state)
  DEPLOYER_UPDATE_URL  source of --update (default: the Sebyone repository,
                       linux/debian/deployer.sh) — set it to a URL carrying a
                       token when the private repo is not reachable otherwise

EXAMPLES
  sudo $0 shareforces --init          # first checkout only: clone, then stop
  sudo $0 shareforces --checkout      # update the code only, deploy nothing
  sudo $0 shareforces --env-refresh   # add the new keys to the .env files
  sudo $0 shareforces                 # full deploy (with migrations)
  sudo $0 shareforces --no-db         # code/assets only: does not touch the DB
  sudo $0 shareforces --db:seed       # of the DB commands, run only the 'seed' set
  $0 shareforces --list-db            # which DB sets this config declares
  $0 --new                            # start a config from scratch (interactive)
  sudo $0 shareforces --import        # take the config versioned in the project
  sudo $0 --import-all /opt/www/mono  # every project a monorepo exposes
  sudo $0 shareforces --dry-run       # show what it would do
  sudo $0 myapp --no-build            # docker: restart without rebuilding
  sudo $0 shareforces --history       # what was deployed, and when
  sudo $0 shareforces --rollback      # back to the previous deploy
  sudo $0 --update                    # update the tool itself

  Run with sudo on the server in bare mode: it chowns to the web user and
  reloads nginx. The permission pre-flight fails fast on a misconfigured run,
  before applying anything.

DOCUMENTATION
  In the devops-deployer repository:
    INSTALL.md                   download and install on Linux
    docs/DEPLOYER.md             the guide, in two parts: the tool (parameters,
                                 stacks, prerequisites, troubleshooting) and how
                                 to make a new project deployable (folders,
                                 config, postdeploy / testenv tools)
    CHANGELOG.md                 version history and migration notes
EOF
  echo
  list_projects_stdout
}

# Configured projects, one per line, with the mode their extension selects.
# Written to stdout so `--help` / `--list` stay pipeable; list_projects() sends
# the same thing to stderr, where it accompanies a usage error.
list_projects_stdout() {
  local found="no" f name
  for f in "$CONF_DIR"/*.dep "$CONF_DIR"/*.ddep; do
    [[ -e "$f" ]] || continue
    name="$(basename "$f")"; name="${name%.ddep}"; name="${name%.dep}"
    # example.* are the shipped templates, not deployable projects.
    [[ "$name" == "example" ]] && continue
    if [[ "$found" == "no" ]]; then echo "CONFIGURED PROJECTS"; found="yes"; fi
    case "$f" in
      *.ddep) echo "  $name   (docker)" ;;
      *)      echo "  $name   (bare)" ;;
    esac
  done
  [[ "$found" == "yes" ]] || echo "CONFIGURED PROJECTS
  (none in $CONF_DIR — copy example.dep or example.ddep there to start)"
}

list_projects() { list_projects_stdout >&2; }

# ── Self-update ───────────────────────────────────────────────────────────────
# Download the canonical deployer.sh, validate it (syntax + it must report its
# own version), keep a .bak, then replace this file. Everything happens on a
# temp copy first: a truncated or HTML error-page download never lands on the
# script that is running.
# ── Config compatibility ──────────────────────────────────────────────────────
# A config may declare the oldest deployer it works with:
#
#     MIN_DEPLOYER_VERSION="2.2.0"
#
# It is optional: a config without it is assumed compatible, so nothing that
# worked before starts failing. The check is what makes --update safe to run on
# a host serving several projects — the tool moves forward, the configs may not.

# ver_lt A B -> true when A < B, comparing MAJOR.MINOR.PATCH numerically.
# Non-numeric or missing components count as 0, so "2.2" == "2.2.0".
ver_lt() {
  local a="$1" b="$2" i av bv
  local -a ap bp
  IFS=. read -r -a ap <<<"$a"
  IFS=. read -r -a bp <<<"$b"
  for i in 0 1 2; do
    av="${ap[i]:-0}"; bv="${bp[i]:-0}"
    [[ "$av" =~ ^[0-9]+$ ]] || av=0
    [[ "$bv" =~ ^[0-9]+$ ]] || bv=0
    ((10#$av < 10#$bv)) && return 0
    ((10#$av > 10#$bv)) && return 1
  done
  return 1   # equal
}

# Read one KEY="value" from a config WITHOUT sourcing it: this runs over every
# config in .deps, and sourcing them all would execute arbitrary root code (and
# clobber the variables of a run in progress).
conf_declared_min() {   # $1 = config file
  sed -n 's/^[[:space:]]*MIN_DEPLOYER_VERSION[[:space:]]*=[[:space:]]*"\{0,1\}\([0-9][0-9.]*\)"\{0,1\}.*/\1/p' "$1" | head -n1
}

# Check every config in CONF_DIR against $1 (default: the running version).
# Returns 0 when all are compatible, 1 when at least one asks for a newer
# deployer. Callers decide what to do with that — --update only reports.
check_configs() {   # $1 = version to check against
  local against="${1:-$DEPLOYER_VERSION}"
  local f name min total=0 bad=0 unversioned=0

  log "Checking configs in $CONF_DIR against deployer $against"
  for f in "$CONF_DIR"/*.dep "$CONF_DIR"/*.ddep; do
    [[ -e "$f" ]] || continue
    name="$(basename "$f")"; name="${name%.ddep}"; name="${name%.dep}"
    [[ "$name" == "example" ]] && continue
    total=$((total + 1))
    min="$(conf_declared_min "$f")"
    if [[ -z "$min" ]]; then
      unversioned=$((unversioned + 1))
      log "  $(basename "$f")  —  no MIN_DEPLOYER_VERSION (assumed compatible)"
    elif ver_lt "$against" "$min"; then
      bad=$((bad + 1))
      err "  $(basename "$f")  —  NEEDS deployer >= $min (installed $against)"
    else
      log "  $(basename "$f")  —  ok (needs >= $min)"
    fi
  done

  if [[ "$total" -eq 0 ]]; then
    log "  no project config found — nothing to check"
    return 0
  fi
  if [[ "$bad" -gt 0 ]]; then
    err "$bad of $total config(s) require a newer deployer than $against."
    err "  Fix: update the tool ('$0 --update'), or align the config to what this"
    err "  version supports and lower its MIN_DEPLOYER_VERSION."
    return 1
  fi
  log "All $total config(s) are compatible with deployer $against."
  [[ "$unversioned" -gt 0 ]] \
    && log "  ($unversioned without MIN_DEPLOYER_VERSION: declare it to make the requirement explicit)"
  return 0
}

self_update() {
  local tmp new_version
  command -v bash >/dev/null 2>&1 || die "bash not found"
  tmp="$(mktemp "${TMPDIR:-/tmp}/deployer.XXXXXX")"
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" EXIT

  log "Current version: $DEPLOYER_VERSION"
  log "Fetching: $DEPLOYER_UPDATE_URL"
  # raw.githubusercontent.com serves through a CDN with 'Cache-Control:
  # max-age=300': for up to five minutes after a push an edge node can still
  # hand back the PREVIOUS file. The update then reads the old version, decides
  # it is already current and does nothing — which looks like a broken --update
  # but is a stale cache. Ask for a fresh copy explicitly, and add a
  # cache-buster to the URL for edges that ignore the header.
  local fetch_url="$DEPLOYER_UPDATE_URL" sep="?"
  [[ "$fetch_url" == *"?"* ]] && sep="&"
  fetch_url="${fetch_url}${sep}_cb=$(date +%s)"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL -H 'Cache-Control: no-cache' -H 'Pragma: no-cache' -o "$tmp" "$fetch_url" \
      || die "download failed. Fix: check network/DNS, or that the repository is reachable (it is private — see README)."
  elif command -v wget >/dev/null 2>&1; then
    wget -q --no-cache --header='Cache-Control: no-cache' -O "$tmp" "$fetch_url" \
      || die "download failed. Fix: check network/DNS, or that the repository is reachable (it is private — see README)."
  else
    die "neither curl nor wget found — install one, or update manually (see README)."
  fi

  [[ -s "$tmp" ]] || die "downloaded file is empty — aborting, $SCRIPT_PATH untouched."
  head -n1 "$tmp" | grep -q '^#!.*bash' \
    || die "downloaded file is not a bash script (a private-repo URL usually returns an HTML page) — aborting, $SCRIPT_PATH untouched."
  bash -n "$tmp" \
    || die "downloaded script has syntax errors — aborting, $SCRIPT_PATH untouched."
  new_version="$(bash "$tmp" --version 2>/dev/null | sed -n 's/.*v\([0-9][^ ]*\).*/\1/p' | head -n1)"
  [[ -n "$new_version" ]] \
    || die "downloaded script does not report a version — aborting, $SCRIPT_PATH untouched."

  if [[ "$new_version" == "$DEPLOYER_VERSION" ]]; then
    log "Already at the latest version ($DEPLOYER_VERSION) — nothing to do."
    echo
    check_configs "$DEPLOYER_VERSION" || true
    return 0
  fi

  [[ -w "$SCRIPT_DIR" ]] || die "cannot write in $SCRIPT_DIR — re-run with sudo."
  cp -p "$SCRIPT_PATH" "$SCRIPT_PATH.bak" || die "could not back up $SCRIPT_PATH"
  log "Backup: $SCRIPT_PATH.bak"
  cat "$tmp" >"$SCRIPT_PATH" || die "could not write $SCRIPT_PATH (restore from $SCRIPT_PATH.bak)"
  chmod +x "$SCRIPT_PATH"
  log "Updated: $DEPLOYER_VERSION -> $new_version"
  log "Revert with: mv '$SCRIPT_PATH.bak' '$SCRIPT_PATH'"

  # Now that the tool has moved, say whether the configs on this host still fit.
  # Checked against the version just installed, not the one running this code.
  # A failure here is reported, never fatal: the update itself succeeded, and
  # exiting non-zero would make a good update look broken.
  echo
  if ! check_configs "$new_version"; then
    err "The tool was updated correctly — the configs above are what needs attention."
  fi
  return 0
}

PROJECT=""
SKIP_DB="no"          # --no-db: don't run DB-touching commands
DB_ONLY=()            # --db:<label>: run ONLY these db: sets (empty = all of them)
_lbl=""               # scratch for --db:<label> parsing
SKIP_GIT="no"         # --no-git: use the code already on disk
SKIP_BUILD="no"       # --no-build: docker mode, don't rebuild the image
DO_ROLLBACK="ask"     # --rollback: redeploy the previous commit
ROLLBACK_ON_FAIL=""   # --no-rollback disables the automatic one
SHOW_HISTORY="no"
DRY_RUN="no"
ACTION="deploy"
FORCE_MODE=""         # --bare / --docker: pick the extension when both exist

for arg in "$@"; do
  case "$arg" in
    -v|--version) echo "deployer.sh v$DEPLOYER_VERSION — Sebyone S.r.l."; exit 0 ;;
    -h|--help)    show_help; exit 0 ;;
    --update)     ACTION="update" ;;
    --check)      ACTION="check" ;;
    --list-db)    ACTION="list-db" ;;
    --new)        ACTION="new" ;;
    --import)     ACTION="import" ;;
    --import-all) ACTION="import-all" ;;
    --list)       list_projects_stdout; exit 0 ;;
    --no-db)      SKIP_DB="yes" ;;
    --db:*)       _lbl="${arg#--db:}"
                  [[ "$_lbl" =~ ^[A-Za-z0-9_-]+$ ]] ||
                    die "invalid label in '$arg' — use letters, digits, '_' or '-' (e.g. --db:seed)"
                  DB_ONLY+=("$_lbl") ;;
    --no-git)     SKIP_GIT="yes" ;;
    --no-build)   SKIP_BUILD="yes" ;;
    --rollback)   ACTION="rollback" ;;
    --init)       ACTION="init" ;;
    --checkout)   ACTION="checkout" ;;
    --env-refresh) ACTION="env-refresh" ;;
    --bare)       [[ "$FORCE_MODE" == "docker" ]] && die "--bare and --docker are mutually exclusive"
                  FORCE_MODE="bare" ;;
    --docker)     [[ "$FORCE_MODE" == "bare" ]] && die "--bare and --docker are mutually exclusive"
                  FORCE_MODE="docker" ;;
    --no-rollback) ROLLBACK_ON_FAIL="no" ;;
    --history)    SHOW_HISTORY="yes" ;;
    --dry-run)    DRY_RUN="yes" ;;
    -*)           die "unknown option: $arg (see --help)" ;;
    *)
      [[ -n "$PROJECT" ]] && die "unexpected extra argument: $arg (project already '$PROJECT')"
      PROJECT="$arg"
      ;;
  esac
done

if [[ "$ACTION" == "update" ]]; then
  self_update
  exit 0
fi

# --import-all takes the path of a checkout, not a project name: it runs before
# the config lookup, which would otherwise try to resolve that path as a project.
if [[ "$ACTION" == "import-all" ]]; then
  import_all "$PROJECT"
  exit $?
fi

# --new writes a config that does not exist yet, so it must run BEFORE the
# config lookup below (which would fail with "config file not found").
if [[ "$ACTION" == "new" ]]; then
  new_config
  exit 0
fi

# --check needs no project: it looks at every config in CONF_DIR. Unlike the
# check run after --update, here a failure IS the result, so it sets the exit
# code — that is what makes it usable in a provisioning script or a cron.
if [[ "$ACTION" == "check" ]]; then
  check_configs "$DEPLOYER_VERSION"
  exit $?
fi

if [[ -z "$PROJECT" ]]; then
  usage
  exit 2
fi

# ── Config lookup: the extension picks the mode ───────────────────────────────
# Accept a bare project name (.deps/<name>.dep or .ddep) or a direct path to a
# config file. When both extensions exist for the same name the mode is
# genuinely ambiguous, so --bare / --docker picks one: guessing would deploy a
# project the wrong way round, which is worse than not deploying at all.
CONF_FILE=""
MODE=""
if [[ "$PROJECT" == *.dep || "$PROJECT" == *.ddep ]] && [[ -f "$PROJECT" ]]; then
  # An explicit path already says which one: --bare/--docker may only agree.
  CONF_FILE="$PROJECT"
  case "$CONF_FILE" in
    *.ddep) [[ "$FORCE_MODE" == "bare"   ]] && die "--bare contradicts the config passed: $CONF_FILE is a .ddep (docker)" ;;
    *)      [[ "$FORCE_MODE" == "docker" ]] && die "--docker contradicts the config passed: $CONF_FILE is a .dep (bare)" ;;
  esac
  PROJECT="$(basename "$PROJECT")"; PROJECT="${PROJECT%.ddep}"; PROJECT="${PROJECT%.dep}"
else
  PROJECT="${PROJECT%.dep}"; PROJECT="${PROJECT%.ddep}"
  has_dep="no";  [[ -f "$CONF_DIR/$PROJECT.dep"  ]] && has_dep="yes"  || true
  has_ddep="no"; [[ -f "$CONF_DIR/$PROJECT.ddep" ]] && has_ddep="yes" || true

  if [[ -n "$FORCE_MODE" ]]; then
    # Forced: use that extension, and say so plainly if it is not there.
    if [[ "$FORCE_MODE" == "bare" ]]; then
      if [[ "$has_dep" == "no" ]]; then
        [[ "$has_ddep" == "yes" ]] \
          && die "--bare requested, but only $PROJECT.ddep exists in $CONF_DIR.
  Fix: use --docker, or create $PROJECT.dep."
        die "--bare requested, but $CONF_DIR/$PROJECT.dep does not exist."
      fi
      CONF_FILE="$CONF_DIR/$PROJECT.dep"
    else
      if [[ "$has_ddep" == "no" ]]; then
        [[ "$has_dep" == "yes" ]] \
          && die "--docker requested, but only $PROJECT.dep exists in $CONF_DIR.
  Fix: use --bare, or create $PROJECT.ddep."
        die "--docker requested, but $CONF_DIR/$PROJECT.ddep does not exist."
      fi
      CONF_FILE="$CONF_DIR/$PROJECT.ddep"
    fi
  elif [[ "$has_dep" == "yes" && "$has_ddep" == "yes" ]]; then
    err "both $PROJECT.dep and $PROJECT.ddep exist in $CONF_DIR — the mode is ambiguous."
    err "  Fix: say which one to use:"
    err "    $0 $PROJECT --bare     # $PROJECT.dep   (nginx + PHP-FPM / systemd)"
    err "    $0 $PROJECT --docker   # $PROJECT.ddep  (Docker Compose)"
    err "  Or pass the config path directly, or rename one of the two files."
    exit 1
  elif [[ "$has_dep" == "yes" ]]; then
    CONF_FILE="$CONF_DIR/$PROJECT.dep"
  elif [[ "$has_ddep" == "yes" ]]; then
    CONF_FILE="$CONF_DIR/$PROJECT.ddep"
  fi
fi
if [[ -z "$CONF_FILE" ]]; then
  err "config file not found: $CONF_DIR/$PROJECT.dep or $CONF_DIR/$PROJECT.ddep"
  list_projects
  exit 1
fi
case "$CONF_FILE" in
  *.ddep) MODE="docker" ;;
  *)      MODE="bare" ;;
esac

# ── Defaults (overridable by the config) ──────────────────────────────────────
# Step toggles and dir lists start EMPTY on purpose: an empty value means "not
# set by the config", so apply_stack_defaults() can fill it in from the stack.
# A config that sets them explicitly always wins.

# --- common ---
MIN_DEPLOYER_VERSION=""   # oldest deployer this config works with (optional)
CONF_REVISION=""          # revision of THIS config file, recorded in the history (optional)
BRANCH="main"
REPO_SSH_URL=""
REPO_SSH_KEY=""
SITE_URL=""
# Automatic rollback on failure (see the rollback section). Both modes.
ROLLBACK="yes"
# Commands re-run after a rollback restored the previous commit — whatever is
# needed to make that older code live again (rebuild, restart, cache rebuild).
# If empty, bare mode falls back to re-running the non-db POST_INSTALL and
# docker mode to a rebuild+up.
ROLLBACK_CMDS=()
# How many deploys to remember per project (history + rollback targets).
KEEP_HISTORY="10"

# --- bare mode ---
STACK="php-nginx"          # deployment stack; drives which steps/dirs apply
TARGET_PATH=""
TARGET_USER="www-data"
TARGET_GROUP="www-data"
# Step toggles — empty = "let the stack decide" (see apply_stack_defaults).
# Migrations are NOT a toggle here: they live in POST_INSTALL in the config.
DO_COMPOSER=""
DO_VENV=""
DO_PERMISSIONS=""
DO_NGINX=""
DO_EMAIL=""
# Directories (relative to TARGET_PATH) made web-writable. Empty = stack default;
# set it in the config to override, or use WRITABLE_DIRS_EXTRA to only add to it.
WRITABLE_DIRS=""
WRITABLE_DIRS_EXTRA=""
# Runtime dirs that must EXIST (created, owned by TARGET_USER) *before* post-install
# runs — e.g. storage/ for SQLite, storage/sessions, storage/packages. These are
# git-ignored, so a fresh clone lacks them and the migration would fail with
# "unable to open database file". Empty = stack default.
RUNTIME_DIRS=""
COMPOSER_FLAGS="--no-dev --no-interaction --prefer-dist"
# Python virtualenv (stack python-nginx). VENV_PATH is relative to TARGET_PATH
# unless absolute: keep it OUTSIDE the tree if you do not want "git reset --hard"
# to wipe it at every deploy. VENV_REQUIREMENTS is the file pip installs from;
# VENV_PYTHON is the interpreter used to CREATE the venv (not the one inside it).
VENV_PATH=".venv"
VENV_PYTHON="python3"
VENV_REQUIREMENTS="requirements.txt"
VENV_PIP_FLAGS="--upgrade --disable-pip-version-check"
NGINX_VHOST=""
SEND_EMAIL_BIN="/usr/local/sbin/send-deploy-email"
# ── Post-install commands (bare) ──────────────────────────────────────────────
# Commands run inside TARGET_PATH after composer, in order: migrations, cache
# warmup, asset build, … Every project defines what it needs in the config — the
# script makes NO assumption (e.g. the DB migration lives here, not as a toggle):
#     POST_INSTALL=(
#       "db: php artisan migrate --force"
#       "php artisan config:cache"
#     )
POST_INSTALL=()
# ── Verification commands (bare) ──────────────────────────────────────────────
# Run inside TARGET_PATH AFTER permissions, as TARGET_USER (the web-server user)
# — so they check exactly what the running app will see (e.g. that storage/ is
# writable by www-data, not by root). A failing VERIFY command aborts the deploy.
#     VERIFY=( "php tools/testenv.php --no-mail" )
VERIFY=()

# --- docker mode ---
# PROJECT_ROOT is where the repo lives: the compose file, the .env and the git
# checkout are resolved from it. It MUST be set explicitly in the .ddep (as
# TARGET_PATH is in bare mode) — v1 guessed it as "3 levels above the script",
# which silently resolved to / when the tool was installed centrally.
PROJECT_ROOT=""
COMPOSE_FILE="docker-compose.yml"   # absolute, or relative to PROJECT_ROOT
COMPOSE_PROJECT_NAME=""             # -p of compose (default: compose's own)
SERVICE="app"                       # main service (exec target for POST_UP/health)
ENV_FILE=".env"                     # absolute, or relative to PROJECT_ROOT
ENV_FILE_REQUIRED="yes"             # "no" if the compose needs no env file
DOCKER_NETWORK=""                   # external network, created when missing
DO_GIT_PULL="yes"                   # can be turned off by the config or --no-git
DO_BUILD="yes"                      # image build (off with --no-build)
BUILD_ARGS=""                       # extra args for 'compose build'
UP_FLAGS="-d"                       # flags for 'compose up'
PRUNE_AFTER="no"                    # 'docker image prune -f' at the end
# ── POST_UP: commands run IN the container after 'up', in order ───────────────
# Each is run with `docker compose exec -T <SERVICE> sh -lc '<cmd>'`. Prefix with
# "db:" the ones that touch the database: --no-db skips exactly those.
POST_UP=()
# ── HEALTHCHECK: checks after POST_UP ─────────────────────────────────────────
# Run in the container with `exec -T`; a failure aborts (and rolls back).
HEALTHCHECK=()
# ── HTTP_CHECK: checks from OUTSIDE the container ─────────────────────────────
# URLs fetched from the host after the container checks: they prove the service
# is reachable through the published port / reverse proxy, which an in-container
# check cannot. Each entry is "<url>" or "<url> <expected-status>" (default 200).
#     HTTP_CHECK=( "http://127.0.0.1:8080/up" "https://app.example.com/ 200" )
HTTP_CHECK=()
HTTP_CHECK_RETRIES="10"             # attempts per URL (the app may still boot)
HTTP_CHECK_DELAY="3"                # seconds between attempts

# shellcheck source=/dev/null
log "Loading config: $CONF_FILE"
source "$CONF_FILE"

# Refuse to run a config that asks for a newer tool: it would fail later, in
# the middle of a deploy, instead of here where nothing has been touched yet.
if [[ -n "$MIN_DEPLOYER_VERSION" ]] && ver_lt "$DEPLOYER_VERSION" "$MIN_DEPLOYER_VERSION"; then
  die "$CONF_FILE requires deployer >= $MIN_DEPLOYER_VERSION, but this is $DEPLOYER_VERSION.
  Fix: update the tool with '$0 --update', or lower MIN_DEPLOYER_VERSION if the
  config does not actually use anything newer."
fi

# CLI flags win over the config's own toggles.
[[ "$SKIP_BUILD" == "yes" ]] && DO_BUILD="no"
[[ "$SKIP_GIT"   == "yes" ]] && DO_GIT_PULL="no"
[[ -n "$ROLLBACK_ON_FAIL" ]] && ROLLBACK="$ROLLBACK_ON_FAIL"

# A .dep may declare MODE explicitly; the extension is the default.
case "${MODE:-}" in
  bare|docker) ;;
  *) die "invalid MODE '$MODE' in $CONF_FILE (supported: bare, docker)" ;;
esac

run() {   # execute, or just print under --dry-run
  if [[ "$DRY_RUN" == "yes" ]]; then log "  (dry-run) $*"; return 0; fi
  "$@"
}

# ── Stack profiles (bare mode) ────────────────────────────────────────────────
# Each stack sets the DEFAULT step toggles and writable dirs for a class of
# project. Anything the config set explicitly is preserved (only empty values are
# filled). To add a stack, add a case here — nothing else in the script changes.
apply_stack_defaults() {
  # $1 = variable name, $2 = default, used only when the current value is empty.
  _def() { local -n _ref="$1"; [[ -z "${_ref}" ]] && _ref="$2" || true; }
  local stack_dirs="" stack_runtime=""
  case "$STACK" in
    php-nginx)
      _def DO_COMPOSER "yes"
      _def DO_VENV "no"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "yes"
      _def DO_EMAIL "no"
      stack_dirs="storage vendor"
      stack_runtime="storage storage/sessions storage/packages"
      ;;
    php-laravel)           # Laravel app served by nginx + PHP-FPM. Like php-nginx
                           # (composer, permissions, nginx) but with Laravel's own
                           # writable/runtime layout: the framework writes to
                           # storage/ (logs, cache, compiled views, file sessions)
                           # and to bootstrap/cache (config/route/view caches). Those
                           # dirs are git-ignored, so a fresh clone lacks them and the
                           # first `php artisan` (migrate / config:cache) fails until
                           # they exist and are owned by the web user. vendor/ is
                           # populated by composer as root and NOT written at runtime,
                           # so it is deliberately left out of WRITABLE_DIRS.
                           # POST_INSTALL/VERIFY (npm build, migrate --force, *:cache,
                           # storage:link, migrate:status) live in the config.
      _def DO_COMPOSER "yes"
      _def DO_VENV "no"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "yes"
      _def DO_EMAIL "no"
      stack_dirs="storage bootstrap/cache"
      stack_runtime="storage storage/framework storage/framework/cache storage/framework/sessions storage/framework/views storage/logs bootstrap/cache"
      ;;
    static-nginx)          # plain static site served by nginx: no build steps
      _def DO_COMPOSER "no"
      _def DO_VENV "no"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "yes"
      _def DO_EMAIL "no"
      stack_dirs=""
      stack_runtime=""
      ;;
    node-spring-nginx)     # SvelteKit (adapter-node) frontend + Spring Boot service(s)
                           # behind an nginx reverse proxy. No PHP/composer: the
                           # build (npm/maven) and the systemd service restarts live
                           # in POST_INSTALL; nginx only reverse-proxies + is reloaded.
                           # Artifacts (frontend/build, */target/*.jar) are read by
                           # the app's systemd unit user, so no app-writable repo dir
                           # is needed by default (add via WRITABLE_DIRS if required).
      _def DO_COMPOSER "no"
      _def DO_VENV "no"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "yes"
      _def DO_EMAIL "no"
      stack_dirs=""
      stack_runtime=""
      ;;
    python-nginx)          # Python service (FastAPI/uvicorn, Flask, …) run by its
                           # own systemd unit, behind an nginx reverse proxy. No
                           # PHP/composer: the virtualenv, the unit and the restart
                           # live in POST_INSTALL; nginx only reverse-proxies + is
                           # reloaded.
                           #
                           # NO writable dir in the repo BY DEFAULT, and that is the
                           # point of this stack: a Python project keeps its state in
                           # a directory the service writes to (SQLite, uploads,
                           # caches), and if that directory lives inside TARGET_PATH
                           # the `git reset --hard` above silently reverts it on every
                           # deploy — worse when the file is *tracked*, because then
                           # git actively restores the committed copy over live data.
                           # Keep the state OUTSIDE the tree and symlink it in, or
                           # list it in WRITABLE_DIRS only if it is genuinely
                           # git-ignored and disposable.
                           #
                           # DO_VENV is the one step this stack turns ON: the
                           # virtualenv is to a Python project what composer is to
                           # a PHP one, and every project was re-implementing it by
                           # hand in POST_INSTALL. VENV_PATH defaults to .venv
                           # inside the tree, which `git reset --hard` leaves alone
                           # only because it is git-ignored — point it outside the
                           # tree if yours is not.
      _def DO_COMPOSER "no"
      _def DO_VENV "yes"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "yes"
      _def DO_EMAIL "no"
      stack_dirs=""
      stack_runtime=""
      ;;
    none|custom)           # no stack assumptions: rely entirely on the config
      _def DO_COMPOSER "no"
      _def DO_VENV "no"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "no"
      _def DO_EMAIL "no"
      stack_dirs=""
      stack_runtime=""
      ;;
    *)
      die "unknown STACK '$STACK' in $CONF_FILE (supported: php-nginx, php-laravel, static-nginx, node-spring-nginx, python-nginx, none)"
      ;;
  esac
  # Writable dirs: the config's WRITABLE_DIRS overrides the stack default
  # entirely; WRITABLE_DIRS_EXTRA is always appended.
  [[ -z "$WRITABLE_DIRS" ]] && WRITABLE_DIRS="$stack_dirs"
  WRITABLE_DIRS="$(echo "$WRITABLE_DIRS $WRITABLE_DIRS_EXTRA" | xargs)"
  # Runtime dirs default to the stack's (git-ignored, so must be created).
  [[ -z "$RUNTIME_DIRS" ]] && RUNTIME_DIRS="$stack_runtime"
  RUNTIME_DIRS="$(echo "$RUNTIME_DIRS" | xargs)"
}

# ── Validate required config, per mode ────────────────────────────────────────
if [[ "$MODE" == "bare" ]]; then
  apply_stack_defaults
  [[ -n "$REPO_SSH_URL" ]] || die "REPO_SSH_URL must be set in $CONF_FILE
  Fix: set it to the repository to publish, e.g. git@github.com:org/repo.git"
  [[ -n "$TARGET_PATH" ]] || die "TARGET_PATH must be set in $CONF_FILE
  Fix: set it to the absolute path the project is deployed to, e.g. /opt/www/progetto"
  REPO_DIR="$TARGET_PATH"
else
  [[ -n "$SERVICE" ]] || die "SERVICE must be set in $CONF_FILE
  Fix: set it to the compose service POST_UP/HEALTHCHECK run in, e.g. app"
  # PROJECT_ROOT is mandatory: guessing it is what made v1 fragile.
  [[ -n "$PROJECT_ROOT" ]] || die "PROJECT_ROOT must be set in $CONF_FILE (absolute path to the project checkout — it is where COMPOSE_FILE, ENV_FILE and the git checkout are resolved from)"
  [[ "$PROJECT_ROOT" == /* ]] || die "PROJECT_ROOT must be an absolute path (got '$PROJECT_ROOT') in $CONF_FILE"
  REPO_DIR="$PROJECT_ROOT"
  # Relative COMPOSE_FILE/ENV_FILE are resolved against PROJECT_ROOT.
  resolve() { case "$1" in /*) echo "$1" ;; *) echo "$PROJECT_ROOT/$1" ;; esac; }
  COMPOSE_FILE_ABS="$(resolve "$COMPOSE_FILE")"
  ENV_FILE_ABS="$(resolve "$ENV_FILE")"
fi

# ── Deploy state (rollback + history) ─────────────────────────────────────────
# One line per deploy, appended after a SUCCESSFUL one:
#     <iso-timestamp> <commit> <branch> <mode>
# The rollback target is the commit of the previous successful deploy, so the
# history is the audit trail and the rollback source at once.
STATE_FILE="$STATE_DIR/$PROJECT.history"

state_init() {
  [[ "$DRY_RUN" == "yes" ]] && return 0
  mkdir -p "$STATE_DIR" 2>/dev/null || { err "cannot create state dir $STATE_DIR — rollback history disabled"; return 1; }
  # The history records what is deployed where: not secret, but not public either.
  chmod 700 "$STATE_DIR" 2>/dev/null || true
  return 0
}

state_record() {   # $1 = commit
  local commit="$1"
  [[ "$DRY_RUN" == "yes" ]] && { log "(dry-run) would record deploy of $commit"; return 0; }
  state_init || return 0
  local rev=""
  [[ -n "$CONF_REVISION" ]] && rev=" rev.$CONF_REVISION"
  printf '%s %s %s %s%s\n' "$(date +'%FT%T%z')" "$commit" "$BRANCH" "$MODE" "$rev" >>"$STATE_FILE"
  # Trim to the last KEEP_HISTORY entries.
  if [[ "$KEEP_HISTORY" =~ ^[0-9]+$ ]] && [[ "$KEEP_HISTORY" -gt 0 ]]; then
    local n; n="$(wc -l <"$STATE_FILE" 2>/dev/null || echo 0)"
    if [[ "$n" -gt "$KEEP_HISTORY" ]]; then
      tail -n "$KEEP_HISTORY" "$STATE_FILE" >"$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
    fi
  fi
}

state_last_commit() {   # commit of the most recent successful deploy
  [[ -f "$STATE_FILE" ]] || return 1
  awk 'NF>=2 {c=$2} END {if (c) print c}' "$STATE_FILE"
}

state_prev_commit() {   # commit of the deploy before the most recent one
  [[ -f "$STATE_FILE" ]] || return 1
  awk 'NF>=2 {p=c; c=$2} END {if (p) print p}' "$STATE_FILE"
}

show_history() {
  if [[ ! -s "$STATE_FILE" ]]; then
    log "No deploy history for '$PROJECT' yet ($STATE_FILE)"
    return 0
  fi
  log "Deploy history of '$PROJECT' (most recent last):"
  # 'rev' takes the optional 5th field; lines written before it existed simply
  # leave it empty, so an old history file still prints correctly.
  local ts commit branch mode rev subject n=0
  while read -r ts commit branch mode rev; do
    [[ -n "${commit:-}" ]] || continue
    n=$((n + 1))
    subject="$(git -C "$REPO_DIR" log -1 --format=%s "$commit" 2>/dev/null || echo '')"
    log "  $ts  $commit  ${branch:-?}  ${mode:-?}${rev:+  $rev}${subject:+  — $subject}"
  done <"$STATE_FILE"
  local prev; prev="$(state_prev_commit || true)"
  [[ -n "$prev" ]] && log "  --rollback target: $prev" || log "  (only one deploy recorded — nothing to roll back to)"
}

# ── Git checkout (shared by both modes) ───────────────────────────────────────
# In bare mode the repo is cloned into TARGET_PATH; in docker mode PROJECT_ROOT
# is expected to be an existing checkout (the compose file lives in it), but a
# clone is done too when REPO_SSH_URL is set and the dir is empty.
git_checkout() {   # $1 = ref to check out ("" = origin/$BRANCH)
  local ref="${1:-}"

  if [[ -n "$REPO_SSH_KEY" ]]; then
    [[ -f "$REPO_SSH_KEY" ]] || die "SSH key not found: $REPO_SSH_KEY"
    export GIT_SSH_COMMAND="ssh -i '$REPO_SSH_KEY' -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
  fi

  run git config --global --add safe.directory "$REPO_DIR" >/dev/null 2>&1 || true

  if [[ -d "$REPO_DIR/.git" ]]; then
    if [[ -n "$ref" ]]; then
      log "Checking out $ref in $REPO_DIR"
      run git -C "$REPO_DIR" reset --hard "$ref"
    else
      log "Repository present: updating in $REPO_DIR"
      [[ -n "$REPO_SSH_URL" ]] && run git -C "$REPO_DIR" remote set-url origin "$REPO_SSH_URL"
      run git -C "$REPO_DIR" fetch --prune origin
      run git -C "$REPO_DIR" checkout "$BRANCH"
      run git -C "$REPO_DIR" reset --hard "origin/$BRANCH"
    fi
  elif [[ -n "$REPO_SSH_URL" ]]; then
    log "Cloning repository into $REPO_DIR"
    run mkdir -p "$(dirname "$REPO_DIR")"
    run git clone --branch "$BRANCH" "$REPO_SSH_URL" "$REPO_DIR"
    # A rollback into a fresh clone: land on the requested commit, not the tip.
    # Note the explicit `if`: a bare `[[ … ]] && …` as the last statement would
    # make this function return 1 whenever $ref is empty, and `set -e` would
    # abort the deploy right after a perfectly good clone.
    if [[ -n "$ref" ]]; then
      run git -C "$REPO_DIR" reset --hard "$ref"
    fi
  else
    die "$REPO_DIR is not a git repository and REPO_SSH_URL is not set in $CONF_FILE"
  fi
  return 0
}

# ── --init: first local checkout, and nothing else ────────────────────────────
# A deploy clones too when the tree is missing, but then goes straight on to
# composer, POST_INSTALL, migrations and the nginx reload. --init stops after the
# clone, so the code can be inspected — and vhost/unit/.env put in place — before
# anything is executed against it. Idempotent: an existing checkout is reported
# and exits 0, so it is safe in a provisioning script that runs more than once.
# ── --checkout: bring the code up to date, and nothing else ───────────────────
# --init clones, but only when the tree is missing: on an existing checkout it
# does nothing. --checkout is the other half — it moves an existing tree to the
# tip of BRANCH (or clones it if absent) and stops there.
#
# Useful to stage the code before a maintenance window, to inspect what is about
# to be published, or to re-align a tree that was edited by hand.
#
# Like --init, it is NOT recorded in the deploy history: nothing has been built
# or migrated, so --rollback must not treat it as a target. And a failure here
# triggers no rollback — there is no half-deployed state to undo.
# ── --env-refresh: rebuild the .env files from their examples ─────────────────
# When an example gains a key, every environment needs that key added — by hand,
# everywhere, without dropping the values already in use. This rebuilds each
# .env with the STRUCTURE of its example (keys, order, comments) and the VALUES
# of the existing .env.
#
# The files are read line by line and never sourced: an .env holds secrets and
# arbitrary text, and sourcing it would execute it as root. Values are copied
# verbatim — quoting, spaces and '#' inside a value are preserved as written.

# Echo the value of $2 in file $1, or fail. Only KEY=... lines count, so a '#'
# comment mentioning a key is not mistaken for an assignment.
env_value_of() {   # file key
  local line
  line="$(grep -m1 -E "^[[:space:]]*(export[[:space:]]+)?$2[[:space:]]*=" "$1" 2>/dev/null)" || return 1
  [[ -n "$line" ]] || return 1
  line="${line#"${line%%[![:space:]]*}"}"     # strip leading blanks
  line="${line#export }"
  line="${line#"${line%%[![:space:]]*}"}"
  printf '%s' "${line#*=}"
  return 0
}

# Rebuild ONE .env from ONE example. Echoes a one-line summary, returns 1 on
# write failure.
env_refresh_one() {   # example dst
  local ex="$1" dst="$2"
  local line key val kept=0 added=0 out=""
  local -a new_keys=() dropped=()

  while IFS= read -r line || [[ -n "$line" ]]; do
    # Keep comments and blank lines exactly as the example has them: they are
    # the documentation of the file.
    if [[ ! "$line" =~ ^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*[[:space:]]*= ]]; then
      out="$out$line"$'\n'; continue
    fi
    key="${line#"${line%%[![:space:]]*}"}"; key="${key#export }"
    key="${key%%=*}"; key="${key%"${key##*[![:space:]]}"}"
    new_keys+=("$key")

    if [[ -f "$dst" ]] && val="$(env_value_of "$dst" "$key")"; then
      out="$out$key=$val"$'\n'; kept=$((kept + 1))
    else
      out="$out$line"$'\n'; added=$((added + 1))   # example's placeholder
    fi
  done <"$ex"

  # Keys the old file had and the example no longer declares.
  if [[ -f "$dst" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*[[:space:]]*= ]] || continue
      key="${line#"${line%%[![:space:]]*}"}"; key="${key#export }"
      key="${key%%=*}"; key="${key%"${key##*[![:space:]]}"}"
      [[ " ${new_keys[*]} " == *" $key "* ]] || dropped+=("$key")
    done <"$dst"
  fi

  log "  ${dst#"$REPO_DIR"/}  <-  ${ex#"$REPO_DIR"/}"
  if [[ ! -f "$dst" ]]; then
    log "    no .env yet: created from the example ($added key(s) to fill in)"
  else
    log "    $kept value(s) carried over, $added key(s) new (example's default)"
  fi
  if [[ ${#dropped[@]} -gt 0 ]]; then
    err "    ${#dropped[@]} key(s) no longer in the example, DROPPED: ${dropped[*]}"
    err "    They stay in the timestamped backup written below."
  fi

  if [[ "$DRY_RUN" == "yes" ]]; then
    log "    (dry-run) would write $dst"
    return 0
  fi

  if [[ -f "$dst" ]]; then
    local stamp; stamp="$(date +'%Y-%m-%dT%H-%M-%S')"
    cp -p "$dst" "$dst.$stamp.bak" || { err "cannot back up $dst"; return 1; }
    cp -p "$dst" "$dst.bak"        || { err "cannot back up $dst"; return 1; }
    log "    backup: $(basename "$dst").$stamp.bak (and .bak)"
  fi
  printf '%s' "$out" >"$dst" || { err "cannot write $dst"; return 1; }
  # An .env holds secrets: never leave it world-readable.
  chmod 600 "$dst" 2>/dev/null || true
  log "    written (mode 600)"
  return 0
}

env_refresh() {
  log "=== ENV-REFRESH of '$PROJECT' ($MODE) ==="
  [[ -d "$REPO_DIR" ]] || die "$REPO_DIR does not exist.
  Fix: check out the project first ('$0 $PROJECT --init')."

  local -a examples=()
  local f
  while IFS= read -r f; do
    [[ -n "$f" ]] && examples+=("$f")
  done < <(find "$REPO_DIR" \
             \( -name node_modules -o -name .git -o -name vendor -o -name target \) -prune -o \
             \( -name ".env-example" -o -name ".env.example" \
                -o -name "*.env-example" -o -name "*.env.example" \) -print 2>/dev/null | sort)

  if [[ ${#examples[@]} -eq 0 ]]; then
    err "no .env example found under $REPO_DIR"
    err "  Looked for: .env-example, .env.example, *.env-example, *.env.example"
    return 1
  fi

  log "Found ${#examples[@]} example(s)"
  echo

  local dst ok_n=0 fail_n=0
  for f in "${examples[@]}"; do
    # The .env sits next to its example, with the -example/.example suffix off.
    dst="${f%-example}"; dst="${dst%.example}"
    if env_refresh_one "$f" "$dst"; then ok_n=$((ok_n + 1)); else fail_n=$((fail_n + 1)); fi
    echo
  done

  log "=== Env-refresh: $ok_n file(s) rebuilt, $fail_n failed ==="
  log "Values were carried over as written; review the new keys before deploying."
  [[ "$fail_n" -gt 0 ]] && return 1
  return 0
}

checkout_only() {
  log "=== CHECKOUT of '$PROJECT' ($MODE) ==="

  local before="unknown"
  if [[ -d "$REPO_DIR/.git" ]]; then
    before="$(current_commit)"
    log "Currently at: $before (branch $(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?'))"
  else
    [[ -n "$REPO_SSH_URL" ]] \
      || die "$REPO_DIR is not a git repository and REPO_SSH_URL is not set in $CONF_FILE.
  Fix: set REPO_SSH_URL, or run '$0 $PROJECT --init' first."
    log "No checkout yet in $REPO_DIR — cloning"
  fi

  # Same code path the deploy uses, so the result is identical to what a deploy
  # would have checked out.
  git_checkout ""

  if [[ "$DRY_RUN" == "yes" ]]; then
    log "(dry-run) the working tree was not touched"
    return 0
  fi

  local after; after="$(current_commit)"
  if [[ "$before" == "$after" ]]; then
    log "Already at $after — nothing changed"
  else
    log "Updated: $before -> $after"
  fi

  echo
  log "NOTHING was deployed: no composer, no virtualenv, no POST_INSTALL,"
  log "  no migrations, no nginx reload — and nothing recorded in the history."
  log "Publish it with:"
  log "  $0 $PROJECT --dry-run     # validate config and pre-flight"
  log "  $0 $PROJECT --no-git      # deploy the code already on disk"
  return 0
}

init_repo() {
  log "=== INIT of '$PROJECT' ($MODE) ==="

  if [[ -d "$REPO_DIR/.git" ]]; then
    local head branch
    head="$(git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo '?')"
    branch="$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"
    log "Already initialised: $REPO_DIR is a git repository (branch $branch, $head)"
    log "  Nothing cloned. Make sure the environment is configured (project config,"
    log "  vhost / systemd unit or .env), then deploy with:"
    log "    $0 $PROJECT --dry-run     # validate config and pre-flight"
    log "    $0 $PROJECT               # deploy"
    return 0
  fi

  # A non-empty directory that is not a checkout is not something to clone into:
  # git would refuse anyway, but the error is clearer here.
  if [[ -d "$REPO_DIR" ]] && [[ -n "$(ls -A "$REPO_DIR" 2>/dev/null)" ]]; then
    die "$REPO_DIR exists and is not empty, but is not a git repository.
  Fix: move or remove it, or point TARGET_PATH/PROJECT_ROOT elsewhere in $CONF_FILE."
  fi

  [[ -n "$REPO_SSH_URL" ]] \
    || die "REPO_SSH_URL is not set in $CONF_FILE — nothing to clone.
  Fix: set REPO_SSH_URL to the repository to check out (e.g. git@github.com:org/repo.git)."

  log "Cloning $REPO_SSH_URL (branch $BRANCH)"
  log "  into $REPO_DIR"
  git_checkout ""

  if [[ "$DRY_RUN" == "yes" ]]; then
    log "(dry-run) nothing was cloned"
    return 0
  fi

  local head
  head="$(current_commit)"
  log "Checked out $head"
  log "=== Init of '$PROJECT' completed — the code is on disk, NOTHING was deployed ==="
  # Deliberately NOT recorded in the history: nothing has been published, so
  # --rollback must not treat this as a deploy to go back to.
  echo
  log "ACTION REQUIRED — the environment is not configured yet."
  log "Set up the configuration below, then RE-RUN this tool to deploy:"
  echo
  if [[ "$MODE" == "bare" ]]; then
    log "  1. Review the project config:  $CONF_FILE"
    # Say what is actually missing, rather than asserting it blindly: a config
    # that already declares its steps must not be reported as incomplete.
    # `|| true`: under `set -e` a false [[ ]] as the last statement of a branch
    # would abort the run right after a perfectly good clone.
    [[ ${#POST_INSTALL[@]} -eq 0 ]] && log "       POST_INSTALL is empty: no build/migration step will run" || true
    [[ ${#VERIFY[@]}       -eq 0 ]] && log "       VERIFY is empty: nothing will check the app as $TARGET_USER" || true
    [[ ${#HTTP_CHECK[@]}   -eq 0 ]] && log "       HTTP_CHECK is empty: the deploy will not prove the site answers" || true
    log "  2. Install the nginx vhost (document root, PHP-FPM socket) and any"
    log "     systemd unit the project needs — the deploy reloads them, it does"
    log "     not write them."
    [[ -n "$NGINX_VHOST" ]] && log "     Expected vhost: $NGINX_VHOST" || true
    log "  3. Create whatever the app reads at runtime but git does not carry"
    log "     (.env, secrets, state directories outside the tree)."
  else
    log "  1. Review the project config:  $CONF_FILE"
    [[ ${#POST_UP[@]}     -eq 0 ]] && log "       POST_UP is empty: no migration/cache step will run in the container" || true
    [[ ${#HEALTHCHECK[@]} -eq 0 ]] && log "       HEALTHCHECK is empty: nothing will check the app inside the container" || true
    [[ ${#HTTP_CHECK[@]}  -eq 0 ]] && log "       HTTP_CHECK is empty: the deploy will not prove the service answers" || true
    log "  2. Create the env file the compose stack needs: $ENV_FILE_ABS"
    [[ "$ENV_FILE_REQUIRED" != "yes" ]] && log "       (ENV_FILE_REQUIRED=\"no\": skip it if the compose does not need one)" || true
    log "  3. Check that $COMPOSE_FILE_ABS is the compose file you expect"
    [[ -n "$DOCKER_NETWORK" ]] && log "  3b. External network '$DOCKER_NETWORK' will be created if missing" || true
  fi
  echo
  log "Then re-run, in this order:"
  log "  $0 $PROJECT --dry-run     # validate config and pre-flight, change nothing"
  log "  $0 $PROJECT --no-db       # first deploy, leaving the database untouched"
  log "  $0 $PROJECT               # full deploy"
  return 0
}

# ── Project-side config drift ─────────────────────────────────────────────────
# A project may version its own config next to the code (see the guide: the
# canonical spot is tools/devops/.deps/<project>.dep). The copy actually being
# used lives on the server, in CONF_DIR — the two can drift apart, and the
# server's copy silently going stale is exactly the kind of thing nobody
# notices until a deploy behaves oddly.
#
# After the checkout, compare CONF_REVISION of the two and warn on a mismatch.
# Only a warning: the config in CONF_DIR is deliberately the one in charge (it
# holds server-specific paths and keys), so this never blocks a deploy.
check_project_conf_revision() {
  [[ -d "$REPO_DIR/tools" ]] || return 0

  local ext="dep"
  [[ "$MODE" == "docker" ]] && ext="ddep"

  # Canonical spot first, then the variants that are natural to write.
  local d found=""
  for d in "tools/devops/.deps" "tools/devops/deps" "tools/.deps" "tools/deps"; do
    if [[ -f "$REPO_DIR/$d/$PROJECT.$ext" ]]; then
      found="$REPO_DIR/$d/$PROJECT.$ext"
      break
    fi
  done
  [[ -n "$found" ]] || return 0

  local theirs mine
  theirs="$(conf_declared_revision "$found")"
  mine="$CONF_REVISION"

  log "Project config found: ${found#"$REPO_DIR"/}"
  if [[ -z "$theirs" && -z "$mine" ]]; then
    log "  (neither declares CONF_REVISION — cannot compare)"
  elif [[ "$theirs" == "$mine" ]]; then
    log "  revision matches the config in use (rev. ${mine:-<none>})"
  else
    err "  CONFIG REVISION MISMATCH — the config on this server may be stale."
    err "    in use     : $CONF_FILE  ->  rev. ${mine:-<none declared>}"
    err "    in project : ${found#"$REPO_DIR"/}  ->  rev. ${theirs:-<none declared>}"
    err "    The deploy continues with the config in use. Review the differences and"
    err "    align it if the project's copy is the newer one:"
    err "      diff '$CONF_FILE' '$found'"
  fi
  return 0
}


current_commit() {
  git -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo "unknown"
}

# ── Rollback ──────────────────────────────────────────────────────────────────
# A deploy is not atomic: the code is replaced in-place and then the post-install
# steps run. When a step fails the tree is already new, so we restore the commit
# that was live before this run and re-apply whatever makes it serve again
# (ROLLBACK_CMDS, or a sensible per-mode default). ROLLBACK_DONE guards against
# rolling back twice (a failure inside the rollback itself).
ROLLBACK_DONE="no"
PRE_DEPLOY_COMMIT=""
# Index in POST_INSTALL/POST_UP of the command that failed, so the default
# rollback re-runs the ones BEFORE it and never the broken one itself.
FAILED_STEP_INDEX="-1"

rollback_to() {   # $1 = commit, $2 = reason
  local target="$1" reason="${2:-}"
  [[ "$ROLLBACK_DONE" == "yes" ]] && return 0
  ROLLBACK_DONE="yes"

  err "──────────────────────────────────────────────────────────────"
  err "ROLLBACK to $target${reason:+  (reason: $reason)}"
  err "──────────────────────────────────────────────────────────────"

  if ! git -C "$REPO_DIR" rev-parse --verify --quiet "$target^{commit}" >/dev/null 2>&1; then
    err "rollback target '$target' is not a commit in $REPO_DIR — NOT rolling back."
    err "  Fix by hand: git -C '$REPO_DIR' reset --hard <good-commit', then re-run the deploy."
    return 1
  fi

  if ! run git -C "$REPO_DIR" reset --hard "$target"; then
    err "could not restore $target — the tree is left as the failed deploy made it."
    err "  Fix by hand: git -C '$REPO_DIR' reset --hard $target"
    return 1
  fi
  log "Code restored to $target"

  # Re-apply what makes the restored code live again.
  local -a cmds=()
  if [[ "${#ROLLBACK_CMDS[@]}" -gt 0 ]]; then
    cmds=("${ROLLBACK_CMDS[@]}")
    log "Re-applying ROLLBACK_CMDS (${#cmds[@]} command(s))"
  elif [[ "$MODE" == "bare" ]]; then
    # Default: the post-install commands that had already SUCCEEDED this run,
    # re-applied against the restored code (asset build, cache warmup, …).
    # Deliberately excluded:
    #  - the command that just failed, and everything after it: re-running the
    #    broken step would only fail again and mask the rollback's own result;
    #  - the 'db:' ones: a migration is not undone by re-running it, and rolling
    #    the schema back is project-specific — put that in ROLLBACK_CMDS.
    local entry c i=0
    for entry in "${POST_INSTALL[@]:-}"; do
      [[ "$FAILED_STEP_INDEX" -ge 0 && "$i" -ge "$FAILED_STEP_INDEX" ]] && break
      i=$((i + 1))
      [[ -z "$entry" ]] && continue
      cmd_is_db "$entry" && continue
      c="$(cmd_strip "$entry")"
      [[ -n "$c" ]] && cmds+=("$c")
    done
    if [[ "${#cmds[@]}" -gt 0 ]]; then
      log "Re-applying the ${#cmds[@]} non-db POST_INSTALL command(s) that had succeeded"
    else
      log "No POST_INSTALL command to re-apply (set ROLLBACK_CMDS in $CONF_FILE if the restored code needs one)"
    fi
  fi

  local failed=0 cmd
  if [[ "$MODE" == "bare" ]]; then
    for cmd in "${cmds[@]:-}"; do
      [[ -z "$cmd" ]] && continue
      log "  \$ $cmd"
      if [[ "$DRY_RUN" == "yes" ]]; then continue; fi
      ( cd "$REPO_DIR" && eval "$cmd" ) || { err "  rollback command failed: $cmd"; failed=1; }
    done
    # Reload nginx so it serves the restored tree (config is unchanged, so a
    # failure here is the service's problem, not ours).
    if [[ "$DO_NGINX" == "yes" && "$DRY_RUN" != "yes" ]]; then
      ${NGINX_SUDO:-} nginx -t >/dev/null 2>&1 && ${NGINX_SUDO:-} systemctl reload nginx >/dev/null 2>&1 \
        && log "nginx reloaded" || err "could not reload nginx after the rollback — do it by hand."
    fi
  else
    # Docker: the running containers still hold the FAILED image, so the stack is
    # always rebuilt from the restored sources and brought back up — only then can
    # ROLLBACK_CMDS run inside a container that has the previous code.
    log "Rebuilding and restarting the containers from $target"
    if [[ "$DRY_RUN" != "yes" ]]; then
      # shellcheck disable=SC2086
      dc build $BUILD_ARGS || { err "  rollback build failed"; failed=1; }
      # shellcheck disable=SC2086
      dc up $UP_FLAGS || { err "  rollback up failed"; failed=1; }
    fi
    if [[ "${#cmds[@]}" -gt 0 && "$failed" -eq 0 ]]; then
      for cmd in "${cmds[@]}"; do
        [[ -z "$cmd" ]] && continue
        log "  \$ ($SERVICE) $cmd"
        [[ "$DRY_RUN" == "yes" ]] && continue
        dc exec -T "$SERVICE" sh -lc "$cmd" || { err "  rollback command failed: $cmd"; failed=1; }
      done
    elif [[ "${#cmds[@]}" -gt 0 ]]; then
      err "  skipping ROLLBACK_CMDS: the stack did not come back up"
    fi
  fi

  if [[ "$failed" -eq 0 ]]; then
    log "Rollback to $target completed — the previous version is live again."
  else
    err "Rollback to $target completed WITH ERRORS — verify the service by hand."
  fi
  return 0
}

# Called on any failure after the code has been replaced.
fail_and_rollback() {
  local reason="$1"
  if [[ "$ROLLBACK" == "yes" && -n "$PRE_DEPLOY_COMMIT" ]]; then
    rollback_to "$PRE_DEPLOY_COMMIT" "$reason" || true
  elif [[ -n "$PRE_DEPLOY_COMMIT" ]]; then
    err "Automatic rollback disabled (--no-rollback / ROLLBACK=\"no\")."
    err "  The tree is at the FAILED version. Roll back by hand:"
    err "    $0 $PROJECT --rollback        (or: git -C '$REPO_DIR' reset --hard $PRE_DEPLOY_COMMIT)"
  fi
  die "$reason"
}

# =============================================================================
#  MODE: bare — app provisioned on the server (nginx + PHP-FPM / systemd)
# =============================================================================
deploy_bare() {
  local rollback_ref="${1:-}"     # non-empty = we are rolling back to this ref

  log "deployer.sh v$DEPLOYER_VERSION — mode: bare"
  log "Project: $PROJECT (stack: $STACK)"
  log "Config : $CONF_FILE${CONF_REVISION:+  (rev. $CONF_REVISION)}"
  log "Target : $TARGET_PATH  (branch: $BRANCH, owner: $TARGET_USER:$TARGET_GROUP)"
  log "Writable dirs: ${WRITABLE_DIRS:-<none>}"
  log "Post-install: ${#POST_INSTALL[@]} command(s)$(db_selection_note "${POST_INSTALL[@]:-}")"
  log "Verify: ${#VERIFY[@]} command(s) (as $TARGET_USER)"
  log "Rollback on failure: $ROLLBACK"

  # ── Privilege / permission pre-flight ───────────────────────────────────────
  # Deploy touches root-only operations: chown to www-data, chmod across the tree,
  # writing under /opt, `nginx -t` and `systemctl reload`. When run under sudo we
  # verify *up front* that every one of those will actually be permitted, so the
  # run fails cleanly before it half-applies instead of dying mid-way.
  IS_ROOT="no"
  [[ "$(id -u)" -eq 0 ]] && IS_ROOT="yes"

  if [[ "$IS_ROOT" == "yes" ]]; then
    log "Running as root (uid 0) — verifying permission prerequisites"
    local PREFLIGHT_ERRORS=0
    pf_fail() { err "  ✗ $*"; PREFLIGHT_ERRORS=$((PREFLIGHT_ERRORS + 1)); }
    pf_ok()   { log "  ✓ $*"; }

    # Permissions are only meaningful if we actually chown/chmod.
    if [[ "$DO_PERMISSIONS" == "yes" ]]; then
      # Target user/group must exist, or chown will fail.
      if id "$TARGET_USER" >/dev/null 2>&1; then
        pf_ok "user '$TARGET_USER' exists"
      else
        pf_fail "target user '$TARGET_USER' does not exist (chown would fail)"
      fi
      if getent group "$TARGET_GROUP" >/dev/null 2>&1; then
        pf_ok "group '$TARGET_GROUP' exists"
      else
        pf_fail "target group '$TARGET_GROUP' does not exist (chown would fail)"
      fi
    fi

    # Parent of TARGET_PATH must be writable so we can clone / create it.
    local TARGET_PARENT anc
    TARGET_PARENT="$(dirname "$TARGET_PATH")"
    if [[ -d "$TARGET_PARENT" ]]; then
      if [[ -w "$TARGET_PARENT" ]]; then
        pf_ok "parent dir writable: $TARGET_PARENT"
      else
        pf_fail "parent dir not writable: $TARGET_PARENT"
      fi
    else
      # We create it later with mkdir -p; check its nearest existing ancestor.
      anc="$TARGET_PARENT"
      while [[ ! -d "$anc" && "$anc" != "/" ]]; do anc="$(dirname "$anc")"; done
      if [[ -w "$anc" ]]; then
        pf_ok "target parent will be created under writable: $anc"
      else
        pf_fail "cannot create $TARGET_PARENT — nearest existing dir not writable: $anc"
      fi
    fi

    # If the target already exists, it (and the dirs we chmod) must be ours to write.
    local d p
    if [[ -e "$TARGET_PATH" ]]; then
      if [[ -w "$TARGET_PATH" ]]; then
        pf_ok "target writable: $TARGET_PATH"
      else
        pf_fail "target exists but is not writable: $TARGET_PATH"
      fi
      if [[ "$DO_PERMISSIONS" == "yes" ]]; then
        for d in $WRITABLE_DIRS; do
          p="$TARGET_PATH/$d"
          [[ -e "$p" ]] || continue
          if [[ -w "$p" ]]; then pf_ok "writable: $p"; else pf_fail "not writable (chmod/chown would fail): $p"; fi
        done
      fi
    fi

    # The state dir must be writable, or we cannot record/roll back.
    if state_init; then
      pf_ok "deploy state dir writable: $STATE_DIR"
    else
      pf_fail "deploy state dir not writable: $STATE_DIR (no rollback history)"
    fi

    # SSH deploy key must be readable and privately-permissioned.
    local key_mode
    if [[ -n "$REPO_SSH_KEY" ]]; then
      if [[ -r "$REPO_SSH_KEY" ]]; then
        key_mode="$(stat -c '%a' "$REPO_SSH_KEY" 2>/dev/null || echo '?')"
        if [[ "$key_mode" == "400" || "$key_mode" == "600" ]]; then
          pf_ok "SSH key readable, mode $key_mode: $REPO_SSH_KEY"
        else
          pf_ok "SSH key readable: $REPO_SSH_KEY (mode $key_mode — ssh may refuse if group/other-readable)"
        fi
      else
        pf_fail "SSH key not readable: $REPO_SSH_KEY"
      fi
    fi

    # Binaries the enabled steps need must be on PATH.
    need_bin() { command -v "$1" >/dev/null 2>&1 && pf_ok "found: $1" || pf_fail "required command not found: $1"; }
    need_bin git
    [[ "$DO_COMPOSER" == "yes" ]] && need_bin composer
    # The venv is created with VENV_PYTHON, so that is the binary that must be on
    # PATH — not the interpreter that ends up inside the venv.
    [[ "$DO_VENV" == "yes" ]] && need_bin "$VENV_PYTHON"
    # Post-install: check the leading binary of each command is on PATH (skipping
    # db-tagged commands when --no-db, since they won't run).
    local entry
    for entry in "${POST_INSTALL[@]:-}"; do
      [[ -z "$entry" ]] && continue
      _lbl="$(cmd_db_label "$entry" || true)"
      [[ -n "$_lbl" ]] && ! cmd_db_selected "$_lbl" && continue
      read -r -a _pi_words <<< "$(cmd_strip "$entry")"
      [[ -n "${_pi_words[0]:-}" ]] && need_bin "${_pi_words[0]}"
    done
    # Verification: check the leading binary of each VERIFY command too.
    for entry in "${VERIFY[@]:-}"; do
      [[ -z "$entry" ]] && continue
      read -r -a _v_words <<< "$entry"
      [[ -n "${_v_words[0]:-}" ]] && need_bin "${_v_words[0]}"
    done
    if [[ "$DO_NGINX" == "yes" ]]; then
      need_bin nginx
      # We reload via systemctl, falling back to `nginx -s reload`. At least one
      # path must be viable, and if the systemd unit exists it must be loadable.
      if command -v systemctl >/dev/null 2>&1; then
        pf_ok "found: systemctl"
        if systemctl list-unit-files nginx.service >/dev/null 2>&1 \
           && systemctl status nginx >/dev/null 2>&1; then
          pf_ok "nginx.service is manageable"
        elif systemctl is-enabled nginx >/dev/null 2>&1; then
          pf_ok "nginx.service present (enabled)"
        else
          # Not fatal: `nginx -s reload` fallback can still work.
          err "  ! nginx.service not clearly manageable — will fall back to 'nginx -s reload' if needed"
          err "    Fix: ensure the unit exists ('systemctl status nginx'); unmask/enable with 'systemctl unmask nginx && systemctl enable --now nginx'."
        fi
      else
        err "  ! systemctl not found — nginx will be reloaded via 'nginx -s reload'"
      fi
    fi
    [[ "$DO_PERMISSIONS" == "yes" ]] && { need_bin chown; need_bin chmod; need_bin find; }

    if [[ "$PREFLIGHT_ERRORS" -gt 0 ]]; then
      die "permission pre-flight failed with $PREFLIGHT_ERRORS problem(s) — aborting before any change"
    fi
    log "Permission pre-flight passed"
  else
    # Not root: only warn about the steps that will need privileges.
    local NEEDS_ROOT=() r
    [[ "$DO_PERMISSIONS" == "yes" ]] && NEEDS_ROOT+=("chown/chmod to $TARGET_USER:$TARGET_GROUP")
    [[ "$DO_NGINX"       == "yes" ]] && NEEDS_ROOT+=("nginx reload")
    [[ ! -w "$(dirname "$TARGET_PATH")" ]] && NEEDS_ROOT+=("writing under $(dirname "$TARGET_PATH")")
    if [[ "${#NEEDS_ROOT[@]}" -gt 0 ]]; then
      err "Not running as root — these steps will likely fail; re-run with sudo:"
      for r in "${NEEDS_ROOT[@]}"; do err "  - $r"; done
      if [[ "$DO_NGINX" == "yes" ]] && ! command -v sudo >/dev/null 2>&1; then
        err "  (note: 'sudo' is not installed either — nginx reload cannot be escalated; run the whole deploy as root)"
      fi
    fi
  fi

  # ── SSH pre-flight ──────────────────────────────────────────────────────────
  if [[ -n "$REPO_SSH_KEY" && "$DO_GIT_PULL" != "no" && -z "$rollback_ref" ]]; then
    [[ -f "$REPO_SSH_KEY" ]] || die "SSH key not found: $REPO_SSH_KEY"
    log "Testing SSH access to github.com"
    local SSH_RC=0
    set +e
    ssh -i "$REPO_SSH_KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -T git@github.com >/dev/null 2>&1
    SSH_RC=$?
    set -e
    # github returns 1 on a successful auth ("Hi <user>! You've successfully…").
    [[ "$SSH_RC" -eq 0 || "$SSH_RC" -eq 1 ]] || die "SSH test to github.com failed (exit $SSH_RC)"
  fi

  # ── Record the live commit BEFORE touching anything ─────────────────────────
  # This is the rollback anchor: the version currently serving traffic.
  if [[ -d "$TARGET_PATH/.git" ]]; then
    PRE_DEPLOY_COMMIT="$(current_commit)"
    log "Currently deployed commit: $PRE_DEPLOY_COMMIT"
  else
    log "No checkout yet in $TARGET_PATH — first deploy, nothing to roll back to"
  fi

  # ── Update / clone repository ───────────────────────────────────────────────
  if [[ -n "$rollback_ref" ]]; then
    git_checkout "$rollback_ref"
  elif [[ "$SKIP_GIT" == "yes" ]]; then
    log "--no-git: using the code already in $TARGET_PATH"
  else
    git_checkout ""
  fi

  local CURRENT_COMMIT
  CURRENT_COMMIT="$(current_commit)"
  log "Checkout at commit $CURRENT_COMMIT"
  check_project_conf_revision

  # ── Runtime directories ─────────────────────────────────────────────────────
  # These dirs are git-ignored (storage/ and friends), so a fresh clone/reset does
  # not contain them. Create them BEFORE post-install so the migration can open the
  # SQLite file (SQLite needs a writable *directory* to create/lock the DB), and
  # hand them to TARGET_USER up front.
  local d dir
  if [[ -n "$RUNTIME_DIRS" ]]; then
    log "Ensuring runtime directories exist: $RUNTIME_DIRS"
    for d in $RUNTIME_DIRS; do
      dir="$TARGET_PATH/$d"
      if [[ ! -d "$dir" ]]; then
        run mkdir -p "$dir" || fail_and_rollback "could not create runtime dir: $dir"
        log "  created $dir"
      fi
      if [[ "$DO_PERMISSIONS" == "yes" && "$DRY_RUN" != "yes" ]]; then
        chown "$TARGET_USER:$TARGET_GROUP" "$dir" 2>/dev/null \
          || err "  could not chown $dir to $TARGET_USER:$TARGET_GROUP (need root?)"
        chmod 750 "$dir" 2>/dev/null || true   # owner+group only (final perms re-applied later)
      fi
    done
  fi

  # ── Composer ────────────────────────────────────────────────────────────────
  if [[ "$DO_COMPOSER" == "yes" ]]; then
    if [[ -f "$TARGET_PATH/composer.json" ]]; then
      log "composer install ($COMPOSER_FLAGS)"
      if [[ "$DRY_RUN" != "yes" ]]; then
        # COMPOSER_ALLOW_SUPERUSER silences composer's root warning during deploy.
        # shellcheck disable=SC2086
        ( cd "$TARGET_PATH" && COMPOSER_ALLOW_SUPERUSER=1 composer install $COMPOSER_FLAGS ) \
          || fail_and_rollback "composer install failed"
      fi
    else
      log "No composer.json — skipping composer install"
    fi
  fi

  # ── Python virtualenv ───────────────────────────────────────────────────────
  # Create (or reuse) the venv and install the requirements into it. The venv is
  # NOT rebuilt from scratch on every deploy: 'python3 -m venv' on an existing
  # directory is a no-op for what is already there, so a redeploy only reinstalls
  # the requirements — which is also what makes a rollback cheap.
  #
  # Nothing here activates the venv for POST_INSTALL: that would leak into every
  # later command. The config calls the interpreter by path instead, e.g.
  #   POST_INSTALL=( ".venv/bin/python manage.py migrate" )
  # and the systemd unit does the same with ExecStart.
  if [[ "$DO_VENV" == "yes" ]]; then
    local venv_abs req_abs
    case "$VENV_PATH" in
      /*) venv_abs="$VENV_PATH" ;;
      *)  venv_abs="$TARGET_PATH/$VENV_PATH" ;;
    esac
    case "$VENV_REQUIREMENTS" in
      /*) req_abs="$VENV_REQUIREMENTS" ;;
      *)  req_abs="$TARGET_PATH/$VENV_REQUIREMENTS" ;;
    esac

    if [[ -d "$venv_abs" ]]; then
      log "Virtualenv present: $venv_abs"
    else
      log "Creating virtualenv: $venv_abs ($VENV_PYTHON)"
      run "$VENV_PYTHON" -m venv "$venv_abs" \
        || fail_and_rollback "could not create the virtualenv in $venv_abs (is python3-venv installed?)"
    fi

    if [[ -f "$req_abs" ]]; then
      log "pip install -r ${VENV_REQUIREMENTS} ($VENV_PIP_FLAGS)"
      if [[ "$DRY_RUN" != "yes" ]]; then
        # shellcheck disable=SC2086
        ( cd "$TARGET_PATH" && "$venv_abs/bin/pip" install $VENV_PIP_FLAGS -r "$req_abs" ) \
          || fail_and_rollback "pip install failed (requirements: $req_abs)"
      fi
    else
      log "No $VENV_REQUIREMENTS — virtualenv created, nothing installed"
    fi
  fi

  # ── Post-install commands ───────────────────────────────────────────────────
  # Run each configured command inside TARGET_PATH, in order. Entries tagged "db:"
  # touch the database (e.g. the schema migration — the app never migrates at
  # runtime); `--no-db` skips exactly those for a code-only update.
  local entry cmd pi_index=0
  if [[ "${#POST_INSTALL[@]}" -gt 0 ]]; then
    [[ "$SKIP_DB" == "yes" ]] && log "--no-db: DB-touching post-install commands will be skipped"
    [[ ${#DB_ONLY[@]} -gt 0 ]] && log "--db: only these DB set(s) will run: ${DB_ONLY[*]}"
    warn_unknown_db_sets "${POST_INSTALL[@]:-}"
    log "Running post-install commands"
    for entry in "${POST_INSTALL[@]}"; do
      FAILED_STEP_INDEX="$pi_index"      # used by the rollback if this one fails
      pi_index=$((pi_index + 1))
      [[ -z "$entry" ]] && continue
      cmd="$(cmd_strip "$entry")"
      [[ -z "$cmd" ]] && continue
      _lbl="$(cmd_db_label "$entry" || true)"
      if [[ -n "$_lbl" ]] && ! cmd_db_selected "$_lbl"; then
        log "  (skip, $(db_skip_reason "$_lbl")) $cmd"
        continue
      fi
      log "  \$ $cmd"
      [[ "$DRY_RUN" == "yes" ]] && continue
      if ! ( cd "$TARGET_PATH" && eval "$cmd" ); then
        fail_and_rollback "post-install command failed: $cmd
  Fix: run it manually in $TARGET_PATH to see the error, correct it, then re-run
  the deploy — or remove/adjust it in POST_INSTALL in $CONF_FILE."
      fi
    done
    # All of them passed: a later failure (VERIFY, nginx) may re-apply them all.
    FAILED_STEP_INDEX="-1"
  fi

  # ── Filesystem permissions ──────────────────────────────────────────────────
  if [[ "$DO_PERMISSIONS" == "yes" ]]; then
    # Directories that must be writable by the web-server user.
    # Owner+group get access, "other" gets nothing: these dirs (DB, sessions, mail
    # log, packages, vendor) are NOT web-served, so world-read is needless exposure.
    # Dirs 750, files 640, owned by the web-server user.
    perm_dir() {
      local d="$1"
      [[ -d "$d" ]] || { log "  (skip, missing: $d)"; return; }
      log "  grant $TARGET_USER:$TARGET_GROUP access on $d (dirs 750, files 640)"
      [[ "$DRY_RUN" == "yes" ]] && return
      chown -R "$TARGET_USER:$TARGET_GROUP" "$d"
      find "$d" -type d -exec chmod 750 {} \;
      find "$d" -type f -exec chmod 640 {} \;
    }
    if [[ -z "$WRITABLE_DIRS" ]]; then
      log "No writable dirs configured for stack '$STACK' — skipping permissions"
    else
      log "Applying filesystem permissions to: $WRITABLE_DIRS"
      # These dirs (e.g. php-nginx's storage/ — DB, sessions, mail log, uploaded
      # packages) must be writable by the web-server user or the app silently fails.
      for d in $WRITABLE_DIRS; do
        perm_dir "$TARGET_PATH/$d"
      done
    fi
  fi

  # ── Verification (run as TARGET_USER, after permissions) ────────────────────
  # These run as the web-server user so they validate what the app will actually
  # see — e.g. testenv.php confirming storage/ is writable by www-data.
  if [[ "${#VERIFY[@]}" -gt 0 ]]; then
    # Run one shell command line in TARGET_PATH as $TARGET_USER: prefer runuser,
    # then sudo -u; if already that user (or can't switch) run it directly.
    run_verify() {
      local script="cd '$TARGET_PATH' && $1"
      if [[ "$(id -un)" == "$TARGET_USER" ]]; then
        bash -c "$script"
      elif [[ "$IS_ROOT" == "yes" ]] && command -v runuser >/dev/null 2>&1; then
        runuser -u "$TARGET_USER" -- bash -c "$script"
      elif command -v sudo >/dev/null 2>&1; then
        sudo -u "$TARGET_USER" bash -c "$script"
      else
        err "cannot switch to '$TARGET_USER' (no runuser/sudo) — running verification as $(id -un)"
        bash -c "$script"
      fi
    }
    log "Running verification as $TARGET_USER"
    for entry in "${VERIFY[@]}"; do
      [[ -z "$entry" ]] && continue
      log "  \$ ($TARGET_USER) $entry"
      [[ "$DRY_RUN" == "yes" ]] && continue
      if ! run_verify "$entry"; then
        fail_and_rollback "verification failed as $TARGET_USER: $entry
  The app's runtime user cannot satisfy this check. Fix what it reports (often a
  permission the previous step didn't cover), then re-run the deploy."
      fi
    done
  fi

  # ── Nginx ───────────────────────────────────────────────────────────────────
  if [[ "$DO_NGINX" == "yes" ]]; then
    # `nginx -t` and reloading the service are root-only. Pick how to run them:
    # already root → run directly; otherwise use sudo if available; else stop with
    # a clear hint rather than emitting a confusing permission-denied.
    if [[ "$IS_ROOT" == "yes" ]]; then
      NGINX_SUDO=""
    elif command -v sudo >/dev/null 2>&1; then
      NGINX_SUDO="sudo"
      log "Not root — using sudo for nginx operations"
    else
      fail_and_rollback "nginx reload needs root privileges. Fix: re-run the deploy with 'sudo $0 $PROJECT', or set DO_NGINX=\"no\" in $CONF_FILE and reload nginx manually."
    fi

    # The vhost must exist before we lean on it.
    if [[ -n "$NGINX_VHOST" && ! -e "$NGINX_VHOST" ]]; then
      err "Configured NGINX_VHOST does not exist: $NGINX_VHOST"
      err "  Fix: create/enable the vhost, e.g. 'ln -s /etc/nginx/sites-available/$(basename "$NGINX_VHOST") $NGINX_VHOST', or correct NGINX_VHOST in $CONF_FILE."
    fi

    log "Testing nginx configuration"
    if [[ "$DRY_RUN" != "yes" ]] && ! $NGINX_SUDO nginx -t; then
      err "nginx configuration test failed — NOT reloading (a bad config would take the site down)."
      err "  The 'nginx -t' output above names the offending file and line. Common fixes:"
      err "  - Fix the syntax/directive it points to, then re-run this deploy."
      err "  - A path in the vhost (root, ssl_certificate, include) may be missing after the pull — check it points at $TARGET_PATH."
      err "  - If a cert/socket is not ready yet, provision it first, then reload."
      fail_and_rollback "aborting: nginx config invalid"
    fi

    log "Reloading nginx"
    if [[ "$DRY_RUN" != "yes" ]]; then
      if $NGINX_SUDO systemctl reload nginx; then
        log "nginx reloaded"
      else
        err "systemctl reload nginx failed (config is valid, so the service itself is the problem)."
        err "  Diagnose: '$NGINX_SUDO systemctl status nginx' and '$NGINX_SUDO journalctl -xeu nginx'. Likely causes / fixes:"
        err "  - Service not running: start it with '$NGINX_SUDO systemctl start nginx' (reload only works on a running service)."
        err "  - Unit masked/disabled: '$NGINX_SUDO systemctl unmask nginx && $NGINX_SUDO systemctl enable --now nginx'."
        err "  - No systemd (container/minimal host): reload directly with '$NGINX_SUDO nginx -s reload'."
        # Last-resort fallback: try a plain signal reload if the binary supports it.
        if $NGINX_SUDO nginx -s reload 2>/dev/null; then
          log "nginx reloaded via 'nginx -s reload' fallback"
        else
          fail_and_rollback "aborting: could not reload nginx"
        fi
      fi
    fi
  fi

  # ── HTTP checks from outside (optional, both modes) ──────────────────────────
  http_checks || fail_and_rollback "HTTP check failed"

  DEPLOYED_COMMIT="$CURRENT_COMMIT"

  # ── Notification email (optional) ───────────────────────────────────────────
  if [[ "$DO_EMAIL" == "yes" ]]; then
    if [[ -x "$SEND_EMAIL_BIN" ]]; then
      log "Sending deploy notification"
      [[ "$DRY_RUN" == "yes" ]] || "$SEND_EMAIL_BIN" "$PROJECT" "${SITE_URL:-}" || err "deploy notification email failed"
    else
      err "DO_EMAIL=yes but $SEND_EMAIL_BIN is not executable — skipping notification"
    fi
  fi

  # Explicit: every failure above already exited via fail_and_rollback, so
  # reaching here means success. Without it the function's status would be that
  # of whatever ran last, and `set -e` would abort on a harmless false.
  return 0
}

# =============================================================================
#  MODE: docker — app in containers (Docker Compose)
# =============================================================================
# Detect 'docker compose' (v2) or 'docker-compose' (v1).
detect_compose() {
  if docker compose version >/dev/null 2>&1; then
    DC=(docker compose)
  elif command -v docker-compose >/dev/null 2>&1; then
    DC=(docker-compose)
  else
    die "Docker Compose not found: install Docker (with the compose plugin) or docker-compose."
  fi
}

deploy_docker() {
  local rollback_ref="${1:-}"

  log "deployer.sh v$DEPLOYER_VERSION — mode: docker"
  log "Project     : $PROJECT"
  log "Config      : $CONF_FILE${CONF_REVISION:+  (rev. $CONF_REVISION)}"
  log "Project root: $PROJECT_ROOT"
  log "Compose file: $COMPOSE_FILE_ABS"
  log "Service     : $SERVICE   (env: $ENV_FILE_ABS)"
  log "Build       : $DO_BUILD   Git pull: $DO_GIT_PULL"
  log "POST_UP     : ${#POST_UP[@]} command(s)$(db_selection_note "${POST_UP[@]:-}")"
  log "Healthcheck : ${#HEALTHCHECK[@]} in-container, ${#HTTP_CHECK[@]} HTTP"
  log "Rollback on failure: $ROLLBACK"

  # ── Pre-flight ──────────────────────────────────────────────────────────────
  command -v docker >/dev/null 2>&1 || die "docker not found on PATH."
  detect_compose
  docker info >/dev/null 2>&1 || die "the Docker daemon is not responding (started? does the user have permission?)."
  command -v git >/dev/null 2>&1 || die "git not found on PATH."

  [[ -d "$PROJECT_ROOT" ]] || die "PROJECT_ROOT does not exist: $PROJECT_ROOT
  Fix: clone the project there first (or set REPO_SSH_URL in $CONF_FILE so the deploy can clone it), then re-run."
  [[ -f "$COMPOSE_FILE_ABS" ]] || die "COMPOSE_FILE not found: $COMPOSE_FILE_ABS
  Fix: correct COMPOSE_FILE in $CONF_FILE (relative paths resolve from PROJECT_ROOT=$PROJECT_ROOT)."

  # env file: required unless the config says otherwise.
  if [[ ! -f "$ENV_FILE_ABS" ]]; then
    if [[ "$ENV_FILE_REQUIRED" == "yes" ]]; then
      err "env file missing: $ENV_FILE_ABS"
      die "Create it (e.g. 'cp $PROJECT_ROOT/.env.production.example $ENV_FILE_ABS' and fill in the secrets), or set ENV_FILE_REQUIRED=\"no\" in $CONF_FILE."
    fi
    log "env file absent ($ENV_FILE_ABS) and not required — compose will run without --env-file"
  fi

  # Pre-flight the leading binary of the HTTP checks (curl), like bare does.
  if [[ "${#HTTP_CHECK[@]}" -gt 0 ]]; then
    command -v curl >/dev/null 2>&1 || die "HTTP_CHECK is configured but curl is not on PATH — install curl or empty HTTP_CHECK in $CONF_FILE."
  fi

  # External network: create it when declared and missing (idempotent).
  if [[ -n "$DOCKER_NETWORK" ]]; then
    if docker network inspect "$DOCKER_NETWORK" >/dev/null 2>&1; then
      log "External network present: $DOCKER_NETWORK"
    else
      log "Creating the external network: $DOCKER_NETWORK"
      run docker network create "$DOCKER_NETWORK" >/dev/null
    fi
  fi

  # Common compose args (file + project name + env). Defined as a global so the
  # rollback path can reuse dc().
  COMPOSE_ARGS=(-f "$COMPOSE_FILE_ABS")
  [[ -n "$COMPOSE_PROJECT_NAME" ]] && COMPOSE_ARGS+=(-p "$COMPOSE_PROJECT_NAME")
  # Explicit env-file so 'up'/'build' see the same variables even from outside
  # the compose file's directory.
  [[ -f "$ENV_FILE_ABS" ]] && COMPOSE_ARGS+=(--env-file "$ENV_FILE_ABS")

  # ── Record the live commit BEFORE touching anything ─────────────────────────
  if [[ -d "$PROJECT_ROOT/.git" ]]; then
    PRE_DEPLOY_COMMIT="$(current_commit)"
    log "Currently deployed commit: $PRE_DEPLOY_COMMIT"
  else
    log "$PROJECT_ROOT is not a git checkout — no commit to roll back to"
  fi

  # ── Git checkout ────────────────────────────────────────────────────────────
  if [[ -n "$rollback_ref" ]]; then
    git_checkout "$rollback_ref"
  elif [[ "$DO_GIT_PULL" == "yes" ]]; then
    if [[ -d "$PROJECT_ROOT/.git" || -n "$REPO_SSH_URL" ]]; then
      git_checkout ""
    else
      err "DO_GIT_PULL=yes but $PROJECT_ROOT is not a git repo and REPO_SSH_URL is unset — skipping the pull."
    fi
  else
    log "Git pull disabled — using the code already in $PROJECT_ROOT"
  fi

  local CURRENT_COMMIT
  CURRENT_COMMIT="$(current_commit)"
  [[ "$CURRENT_COMMIT" != "unknown" ]] && log "Checkout at commit $CURRENT_COMMIT"
  check_project_conf_revision

  # ── Build ───────────────────────────────────────────────────────────────────
  if [[ "$DO_BUILD" == "yes" ]]; then
    log "Building the image"
    if [[ "$DRY_RUN" != "yes" ]]; then
      # shellcheck disable=SC2086
      dc build $BUILD_ARGS || fail_and_rollback "image build failed
  Fix: read the build output above; run it by hand with
  'docker compose -f $COMPOSE_FILE_ABS build' to iterate."
    else
      log "  (dry-run) compose build $BUILD_ARGS"
    fi
  else
    log "--no-build: skipping the image build"
  fi

  # ── Up ──────────────────────────────────────────────────────────────────────
  log "Starting the containers (up $UP_FLAGS)"
  if [[ "$DRY_RUN" != "yes" ]]; then
    # shellcheck disable=SC2086
    dc up $UP_FLAGS || fail_and_rollback "'compose up' failed
  Fix: check the logs with 'docker compose -f $COMPOSE_FILE_ABS logs $SERVICE'."
  else
    log "  (dry-run) compose up $UP_FLAGS"
  fi

  # ── Post-up (commands in the container) ─────────────────────────────────────
  local entry cmd pu_index=0
  if [[ "${#POST_UP[@]}" -gt 0 ]]; then
    [[ "$SKIP_DB" == "yes" ]] && log "--no-db: the 'db:'-tagged POST_UP commands will be skipped"
    [[ ${#DB_ONLY[@]} -gt 0 ]] && log "--db: only these DB set(s) will run: ${DB_ONLY[*]}"
    warn_unknown_db_sets "${POST_UP[@]:-}"
    log "Running post-up commands in '$SERVICE'"
    for entry in "${POST_UP[@]}"; do
      FAILED_STEP_INDEX="$pu_index"      # used by the rollback if this one fails
      pu_index=$((pu_index + 1))
      [[ -z "$entry" ]] && continue
      cmd="$(cmd_strip "$entry")"
      [[ -z "$cmd" ]] && continue
      _lbl="$(cmd_db_label "$entry" || true)"
      if [[ -n "$_lbl" ]] && ! cmd_db_selected "$_lbl"; then
        log "  (skip, $(db_skip_reason "$_lbl")) $cmd"
        continue
      fi
      log "  \$ ($SERVICE) $cmd"
      [[ "$DRY_RUN" == "yes" ]] && continue
      if ! dc exec -T "$SERVICE" sh -lc "$cmd"; then
        fail_and_rollback "post-up command failed: $cmd
  Fix: run it by hand with 'docker compose -f $COMPOSE_FILE_ABS exec $SERVICE sh -lc \"$cmd\"'
  to see the error, correct it, then re-run the deploy — or adjust POST_UP in $CONF_FILE."
      fi
    done
    # All of them passed: a later failure (healthcheck) may re-apply them all.
    FAILED_STEP_INDEX="-1"
  fi

  # ── Healthcheck (in the container) ──────────────────────────────────────────
  if [[ "${#HEALTHCHECK[@]}" -gt 0 ]]; then
    log "Healthcheck in '$SERVICE'"
    for entry in "${HEALTHCHECK[@]}"; do
      [[ -z "$entry" ]] && continue
      log "  \$ ($SERVICE) $entry"
      [[ "$DRY_RUN" == "yes" ]] && continue
      if ! dc exec -T "$SERVICE" sh -lc "$entry"; then
        fail_and_rollback "healthcheck failed: $entry
  The container is up but the check does not pass. Look at the logs:
  'docker compose -f $COMPOSE_FILE_ABS logs $SERVICE'."
      fi
    done
  fi

  # ── HTTP checks from outside the container ──────────────────────────────────
  http_checks || fail_and_rollback "HTTP check failed"

  DEPLOYED_COMMIT="$CURRENT_COMMIT"

  # ── Prune dangling images (optional) ────────────────────────────────────────
  if [[ "$PRUNE_AFTER" == "yes" ]]; then
    log "Pruning dangling images (docker image prune -f)"
    [[ "$DRY_RUN" == "yes" ]] || docker image prune -f >/dev/null || true
  fi

  # Explicit, for the same reason as deploy_bare: reaching here means success.
  return 0
}

# compose wrapper — global so both deploy_docker and rollback_to can use it.
dc() { "${DC[@]}" "${COMPOSE_ARGS[@]}" "$@"; }

# ── HTTP checks (both modes) ──────────────────────────────────────────────────
# Fetch each URL from the HOST: this is what an in-container check cannot prove —
# that the published port / reverse proxy / TLS actually serve the app. Retried,
# because the process may still be booting when the deploy step returns.
http_checks() {
  [[ "${#HTTP_CHECK[@]}" -eq 0 ]] && return 0
  if [[ "$DRY_RUN" == "yes" ]]; then
    log "(dry-run) would run ${#HTTP_CHECK[@]} HTTP check(s)"
    return 0
  fi
  if ! command -v curl >/dev/null 2>&1; then
    err "HTTP_CHECK is configured but curl is not on PATH — skipping the HTTP checks."
    return 0
  fi
  log "HTTP checks from the host (${#HTTP_CHECK[@]})"
  local entry url want got attempt ok
  for entry in "${HTTP_CHECK[@]}"; do
    [[ -z "$entry" ]] && continue
    read -r url want <<<"$entry"
    want="${want:-200}"
    [[ -n "$url" ]] || continue
    ok="no"
    for ((attempt = 1; attempt <= HTTP_CHECK_RETRIES; attempt++)); do
      got="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null || echo "000")"
      if [[ "$got" == "$want" ]]; then
        log "  ✓ $url -> $got"
        ok="yes"
        break
      fi
      if [[ "$attempt" -lt "$HTTP_CHECK_RETRIES" ]]; then
        log "  … $url -> $got (want $want), retry $attempt/$HTTP_CHECK_RETRIES in ${HTTP_CHECK_DELAY}s"
        sleep "$HTTP_CHECK_DELAY"
      fi
    done
    if [[ "$ok" != "yes" ]]; then
      err "  ✗ $url -> $got (expected $want) after $HTTP_CHECK_RETRIES attempt(s)"
      err "    The service is not reachable from the host. Check the published port /"
      err "    the reverse proxy vhost / TLS, and the app logs."
      return 1
    fi
  done
  return 0
}

# =============================================================================
#  Dispatch
# =============================================================================
if [[ "$SHOW_HISTORY" == "yes" ]]; then
  show_history
  [[ "$ACTION" == "deploy" ]] && exit 0
fi

DEPLOYED_COMMIT=""
ROLLBACK_REF=""

# --list-db needs the config loaded (it reads POST_INSTALL/POST_UP), so it is
# dispatched here rather than next to --check, which works without a project.
if [[ "$ACTION" == "list-db" ]]; then
  list_db_sets
  exit 0
fi

# --import reads the checkout, so it needs REPO_DIR and MODE resolved.
if [[ "$ACTION" == "import" ]]; then
  import_config
  exit 0
fi

if [[ "$ACTION" == "init" ]]; then
  [[ "$DRY_RUN" == "yes" ]] && log "DRY RUN — no change will be made"
  init_repo
  exit 0
fi

# --checkout moves the tree and stops: like --init it publishes nothing, so it
# runs before the deploy branches and records no history.
if [[ "$ACTION" == "checkout" ]]; then
  [[ "$DRY_RUN" == "yes" ]] && log "DRY RUN — no change will be made"
  checkout_only
  exit 0
fi

# --env-refresh rewrites files inside the checkout and deploys nothing, so it
# runs here, before the deploy branches.
if [[ "$ACTION" == "env-refresh" ]]; then
  [[ "$DRY_RUN" == "yes" ]] && log "DRY RUN — no change will be made"
  env_refresh
  exit $?
fi

if [[ "$ACTION" == "rollback" ]]; then
  ROLLBACK_REF="$(state_prev_commit || true)"
  if [[ -z "$ROLLBACK_REF" ]]; then
    err "no previous deploy recorded for '$PROJECT' — nothing to roll back to."
    err "  History file: $STATE_FILE"
    err "  Fix: roll back by hand with 'git -C \"$REPO_DIR\" reset --hard <commit>' and re-run the deploy,"
    err "  or check the history with '$0 $PROJECT --history'."
    exit 1
  fi
  log "=== ROLLBACK of '$PROJECT' to $ROLLBACK_REF (previous successful deploy) ==="
  # A rollback deploys an older commit: never fetch, and don't roll the rollback
  # back — a failure here is reported and left for the operator.
  SKIP_GIT="yes"
  DO_GIT_PULL="no"
  ROLLBACK="no"
fi

[[ "$DRY_RUN" == "yes" ]] && log "DRY RUN — no change will be made"

if [[ "$MODE" == "bare" ]]; then
  deploy_bare "$ROLLBACK_REF"
else
  deploy_docker "$ROLLBACK_REF"
fi

if [[ "$ACTION" == "rollback" ]]; then
  log "=== Rollback of '$PROJECT' completed ($DEPLOYED_COMMIT) ==="
  # Record it: the rolled-back version is now the live one, so a further
  # --rollback goes one step further back rather than returning to the bad commit.
  state_record "$DEPLOYED_COMMIT"
else
  log "=== Deploy of '$PROJECT' completed ($DEPLOYED_COMMIT) ==="
  state_record "$DEPLOYED_COMMIT"
fi
[[ -n "$SITE_URL" ]] && log "Site: $SITE_URL"
exit 0

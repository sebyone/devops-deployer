#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
#  Sebyone S.r.l. — https://sebyone.it
#  Debian/Nginx parametric deploy tool
# -----------------------------------------------------------------------------
#  File     : deploy.sh
#  Version  : 1.10.0
#  Author   : Paolo Lo Giacco <p.logacco@sebyone.it>
#  License  : proprietary — © 2026 Sebyone S.r.l. All rights reserved.
# -----------------------------------------------------------------------------
#  Parametric deploy script — pulls a project from GitHub and provisions it.
#
#      ./deploy.sh <project>
#
#  Loads the configuration from  <script-dir>/conf/<project>.dep  (a bash file
#  that is `source`d, defining REPO_SSH_URL, BRANCH, TARGET_PATH, … — see
#  conf/example.dep). This lets one script deploy several projects, each with
#  its own .dep config.
# =============================================================================

DEPLOY_VERSION="1.10.0"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_DIR="${DEPLOY_CONF_DIR:-$SCRIPT_DIR/conf}"

log()  { echo "[$(date +'%F %T')] $*"; }
err()  { echo "[$(date +'%F %T')] ERROR: $*" >&2; }
die()  { err "$*"; exit 1; }

# A POST_INSTALL entry may carry a leading "db:" tag marking it as a command that
# touches the database (migration, seed, …). pi_is_db / pi_cmd split the two, so
# `--no-db` can skip exactly those and keep the rest.
pi_is_db() { [[ "$1" =~ ^[[:space:]]*db:[[:space:]]* ]]; }
pi_cmd()   { local c="$1"; c="${c#"${c%%[![:space:]]*}"}"; echo "${c#db:}" | sed 's/^[[:space:]]*//'; }

# ── Argument parsing ──────────────────────────────────────────────────────────
usage() {
  echo "Usage: $0 <project> [--no-db]" >&2
  echo "  loads config from: $CONF_DIR/<project>.dep" >&2
  echo "  --no-db   code-only update: skip DB-touching post-install commands" >&2
  echo "            (the 'db:'-tagged entries of POST_INSTALL, e.g. migrations)" >&2
  if compgen -G "$CONF_DIR/*.dep" >/dev/null 2>&1; then
    echo "  available projects:" >&2
    for f in "$CONF_DIR"/*.dep; do echo "    - $(basename "${f%.dep}")" >&2; done
  fi
}

PROJECT=""
SKIP_DB="no"          # --no-db: don't run DB-touching post-install commands
for arg in "$@"; do
  case "$arg" in
    -v|--version) echo "deploy.sh v$DEPLOY_VERSION — Sebyone S.r.l."; exit 0 ;;
    -h|--help)    usage; exit 0 ;;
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

# Allow either a bare name or a path to a .dep file.
if [[ "$PROJECT" == *.dep && -f "$PROJECT" ]]; then
  CONF_FILE="$PROJECT"
else
  CONF_FILE="$CONF_DIR/${PROJECT%.dep}.dep"
fi
[[ -f "$CONF_FILE" ]] || die "config file not found: $CONF_FILE"

# ── Defaults (overridable by the .dep) ────────────────────────────────────────
# The .dep may set STACK plus any of the DO_*/WRITABLE_DIRS below. Step toggles
# and the writable-dir list start EMPTY on purpose: an empty value means "not set
# by the .dep", so apply_stack_defaults() can fill it in from the stack. A .dep
# that sets them explicitly always wins.
STACK="php-nginx"          # deployment stack; drives which steps/dirs apply
BRANCH="main"
TARGET_USER="www-data"
TARGET_GROUP="www-data"
REPO_SSH_KEY=""
# Step toggles — empty = "let the stack decide" (see apply_stack_defaults).
# Migrations are NOT a toggle here: they live in POST_INSTALL in the .dep.
DO_COMPOSER=""
DO_PERMISSIONS=""
DO_NGINX=""
DO_EMAIL=""
# Directories (relative to TARGET_PATH) made web-writable. Empty = stack default;
# set it in the .dep to override, or use WRITABLE_DIRS_EXTRA to only add to it.
WRITABLE_DIRS=""
WRITABLE_DIRS_EXTRA=""
# Runtime dirs that must EXIST (created, owned by TARGET_USER) *before* post-install
# runs — e.g. storage/ for SQLite, storage/sessions, storage/packages. These are
# git-ignored, so a fresh clone lacks them and the migration would fail with
# "unable to open database file". Empty = stack default.
RUNTIME_DIRS=""
# Optional bits.
COMPOSER_FLAGS="--no-dev --no-interaction --prefer-dist"
NGINX_VHOST=""
SITE_URL=""
SEND_EMAIL_BIN="/usr/local/sbin/send-deploy-email"
# ── Post-install commands ─────────────────────────────────────────────────────
# Commands run inside TARGET_PATH after composer, in order: migrations, cache
# warmup, asset build, … Every project defines what it needs in the .dep — the
# script makes NO assumption (e.g. the DB migration lives here, not as a toggle):
#     POST_INSTALL=(
#       "php tools/migrate.php"
#       "php bin/console cache:clear"
#     )
POST_INSTALL=()
# ── Verification commands ─────────────────────────────────────────────────────
# Run inside TARGET_PATH AFTER permissions, as TARGET_USER (the web-server user)
# — so they check exactly what the running app will see (e.g. that storage/ is
# writable by www-data, not by root). A failing VERIFY command aborts the deploy.
#     VERIFY=( "php tools/testenv.php --no-mail" )
VERIFY=()

# shellcheck source=/dev/null
log "Loading config: $CONF_FILE"
source "$CONF_FILE"

# ── Stack profiles ────────────────────────────────────────────────────────────
# Each stack sets the DEFAULT step toggles and writable dirs for a class of
# project. Anything the .dep set explicitly is preserved (only empty values are
# filled). To add a stack, add a case here — nothing else in the script changes.
apply_stack_defaults() {
  # $1 = default value, used only when the current value is empty.
  _def() { local -n _ref="$1"; [[ -z "${_ref}" ]] && _ref="$2" || true; }
  local stack_dirs="" stack_runtime=""
  case "$STACK" in
    php-nginx)
      _def DO_COMPOSER "yes"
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
                           # storage:link, migrate:status) live in the .dep.
      _def DO_COMPOSER "yes"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "yes"
      _def DO_EMAIL "no"
      stack_dirs="storage bootstrap/cache"
      stack_runtime="storage storage/framework storage/framework/cache storage/framework/sessions storage/framework/views storage/logs bootstrap/cache"
      ;;
    static-nginx)          # plain static site served by nginx: no build steps
      _def DO_COMPOSER "no"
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
                           # Keep the state OUTSIDE the tree and symlink it in (see
                           # conf/sbc-venezia.dep), or list it in WRITABLE_DIRS only
                           # if it is genuinely git-ignored and disposable.
      _def DO_COMPOSER "no"
      _def DO_PERMISSIONS "yes"
      _def DO_NGINX "yes"
      _def DO_EMAIL "no"
      stack_dirs=""
      stack_runtime=""
      ;;
    none|custom)           # no stack assumptions: rely entirely on the .dep
      _def DO_COMPOSER "no"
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
  # Writable dirs: .dep's WRITABLE_DIRS overrides the stack default entirely;
  # WRITABLE_DIRS_EXTRA is always appended.
  [[ -z "$WRITABLE_DIRS" ]] && WRITABLE_DIRS="$stack_dirs"
  WRITABLE_DIRS="$(echo "$WRITABLE_DIRS $WRITABLE_DIRS_EXTRA" | xargs)"
  # Runtime dirs default to the stack's (git-ignored, so must be created).
  [[ -z "$RUNTIME_DIRS" ]] && RUNTIME_DIRS="$stack_runtime"
  RUNTIME_DIRS="$(echo "$RUNTIME_DIRS" | xargs)"
}
apply_stack_defaults

# ── Validate required config ──────────────────────────────────────────────────
: "${REPO_SSH_URL:?REPO_SSH_URL must be set in $CONF_FILE}"
: "${TARGET_PATH:?TARGET_PATH must be set in $CONF_FILE}"

log "deploy.sh v$DEPLOY_VERSION"
log "Project: $PROJECT (stack: $STACK)"
log "Target : $TARGET_PATH  (branch: $BRANCH, owner: $TARGET_USER:$TARGET_GROUP)"
log "Writable dirs: ${WRITABLE_DIRS:-<none>}"
log "Post-install: ${#POST_INSTALL[@]} command(s)${SKIP_DB:+$( [[ $SKIP_DB == yes ]] && echo ' — DB commands skipped (--no-db)' )}"
log "Verify: ${#VERIFY[@]} command(s) (as $TARGET_USER)"

# ── Privilege / permission pre-flight ─────────────────────────────────────────
# Deploy touches root-only operations: chown to www-data, chmod across the tree,
# writing under /opt, `nginx -t` and `systemctl reload`. When run under sudo we
# verify *up front* that every one of those will actually be permitted, so the
# run fails cleanly before it half-applies instead of dying mid-way.
IS_ROOT="no"
[[ "$(id -u)" -eq 0 ]] && IS_ROOT="yes"

if [[ "$IS_ROOT" == "yes" ]]; then
  log "Running as root (uid 0) — verifying permission prerequisites"
  PREFLIGHT_ERRORS=0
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

  # SSH deploy key must be readable and privately-permissioned.
  if [[ -n "$REPO_SSH_KEY" ]]; then
    if [[ -r "$REPO_SSH_KEY" ]]; then
      key_mode="$(stat -c '%a' "$REPO_SSH_KEY" 2>/dev/null || echo '?')"
      if [[ "$key_mode" =~ ^[0-7]?[0-6]?00$ || "$key_mode" == "400" || "$key_mode" == "600" ]]; then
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
  # Post-install: check the leading binary of each command is on PATH (skipping
  # db-tagged commands when --no-db, since they won't run).
  for entry in "${POST_INSTALL[@]}"; do
    [[ -z "$entry" ]] && continue
    if pi_is_db "$entry" && [[ "$SKIP_DB" == "yes" ]]; then continue; fi
    read -r -a _pi_words <<< "$(pi_cmd "$entry")"
    [[ -n "${_pi_words[0]:-}" ]] && need_bin "${_pi_words[0]}"
  done
  # Verification: check the leading binary of each VERIFY command too.
  for entry in "${VERIFY[@]}"; do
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
        err "    Fix: '$0'.. ensure the unit exists ('systemctl status nginx'); unmask/enable with 'systemctl unmask nginx && systemctl enable --now nginx'."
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
  NEEDS_ROOT=()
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

# ── SSH pre-flight ────────────────────────────────────────────────────────────
if [[ -n "$REPO_SSH_KEY" ]]; then
  [[ -f "$REPO_SSH_KEY" ]] || die "SSH key not found: $REPO_SSH_KEY"
  export GIT_SSH_COMMAND="ssh -i '$REPO_SSH_KEY' -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new"
  log "Testing SSH access to github.com"
  set +e
  ssh -i "$REPO_SSH_KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -T git@github.com >/dev/null 2>&1
  SSH_RC=$?
  set -e
  # github returns 1 on a successful auth ("Hi <user>! You've successfully…").
  [[ "$SSH_RC" -eq 0 || "$SSH_RC" -eq 1 ]] || die "SSH test to github.com failed (exit $SSH_RC)"
fi

# ── Update / clone repository ─────────────────────────────────────────────────
mkdir -p "$(dirname "$TARGET_PATH")"
git config --global --add safe.directory "$TARGET_PATH" >/dev/null 2>&1 || true

if [[ -d "$TARGET_PATH/.git" ]]; then
  log "Repository present: updating in $TARGET_PATH"
  git -C "$TARGET_PATH" remote set-url origin "$REPO_SSH_URL"
  git -C "$TARGET_PATH" fetch --prune origin
  git -C "$TARGET_PATH" checkout "$BRANCH"
  git -C "$TARGET_PATH" reset --hard "origin/$BRANCH"
else
  log "Cloning repository into $TARGET_PATH"
  git clone --branch "$BRANCH" "$REPO_SSH_URL" "$TARGET_PATH"
fi

CURRENT_COMMIT="$(git -C "$TARGET_PATH" rev-parse --short HEAD)"
log "Checkout at commit $CURRENT_COMMIT"

# ── Runtime directories ───────────────────────────────────────────────────────
# These dirs are git-ignored (storage/ and friends), so a fresh clone/reset does
# not contain them. Create them BEFORE post-install so the migration can open the
# SQLite file (SQLite needs a writable *directory* to create/lock the DB), and
# hand them to TARGET_USER up front.
if [[ -n "$RUNTIME_DIRS" ]]; then
  log "Ensuring runtime directories exist: $RUNTIME_DIRS"
  for d in $RUNTIME_DIRS; do
    dir="$TARGET_PATH/$d"
    if [[ ! -d "$dir" ]]; then
      mkdir -p "$dir" || die "could not create runtime dir: $dir"
      log "  created $dir"
    fi
    if [[ "$DO_PERMISSIONS" == "yes" ]]; then
      chown "$TARGET_USER:$TARGET_GROUP" "$dir" 2>/dev/null \
        || err "  could not chown $dir to $TARGET_USER:$TARGET_GROUP (need root?)"
      chmod 750 "$dir" 2>/dev/null || true   # owner+group only (final perms re-applied later)
    fi
  done
fi

# ── Composer ──────────────────────────────────────────────────────────────────
if [[ "$DO_COMPOSER" == "yes" ]]; then
  if [[ -f "$TARGET_PATH/composer.json" ]]; then
    log "composer install ($COMPOSER_FLAGS)"
    # COMPOSER_ALLOW_SUPERUSER silences composer's root warning during deploy.
    ( cd "$TARGET_PATH" && COMPOSER_ALLOW_SUPERUSER=1 composer install $COMPOSER_FLAGS )
  else
    log "No composer.json — skipping composer install"
  fi
fi

# ── Post-install commands ─────────────────────────────────────────────────────
# Run each configured command inside TARGET_PATH, in order. Entries tagged "db:"
# touch the database (e.g. the schema migration — the app never migrates at
# runtime); `--no-db` skips exactly those for a code-only update.
if [[ "${#POST_INSTALL[@]}" -gt 0 ]]; then
  [[ "$SKIP_DB" == "yes" ]] && log "--no-db: DB-touching post-install commands will be skipped"
  log "Running post-install commands"
  for entry in "${POST_INSTALL[@]}"; do
    [[ -z "$entry" ]] && continue
    cmd="$(pi_cmd "$entry")"
    [[ -z "$cmd" ]] && continue
    if pi_is_db "$entry" && [[ "$SKIP_DB" == "yes" ]]; then
      log "  (skip, --no-db) $cmd"
      continue
    fi
    log "  \$ $cmd"
    if ! ( cd "$TARGET_PATH" && eval "$cmd" ); then
      die "post-install command failed: $cmd
  Fix: run it manually in $TARGET_PATH to see the error, correct it, then re-run
  the deploy — or remove/adjust it in POST_INSTALL in $CONF_FILE."
    fi
  done
fi

# ── Filesystem permissions ────────────────────────────────────────────────────
if [[ "$DO_PERMISSIONS" == "yes" ]]; then
  # Directories that must be writable by the web-server user.
  # Owner+group get access, "other" gets nothing: these dirs (DB, sessions, mail
  # log, packages, vendor) are NOT web-served, so world-read is needless exposure.
  # Matches BACKEND.md: dirs 750, files 640, owned by the web-server user.
  perm_dir() {
    local d="$1"
    [[ -d "$d" ]] || { log "  (skip, missing: $d)"; return; }
    log "  grant $TARGET_USER:$TARGET_GROUP access on $d (dirs 750, files 640)"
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

# ── Verification (run as TARGET_USER, after permissions) ──────────────────────
# These run as the web-server user so they validate what the app will actually
# see — e.g. testenv.php confirming storage/ is writable by www-data.
if [[ "${#VERIFY[@]}" -gt 0 ]]; then
  # Run one shell command line in TARGET_PATH as $TARGET_USER: prefer runuser,
  # then sudo -u; if already that user (or can't switch) run it directly.
  run_verify() {
    local line="$1" script="cd '$TARGET_PATH' && $1"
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
    if ! run_verify "$entry"; then
      die "verification failed as $TARGET_USER: $entry
  The app's runtime user cannot satisfy this check. Fix what it reports (often a
  permission the previous step didn't cover), then re-run the deploy."
    fi
  done
fi

# ── Nginx ─────────────────────────────────────────────────────────────────────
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
    die "nginx reload needs root privileges. Fix: re-run the deploy with 'sudo $0 $PROJECT', or set DO_NGINX=\"no\" in $CONF_FILE and reload nginx manually."
  fi

  # The reload command must exist before we lean on it.
  if [[ -n "$NGINX_VHOST" && ! -e "$NGINX_VHOST" ]]; then
    err "Configured NGINX_VHOST does not exist: $NGINX_VHOST"
    err "  Fix: create/enable the vhost, e.g. 'ln -s /etc/nginx/sites-available/$(basename "$NGINX_VHOST") $NGINX_VHOST', or correct NGINX_VHOST in $CONF_FILE."
  fi

  log "Testing nginx configuration"
  if ! $NGINX_SUDO nginx -t; then
    err "nginx configuration test failed — NOT reloading (a bad config would take the site down)."
    err "  The 'nginx -t' output above names the offending file and line. Common fixes:"
    err "  - Fix the syntax/directive it points to, then re-run this deploy."
    err "  - A path in the vhost (root, ssl_certificate, include) may be missing after the pull — check it points at $TARGET_PATH."
    err "  - If a cert/socket is not ready yet, provision it first, then reload."
    die "aborting: nginx config invalid"
  fi

  log "Reloading nginx"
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
      die "aborting: could not reload nginx"
    fi
  fi
fi

log "=== Deploy of '$PROJECT' completed ($CURRENT_COMMIT) ==="

# ── Notification email (optional) ─────────────────────────────────────────────
if [[ "$DO_EMAIL" == "yes" ]]; then
  if [[ -x "$SEND_EMAIL_BIN" ]]; then
    log "Sending deploy notification"
    "$SEND_EMAIL_BIN" "$PROJECT" "${SITE_URL:-}" || err "deploy notification email failed"
  else
    err "DO_EMAIL=yes but $SEND_EMAIL_BIN is not executable — skipping notification"
  fi
fi

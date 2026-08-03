# Debian deploy

> **Sebyone S.r.l.** — <https://sebyone.it>
> DaaS-IoT — Debian/Nginx parametric deploy tool
> Version **1.10.0** · Author: Paolo Lo Giacco <p.logacco@sebyone.it>
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.

Parametric deploy script for pulling a project from GitHub onto a Debian/Nginx
server and provisioning it.

> **Copia canonica.** Questo è il repository **devops-deployer**: la sorgente
> dello strumento. Nei progetti che lo usano, `tools/devops/bare/` è una copia di
> questo albero; le modifiche allo strumento si fanno qui e si riallineano nelle
> copie. Attenzione alla versione: un `.dep` che dichiara uno `STACK` recente (es.
> `php-laravel`, dalla **1.10.0**) richiede uno `deploy.sh` almeno di quella
> versione, altrimenti fallisce con «unknown STACK».

## Usage

```bash
./deploy.sh <project> [--no-db]
```

`--no-db` performs a **code-only update**: it skips the DB-touching post-install
commands (those tagged `db:` — see `POST_INSTALL` below) so the database is left
completely untouched. Use it to redeploy code/assets without running migrations.

The script loads its configuration from `conf/<project>.dep` and runs, in order:

1. **Permission pre-flight** — when run as root (`sudo`), verifies *up front*
   everything the privileged steps need: `TARGET_USER`/`TARGET_GROUP` exist, the
   `WRITABLE_DIRS` are writable, the target's parent can be created/written, the
   SSH key is readable, and every required binary (`git`, `composer`, `nginx`,
   `systemctl`, `chown`/`chmod`/`find`, plus the leading command of each
   `POST_INSTALL` entry — only for the enabled steps) is on `PATH`. Any problem
   aborts **before** the first change. When *not* root it just warns which steps
   will need `sudo`.
2. **SSH pre-flight** — verifies the deploy key can reach `github.com` (only if
   `REPO_SSH_KEY` is set).
3. **Clone / update** — clones the repo, or fetches + `reset --hard origin/<branch>`
   if it is already there.
4. **Runtime directories** (`RUNTIME_DIRS`) — creates the git-ignored dirs the
   app needs at runtime (e.g. `storage/`, `storage/sessions`, `storage/packages`)
   and hands them to `TARGET_USER`, **before** post-install. Without this a fresh
   clone has no `storage/` and the migration fails with *"unable to open database
   file"*.
5. **composer install** (`DO_COMPOSER`) — if `composer.json` is present.
6. **Post-install** (`POST_INSTALL`) — runs each configured command in
   `TARGET_PATH`, in order (migrations, cache warmup, asset build, …). A failing
   command aborts the deploy with a fix hint. For `daasiot` this runs the schema
   migration (the app never migrates at runtime).
7. **Permissions** (`DO_PERMISSIONS`) — makes every dir in `WRITABLE_DIRS` owned
   by `TARGET_USER:TARGET_GROUP`, with dirs `750` / files `640` (owner+group
   only; these dirs are not web-served, matching `BACKEND.md`).
8. **Verification** (`VERIFY`) — runs each command **as `TARGET_USER`** (the web
   user), after permissions, so it checks what the live app will see (e.g.
   `testenv.php` confirming `storage/` is writable by `www-data`, not just root).
   A failing check aborts the deploy.
9. **Nginx** (`DO_NGINX`) — runs `nginx -t`, and only if it passes reloads the
   service (`systemctl reload nginx`, falling back to `nginx -s reload`). Runs as
   root, or via `sudo` when not. A bad config aborts **without** reloading (so a
   broken vhost can't take the site down); every failure prints targeted fix
   hints (which file/line to fix, how to unmask/start the service, etc.).
10. **Email** (`DO_EMAIL`) — optional deploy notification.

Run with `sudo` on the server (it chowns to `www-data` and reloads nginx). The
permission pre-flight makes a `sudo` run fail fast if anything is misconfigured,
instead of applying changes half-way.

## Config files (`conf/*.dep`)

Each project has its own `conf/<project>.dep` — a plain bash file that is
`source`d by the script (`KEY=value`, no spaces around `=`). One script,
many projects:

```bash
./deploy.sh daasiot        # -> conf/daasiot.dep
./deploy.sh otherproject   # -> conf/otherproject.dep
```

You can also pass a full path to a `.dep` file, or override the config
directory with `DEPLOY_CONF_DIR`.

- `conf/example.dep` — documented template; copy it to start a new project.

In questo repository (la copia canonica dello strumento) `conf/` contiene solo il
template `example.dep`: i `.dep` dei progetti vivono nei rispettivi repository,
accanto alla loro copia dello strumento. Esempi di `STACK` usati dai progetti
Sebyone: `php-laravel` (Laravel + PostgreSQL), `php-nginx` (PHP generico),
`static-nginx` (siti statici), `node-spring-nginx` (SvelteKit + Spring Boot),
`python-nginx` (FastAPI/systemd).

Only `REPO_SSH_URL` and `TARGET_PATH` are mandatory; every step can be turned
off with its `DO_*="no"` toggle. Running `./deploy.sh` with no argument prints
the usage and lists the available projects. `./deploy.sh --version` prints the
tool version.

### `STACK` — deployment profile

`STACK` picks the class of project and its default steps + writable dirs; the
`DO_*` toggles override the stack per-project. Supported today:

| STACK               | composer | permissions | nginx | default `WRITABLE_DIRS`   |
|---------------------|:--------:|:-----------:|:-----:|--------------------------|
| `php-nginx`         |   yes    |     yes     |  yes  | `storage vendor`         |
| `php-laravel`       |   yes    |     yes     |  yes  | `storage bootstrap/cache`|
| `static-nginx`      |    no    |     yes     |  yes  | *(none)*                 |
| `node-spring-nginx` |    no    |     yes     |  yes  | *(none)*                 |
| `python-nginx`      |    no    |     yes     |  yes  | *(none)*                 |
| `none`              |    no    |     yes     |   no  | *(none)*                 |

Adding another stack is one `case` branch in `apply_stack_defaults()` in
`deploy.sh` — nothing else changes.

#### Prerequisites for `php-nginx`: install PHP & Composer (Debian)

The `php-nginx` deploy assumes PHP (≥ 8.1, with the extensions this app needs),
Composer, git and nginx are already on the server. Install them once:

```bash
# PHP CLI + FPM + the extensions the app requires, plus git/unzip/curl and nginx
sudo apt update
sudo apt install -y \
  curl git unzip nginx \
  php-cli php-fpm php-sqlite3 php-mbstring php-curl php-xml
# php-sqlite3 provides pdo_sqlite (the app's DB driver); mbstring/openssl are used
# by config and PHPMailer. Verify:  php -v  and  php -m | grep -i -E 'sqlite|mbstring'
```

Then install Composer globally (verifying the installer against its published
signature before running it):

```bash
sudo curl -sS https://getcomposer.org/installer -o composer-setup.php
HASH=`curl -sS https://composer.github.io/installer.sig`
echo $HASH
php -r "if (hash_file('SHA384', 'composer-setup.php') === '$HASH') { echo 'Installer verified'; } else { echo 'Installer corrupt'; unlink('composer-setup.php'); } echo PHP_EOL;"

sudo php composer-setup.php --install-dir=/usr/local/bin --filename=composer
rm -f composer-setup.php
```

Check it resolves on `PATH` (the deploy pre-flight also verifies this):

```bash
composer --version
```

#### nginx vhost + PHP-FPM (required — the app is dynamic)

`deploy.sh` pulls code and reloads nginx, but it does **not** write the vhost —
you configure it once on the server. Ready-to-use vhosts are versioned in
[`nginx/`](nginx/) (`daasiot.com.conf` for HTTPS, `daasiot.com.http-only.conf`
to bootstrap before TLS; both target **PHP-FPM 8.4**). The document root must be
the app's **`public/`** dir, and nginx must hand `.php` files to **PHP-FPM**.
Without the `location ~ \.php$` block, nginx serves the PHP *source as a static
file* and every API call (`/api/login.php`, `/api/register.php`, …) returns raw
code instead of JSON — the sign-in / registration modal then shows a generic
"…failed." because the browser can't parse the response.

```nginx
server {
    listen 80;
    server_name daasiot.com;
    root /opt/www/daasiot/public;      # <-- public/, NOT the project root
    index index.html index.php;

    location / {
        try_files $uri $uri/ =404;
    }

    # Execute PHP via PHP-FPM 8.4. The socket MUST match the installed version
    # (check with: ls /run/php/  — e.g. php8.4-fpm.sock).
    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php8.4-fpm.sock;
    }

    # Never serve dotfiles (.env, .git, …). lib/ storage/ vendor/ are already
    # outside public/, so they're unreachable once root is public/.
    location ~ /\.(?!well-known) { deny all; }
}
```

Enable and reload:

```bash
sudo ln -s /etc/nginx/sites-available/daasiot.com /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
```

Verify PHP actually executes (not served as source):

```bash
curl -s -o /dev/null -w '%{http_code} %{content_type}\n' https://daasiot.com/api/session.php
# expect:  200 application/json
# if you see application/octet-stream -> the location ~ \.php$ block is missing/not matched
```

**Troubleshooting `502 Bad Gateway`** on `/api/*.php` — nginx reaches the
`fastcgi_pass` but PHP-FPM doesn't answer. Diagnose on the server:

```bash
systemctl status 'php*-fpm' --no-pager          # is FPM running?
ls /run/php/                                     # which socket really exists
grep -R fastcgi_pass /etc/nginx/sites-enabled/   # which socket the vhost expects
sudo tail -n 30 /var/log/nginx/error.log         # the exact cause, after a failed request
```

| error.log line | cause | fix |
|---|---|---|
| `connect() to unix:/run/php/…sock failed (2: No such file or directory)` | socket missing (wrong version / FPM down) | point `fastcgi_pass` at the real socket from `ls /run/php/`, `systemctl restart php<ver>-fpm` |
| `connect() … failed (13: Permission denied)` | `www-data` can't access the socket | set `listen.owner`/`listen.group = www-data` in FPM `www.conf` |
| `upstream prematurely closed connection` | PHP-FPM crashed on the request | read the fatal in `/var/log/php*-fpm.log` |

`php tools/testenv.php` runs a "Web server" section (Linux only) that flags a
missing/mismatched PHP-FPM socket and a stopped FPM process, and prints the
`curl` check above.

### Stack `node-spring-nginx` (Termotel SaaS)

Stack multi-servizio: **frontend SvelteKit** (adapter-node, un server Node) +
**backend Spring Boot** + **microservizio daas-node** (due jar Java), **PostgreSQL**,
il tutto dietro un **reverse proxy nginx**. Keycloak è esterno. Il deploy non
assume PHP/composer e resta **generico**: le azioni post-deploy specifiche del
progetto sono incapsulate nel comando **Java** (single-file, JDK 21+)
[`tools/postdeploy/PostDeploy.java`](../postdeploy/PostDeploy.java); il
`POST_INSTALL` del `.dep` si limita a invocarlo. La connessione al database è
**parametrizzata dai properties del backend** (non hardcodata): il tool legge
`backend/src/main/resources/application.properties` per il profilo attivo
(`spring.profiles.active`, default `postgres`) e poi `application-<profilo>.properties`
per `spring.datasource.url/username/password`, da cui ricava host/porta/db/utente.
Config di riferimento: [`conf/termotel.dep`](conf/termotel.dep) e vhost
[`nginx/termotel.conf`](nginx/termotel.conf).

I comandi post-deploy:

```bash
java tools/postdeploy/PostDeploy.java build          # npm ci + build (frontend) + mvn package (backend, daas-node)
java tools/postdeploy/PostDeploy.java restart        # systemctl restart dei 3 servizi
java tools/postdeploy/PostDeploy.java db --seed      # schema se assente + seeding se --seed (NON distruttivo)
java tools/postdeploy/PostDeploy.java migrate --seed # MIGRAZIONE COMPLETA: drop + ricostruzione schema (DISTRUTTIVA)
java tools/postdeploy/PostDeploy.java config         # stampa la connessione DB risolta dai properties (diagnostico)
java tools/postdeploy/PostDeploy.java verify         # health-check con retry
```

Flusso per `./deploy.sh termotel`:

1. clone/reset del repo in `TARGET_PATH` (es. `/opt/www/termotel`);
2. `POST_INSTALL` (come root): `PostDeploy.java build`, poi `PostDeploy.java
   restart`, poi (marcato `db:`, quindi saltato da `--no-db`) `PostDeploy.java db
   --seed`;
3. `VERIFY` (come `TARGET_USER`): `PostDeploy.java verify` — health-check con retry
   di `http://127.0.0.1:8084/actuator/health` e `http://127.0.0.1:8090/daas/status`;
4. `nginx -t` + reload del reverse proxy.

> **`db` vs `migrate`**: `db` applica la baseline SOLO se lo schema è assente
> (interroga `schema_info`) — **non distruttivo** sui redeploy; `migrate` applica
> sempre la baseline (DROP + CREATE) **eliminando e ricostruendo** lo schema —
> **distruttivo**, per rebuild consapevoli. In entrambi il seeding avviene solo
> con `--seed`.
> **`--no-db`**: la logica è quella generica di `deploy.sh` e vale anche per
> questo stack — con `./deploy.sh termotel --no-db` il passo marcato `db:` (il
> comando `db`/`migrate` in `POST_INSTALL`) è saltato: nessuna scrittura sul DB.

#### Prerequisiti sul server (Debian)

```bash
sudo apt update
sudo apt install -y curl git nginx postgresql maven openjdk-21-jdk
# Node.js LTS (≥ 20) per il build/serve del frontend adapter-node:
curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
sudo apt install -y nodejs
node -v && npm -v && java -version && mvn -v
```

#### Servizi systemd (da creare UNA VOLTA)

Il deploy fa build + `systemctl restart`, ma non scrive le unit: predisporle una
volta (adattare utente, percorsi, variabili d'ambiente e credenziali DB/Keycloak).

`/etc/systemd/system/termotel-backend.service`:

```ini
[Unit]
Description=Termotel backend (Spring Boot)
After=network.target postgresql.service
[Service]
User=www-data
WorkingDirectory=/opt/www/termotel/backend
# jar prodotto da 'mvn package' (adattare il nome/versione)
ExecStart=/usr/bin/java -jar /opt/www/termotel/backend/target/termotel-backend.jar
Environment=SPRING_PROFILES_ACTIVE=postgres
Restart=on-failure
[Install]
WantedBy=multi-user.target
```

`/etc/systemd/system/termotel-daasnode.service` (analoga, `WorkingDirectory` e
jar in `daas-node/target/…`, porta 8090).

`/etc/systemd/system/termotel-frontend.service` (SvelteKit adapter-node):

```ini
[Unit]
Description=Termotel frontend (SvelteKit adapter-node)
After=network.target
[Service]
User=www-data
WorkingDirectory=/opt/www/termotel/frontend
ExecStart=/usr/bin/node build
Environment=PORT=3000
Environment=ORIGIN=https://termotel.example.com
Restart=on-failure
[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now termotel-backend termotel-daasnode termotel-frontend
```

#### nginx reverse proxy

`deploy.sh` ricarica nginx ma non scrive il vhost. Usare
[`nginx/termotel.conf`](nginx/termotel.conf): instrada `/`→frontend (3000),
`/api`→backend (8084), `/daas`→daas-node (8090), `/kc`→Keycloak. Abilitarlo:

```bash
sudo cp nginx/termotel.conf /etc/nginx/sites-available/termotel
sudo ln -s /etc/nginx/sites-available/termotel /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
```

#### Database PostgreSQL

Basta che il **database esista** (`psql` sul server) e che i **properties del
backend** siano compilati: `PostDeploy.java` legge da lì host/porta/db/utente/
password (nessuna variabile `PG*` da impostare). Il DB va creato una tantum:

```bash
sudo -u postgres createdb termoteldb          # nome = quello in spring.datasource.url
java tools/postdeploy/PostDeploy.java config  # verifica la connessione risolta dai properties
```

Lo **schema/seed** è gestito dai comandi del tool (nel `POST_INSTALL`, marcati
`db:`):

- `db --seed` — applica la baseline `database/termoteldb_plg-v8.sql` **solo se lo
  schema è assente** (interroga `schema_info`): **non distruttivo** sui redeploy;
  semina `database/seed.sql` solo con `--seed`;
- `migrate --seed` — **migrazione completa**: applica sempre la baseline
  (**DROP + CREATE**), elimina e ricostruisce lo schema; **distruttivo**. Da
  wire-are in `POST_INSTALL` (anch'esso `db:`) solo se si vuole il rebuild a ogni
  deploy, oppure da lanciare a mano per un reset controllato;
- `./deploy.sh termotel --no-db` salta l'intero passo `db:` (nessuna scrittura).

Il backend all'avvio valida lo schema (`ddl-auto=validate`, versione attesa
**6**). Il microservizio daas-node usa lo schema dedicato `daasnode` (vedi
`docs/daas-node*.md`).

### Stack `python-nginx`

Servizio **Python** (FastAPI/uvicorn, Flask, qualunque WSGI/ASGI) avviato da una
**sua unit systemd** dietro nginx come **reverse proxy**. Niente PHP/composer: il
virtualenv, la unit e il riavvio stanno in `POST_INSTALL`; nginx fa solo da
reverse proxy e viene ricaricato. Lo stack non assume nessun framework e **non dà
nessuna cartella scrivibile nel repository per default**: un servizio Python tiene
il suo stato (SQLite, upload, cache) in una directory che scrive, e il
`git reset --hard` del deploy la riporterebbe indietro a ogni pubblicazione — lo
stato va tenuto **fuori** da `TARGET_PATH` e collegato con un symlink, oppure
elencato in `WRITABLE_DIRS` solo se davvero git-ignored e ricostruibile. Quel che
serve al progetto lo dichiara il `.dep` (in questo repo non è presente un `.dep`
python-nginx: lo stack resta nello script per riferimento).

### Stack `php-laravel` (ShareForces)

Applicazione **Laravel** servita da **nginx + PHP-FPM**, come `php-nginx` (stessi
prerequisiti PHP/Composer/nginx — vedi la sezione `php-nginx` sopra), ma con il
layout di cartelle scrivibili tipico di Laravel invece di `storage vendor`:

| | `php-nginx` | `php-laravel` |
|---|---|---|
| `WRITABLE_DIRS` | `storage vendor` | `storage bootstrap/cache` |
| `RUNTIME_DIRS` | `storage storage/sessions storage/packages` | `storage` + `storage/framework/{cache,sessions,views}` + `storage/logs` + `bootstrap/cache` |

Perché lo split è diverso da `php-nginx`:

- Laravel scrive in **`storage/`** (log, cache applicativa, sessioni file,
  **view Blade compilate**) e in **`bootstrap/cache/`** (le cache di
  `config:cache` / `route:cache` / `view:cache`). Entrambe devono essere di
  proprietà del web-server user, o il primo `php artisan` fallisce.
- Le sottocartelle di `storage/framework` sono **git-ignored**: un clone fresco
  non le contiene, quindi vanno **create prima del post-install** (`RUNTIME_DIRS`)
  altrimenti `migrate` / `config:cache` muoiono con *"Please provide a valid cache
  path"* o *"failed to open stream"*.
- **`vendor/` non è scrivibile a runtime**: lo popola `composer install` come
  root e l'app lo legge soltanto, quindi non entra in `WRITABLE_DIRS` (a
  differenza dello stack `php-nginx`, dove ci stava).

Il resto (composer, migrazioni, build asset, cache, `nginx -t` + reload) è
identico a `php-nginx`: quello che è specifico dell'app sta nel `.dep`
(`conf/shareforces.dep`) come `POST_INSTALL`/`VERIFY`, tipicamente:

```bash
POST_INSTALL=(
  "npm ci && npm run build"          # asset Vite (serve node/npm sul server)
  "db: php artisan migrate --force"  # saltato da --no-db
  "php artisan config:cache"
  "php artisan route:cache"
  "php artisan view:cache"
  "php artisan storage:link || true"
)
VERIFY=( "php artisan migrate:status" )   # come www-data: valida DB + permessi
```

Il vhost nginx (document root su `public/`, PHP-FPM per i `.php`) si configura una
volta sul server: vale identica la sezione *"nginx vhost + PHP-FPM"* di `php-nginx`.

### `POST_INSTALL` — post-install commands

A bash array of commands run inside `TARGET_PATH` after composer, in order. The
script makes **no** assumption about what to run — each project lists its own
(migrations, cache warmup, asset build). A failing command aborts the deploy.

Prefix an entry with **`db:`** to mark it as a command that touches the
database; `--no-db` then skips exactly those (and only those), for a code-only
update that leaves the DB alone.

```bash
POST_INSTALL=(
  "db: php tools/migrate.php"          # skipped by --no-db
  "php tools/testenv.php --no-mail"    # always runs
)
```

### `VERIFY` — post-permission checks (run as `TARGET_USER`)

A bash array of commands run inside `TARGET_PATH` **after** the permission step
and **as `TARGET_USER`** (via `runuser`/`sudo -u`). Because they run as the web
user, they validate what the live app will actually see. A failing command
aborts the deploy. For `daasiot` this runs the environment self-test:

```bash
VERIFY=( "php tools/testenv.php --no-mail" )
```

> Why separate from `POST_INSTALL`: post-install runs as root before
> permissions (so migrations can write), while verification must run as the
> unprivileged web user afterwards — otherwise a check like "is `storage/`
> writable" would pass as root yet fail for `www-data` at runtime.

### `RUNTIME_DIRS` — dirs created before post-install

Directories (relative to `TARGET_PATH`) the app needs at runtime but that are
**git-ignored**, so a fresh clone/reset doesn't contain them. The deploy creates
them (owned by `TARGET_USER`) *before* `POST_INSTALL`, so migrations can open the
SQLite file. For `php-nginx` the default is `storage storage/sessions
storage/packages`. Set it in the `.dep` to override.

### `WRITABLE_DIRS` — permission targets

The dirs (relative to `TARGET_PATH`) made owned/writable by the web user.
Setting `WRITABLE_DIRS` **replaces** the stack default; `WRITABLE_DIRS_EXTRA` is
always appended. Nothing is hardcoded in the script.

## Changelog

- **1.10.0** — new stack **`php-laravel`** for Laravel apps on nginx + PHP-FPM.
  Same steps as `php-nginx` (composer, permissions, nginx) but with Laravel's
  writable/runtime layout: `WRITABLE_DIRS="storage bootstrap/cache"` and
  `RUNTIME_DIRS` covering `storage/framework/{cache,sessions,views}`,
  `storage/logs` and `bootstrap/cache` (git-ignored, so created before
  post-install); `vendor/` is intentionally NOT writable. Added the case branch
  in `apply_stack_defaults()`, listed it in the unknown-STACK error, plus a README
  section and `conf/shareforces.dep` (Laravel 12 + PostgreSQL). Existing stacks
  (`php-nginx`, `static-nginx`, `node-spring-nginx`, `python-nginx`, `none`) are
  unchanged.
- **1.9.0** — new stack **`python-nginx`** for Python services (FastAPI/uvicorn,
  Flask, …) run by their own systemd unit behind an nginx reverse proxy: added the
  stack profile in `apply_stack_defaults()` (no composer; nginx reverse-proxy
  reload; **no writable repo dir by default** — see below), and it is listed in the
  unknown-STACK error. Existing stacks (`php-nginx`, `static-nginx`,
  `node-spring-nginx`, `none`) are **byte-identical** in behaviour — verified by
  resolving all six profiles before and after.

  First project on it: **SBC Venezia** (rilievo AVM DICOT-CONTE), served under the
  `/sbc-venezia` prefix. The **project-specific** post-deploy logic lives in
  `tools/postdeploy.sh` in the project repo (`venv` / `data` / `config` /
  `service` / `restart` / `verify` / `show`), so `deploy.sh` and the `.dep` stay
  generic: `POST_INSTALL` just invokes it. Added `conf/sbc-venezia.dep` and the
  vhosts `nginx/sbc-venezia.conf` / `nginx/sbc-venezia.http-only.conf`.

  **Why the stack grants no writable repo dir by default.** A Python project keeps
  its state in a directory the service writes to (SQLite, uploads, caches), and
  step 3 does `git reset --hard`: state inside `TARGET_PATH` gets reverted on every
  deploy. Worse when the file is *tracked* — as `data/veneziana.db` is in SBC
  Venezia — because then git actively **restores the committed copy over live
  customer data**, with no error. The `data` step (marked `db:`, so `--no-db`
  skips it) keeps the archive in `SBC_DATA_ROOT` outside the tree and symlinks it
  in, and **verifies the link really is a link**: `ln -sfn` onto an existing
  *directory* creates the link *inside* it and exits 0, which fails silently.
  Verified over three consecutive deploys with a `reset --hard` in between.
- **1.8.0** — new stack **`node-spring-nginx`** for Termotel SaaS (SvelteKit
  adapter-node frontend + Spring Boot backend + daas-node microservice, PostgreSQL,
  behind an nginx reverse proxy): added the stack profile in
  `apply_stack_defaults()` (no composer; nginx reverse-proxy reload), a documented
  `conf/termotel.dep`, the reference vhost `nginx/termotel.conf`, and a README
  section (server prerequisites, systemd units, reverse proxy, PostgreSQL).
  The **project-specific** post-deploy logic lives in a single-file Java command
  `tools/postdeploy/PostDeploy.java` (`build` / `restart` / `db [--seed]` /
  `migrate [--seed]` / `config` / `verify`), so `deploy.sh` and the `.dep` stay
  generic: `POST_INSTALL` just invokes it. The DB connection is **parametrized
  from the backend properties** (`spring.datasource.*`, active profile), not
  hardcoded. `db` applies the baseline only when the schema is absent
  (non-destructive); `migrate` does a full **DROP + CREATE** rebuild
  (destructive); seeding only with `--seed`. The DB step is marked `db:` so the
  generic `--no-db` flag skips it for this stack too. Existing stacks
  (`php-nginx`, `static-nginx`, `none`) unchanged.
- **1.7.1** — docs: nginx vhost + PHP-FPM setup for the `php-nginx` stack
  (document root = `public/`, `location ~ \.php$`, dotfile deny), the
  "served as source"/`502 Bad Gateway` troubleshooting table, and a
  matching "Web server" check section in `testenv.php`.
- **1.7.0** — new `VERIFY` step: commands run as `TARGET_USER` after the
  permission step, so `testenv.php` validates the environment as the real web
  user (moved out of `POST_INSTALL`, which runs as root). Composer install now
  sets `COMPOSER_ALLOW_SUPERUSER=1` to silence its root warning during deploy.
- **1.6.0** — tighter permissions: `WRITABLE_DIRS` now get dirs `750` / files
  `640` (owner+group only), matching `BACKEND.md`, so the DB/log/sessions aren't
  world-readable (was `755`/`644`).
- **1.5.1** — docs: added PHP + Composer install instructions (Debian) as
  prerequisites for the `php-nginx` stack.
- **1.5.0** — fix "unable to open database file" on a fresh install: create the
  git-ignored `RUNTIME_DIRS` (`storage/` & subdirs) before post-install so the
  migration can open the SQLite DB. `lib/db.php` now reports a clear, actionable
  error when the DB directory can't be created or isn't writable.
- **1.4.0** — `--no-db` flag for code-only updates: skips the `db:`-tagged
  `POST_INSTALL` commands (migrations/seed) so an update can be shipped without
  touching the database. Argument parser now accepts options in any position
  (`--no-db`, `-v/--version`, `-h/--help`).
- **1.3.0** — multi-stack: new `STACK` parameter (`php-nginx`, `static-nginx`,
  `none`) drives the default steps and writable dirs, ready for further stacks.
  All permission dirs moved into the `.dep` (`WRITABLE_DIRS` /
  `WRITABLE_DIRS_EXTRA`, nothing hardcoded). Migrations replaced by a general
  `POST_INSTALL` command array defined per-project in the `.dep`.
- **1.2.0** — hardened nginx step: run under root/`sudo` with the right
  privileges, abort without reloading on an invalid config, and print targeted
  fix hints for config errors and reload/service failures (masked unit, service
  not running, no systemd → `nginx -s reload` fallback).
- **1.1.0** — permission pre-flight: when run as root, verify all privileged
  prerequisites (users/groups, writable paths, SSH key, required binaries) and
  abort before any change; warn about needed `sudo` steps when not root.
- **1.0.0** — first release: parametric, per-project `conf/*.dep` configs;
  clone/update, composer, migrate, permissions, nginx reload, optional email.

# Docker deploy

> **Sebyone S.r.l.** — <https://sebyone.it>
> Docker parametric deploy tool
> Version **1.0.0** · Author: Paolo Lo Giacco <p.logacco@sebyone.it>
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.

Deploy parametrico su **Docker Compose**: controparte "container" di
[`../bare/deploy.sh`](../bare/deploy.sh) (bare-metal). Stessa architettura — uno
script, molti progetti, ognuno con la sua config — ma i file di configurazione
hanno estensione **`.ddep`** e i passi sono quelli di un deploy containerizzato
(git pull → build → up → comandi nel container → healthcheck).

## Usage

```bash
./ddeploy.sh <project> [--no-build] [--no-git] [--no-db]
```

- `--no-build` — riavvia i container **senza** ricostruire l'immagine (redeploy veloce).
- `--no-git` — **non** fa `git pull`: usa il codice già presente in locale.
- `--no-db` — salta i comandi `POST_UP` marcati **`db:`** (es. migrazioni), per
  un aggiornamento che non tocca il database.

`./ddeploy.sh` senza argomenti stampa l'uso ed elenca i progetti disponibili
(`conf/*.ddep`). `./ddeploy.sh --version` stampa la versione.

Lo script carica `conf/<project>.ddep` (un file bash `source`d) ed esegue, in
ordine:

1. **Pre-flight** — verifica che `docker` e il plugin **compose** ci siano (accetta
   sia `docker compose` v2 sia `docker-compose` v1), che il daemon risponda, che
   il `COMPOSE_FILE` e l'`ENV_FILE` esistano; se `DOCKER_NETWORK` è dichiarata e
   assente, la **crea**.
2. **Git pull** (`DO_GIT_PULL`, salvo `--no-git`) — `fetch` + `reset --hard
   origin/<branch>` in `PROJECT_ROOT` (usa `REPO_SSH_KEY` se valorizzata).
3. **Build** (`DO_BUILD`, salvo `--no-build`) — `compose build`.
4. **Up** — `compose up -d` (o i flag in `UP_FLAGS`).
5. **Post-up** (`POST_UP`) — ogni comando via `docker compose exec -T <SERVICE>`
   (migrazioni, cache…). Un comando che fallisce aborta con un suggerimento; i
   `db:` sono saltati da `--no-db`.
6. **Healthcheck** (`HEALTHCHECK`) — comandi di verifica nel container; un
   fallimento aborta.
7. **Prune** (`PRUNE_AFTER="yes"`) — `docker image prune -f` finale, opzionale.

## Config files (`conf/*.ddep`)

Ogni progetto ha il suo `conf/<project>.ddep`. In questo repository (la copia
canonica) `conf/` contiene solo il template:

- `conf/example.ddep` — template documentato: copialo per un nuovo progetto.

I `.ddep` dei progetti vivono nei rispettivi repository, accanto alla loro copia
dello strumento. Si può passare anche un percorso a un `.ddep`, o cambiare la
cartella con `DDEPLOY_CONF_DIR`.

### Parametri

| Chiave | Default | Significato |
|---|---|---|
| `SERVICE` | `app` | Servizio compose su cui girano `exec`/health (**obbligatorio**) |
| `COMPOSE_FILE` | `docker-compose.yml` (accanto allo script) | Path al compose, assoluto o relativo a `PROJECT_ROOT` |
| `COMPOSE_PROJECT_NAME` | *(vuoto)* | `-p` di compose |
| `ENV_FILE` | `.env` | Env file, relativo a `PROJECT_ROOT`; passato a compose con `--env-file` |
| `DOCKER_NETWORK` | *(vuoto)* | Rete esterna richiesta: creata se assente |
| `DO_GIT_PULL` | `yes` | `git fetch` + `reset --hard` prima della build (`--no-git` per saltarlo) |
| `REPO_SSH_URL` / `REPO_SSH_KEY` / `BRANCH` | — / — / `main` | Origine e ramo per il pull |
| `DO_BUILD` | `yes` | Build dell'immagine (`--no-build` per saltarlo) |
| `BUILD_ARGS` | *(vuoto)* | Arg extra per `compose build` (es. `--no-cache`) |
| `UP_FLAGS` | `-d` | Flag per `compose up` |
| `PRUNE_AFTER` | `no` | `docker image prune -f` a fine deploy |
| `POST_UP` | `()` | Comandi `exec` nel container (prefisso `db:` = saltabile con `--no-db`) |
| `HEALTHCHECK` | `()` | Comandi di verifica nel container |
| `SITE_URL` | *(vuoto)* | Informativo, stampato a fine deploy |

`PROJECT_ROOT` è la root del repo (3 livelli sopra lo script: `tools/devops/docker`
→ root); i percorsi relativi di `COMPOSE_FILE`/`ENV_FILE` sono risolti da lì.

## File dell'immagine (forniti dal progetto)

`ddeploy.sh` è generico: **non** contiene l'immagine. Ogni progetto mette nella
propria cartella `tools/devops/docker/` i file specifici, che `COMPOSE_FILE` nel
`.ddep` referenzia:

| File | Ruolo |
|---|---|
| `Dockerfile` | Build dell'immagine del progetto (runtime, estensioni, asset) |
| `docker-compose.yml` | Servizio principale, porte, volumi, reti |
| `docker-entrypoint.sh` | Azioni all'avvio del container (attesa DB, migrazioni, cache…) |
| `Caddyfile` *(se FrankenPHP)* | Config del server HTTP interno |
| `.env.production.example` | Modello di `.env` |
| `nginx/` | Vhost dell'host (reverse proxy + TLS) verso il container |

Esempio completo (Laravel + FrankenPHP + PostgreSQL): il repository **ShareForces**.

## Esempio

```bash
cd tools/devops/docker

# prima volta: crea la rete e il .env
docker network create apcsuite            # (ddeploy la crea comunque se manca)
cp .env.production.example ../../../.env   # poi compila i segreti + APP_KEY

# deploy completo
./ddeploy.sh shareforces

# redeploy di solo codice (immagine invariata), senza toccare il DB
./ddeploy.sh shareforces --no-build --no-db
```

## Rapporto con l'entrypoint

`docker-entrypoint.sh` esegue già migrazioni e cache a **ogni avvio** del
container: il minimo per far ripartire il servizio da solo. `ddeploy.sh` rende il
deploy **deterministico e controllabile** — build su richiesta, migrazioni
esplicite e saltabili con `--no-db`, healthcheck che aborta se qualcosa non va —
ed è il punto d'ingresso consigliato per pubblicare/aggiornare.

## Changelog

- **1.0.0** — prima release: deploy Docker parametrico per-progetto via
  `conf/*.ddep`, con la stessa architettura di `bare/deploy.sh`. Pre-flight
  (docker/compose/daemon/env/rete), git pull opzionale, build, up, `POST_UP` via
  `exec` (tag `db:` + `--no-db`), `HEALTHCHECK`, prune opzionale. Flag `--no-build`
  e `--no-git`.

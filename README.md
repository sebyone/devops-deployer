<p align="center">
  <img src="docs/logo-blu.png" alt="Sebyone" width="220">
</p>

# devops-deployer

> **Sebyone S.r.l.** — <https://sebyone.it> · proprietary, © 2026 Sebyone S.r.l.

Strumento di deploy parametrico, in due varianti:

| Cartella | Strumento | Config | Runtime |
|---|---|---|---|
| [`bare/`](bare/) | `deploy.sh` | `conf/*.dep` | app sul server (nginx + PHP-FPM / systemd) |
| [`docker/`](docker/) | `ddeploy.sh` | `conf/*.ddep` | app in container (Docker Compose) |

Stessa filosofia in entrambe: **un solo script, molti progetti**, ognuno
descritto da un file di configurazione. Questo repository è la **copia canonica**
dello strumento: le modifiche si fanno qui e da qui si allineano le copie nei
progetti.

---

## Avvio rapido sul server (`wget`)

Sul server di deploy, scarica lo script `deploy.sh` e rendilo eseguibile:

```bash
# crea la cartella dello strumento e scarica lo script bare-metal
sudo mkdir -p /opt/deployer/bare/conf
cd /opt/deployer/bare
sudo wget -O deploy.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/bare/deploy.sh
sudo chmod +x deploy.sh

# variante Docker (se pubblichi in container):
sudo mkdir -p /opt/deployer/docker/conf
sudo wget -O /opt/deployer/docker/ddeploy.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/docker/ddeploy.sh
sudo chmod +x /opt/deployer/docker/ddeploy.sh
```

> **Repository privato.** `sebyone/devops-deployer` è privato: il `wget` diretto
> funziona solo se il file è raggiungibile (repo reso accessibile o URL con
> token). In alternativa, clona con una deploy key:
> `git clone git@github.com:sebyone/devops-deployer.git /opt/deployer`.
> Con un token: `wget --header="Authorization: token <TOKEN>" -O deploy.sh <raw-url>`.

Verifica:

```bash
./deploy.sh --version      # deploy.sh vX.Y.Z — Sebyone S.r.l.
./deploy.sh                # uso + elenco progetti configurati (conf/*.dep)
```

Da qui in avanti aggiungi un file di configurazione per **ogni progetto** da
pubblicare sul server (vedi [Deploy di più progetti](#deploy-di-più-progetti)).

---

## Strumento vs progetto

Lo strumento è **generico** e non contiene logica di un progetto specifico:

```
devops-deployer/
├── bare/
│   ├── deploy.sh             script di deploy bare-metal
│   ├── README.md             doc + changelog dello strumento bare
│   └── conf/example.dep      template di configurazione
└── docker/
    ├── ddeploy.sh            script di deploy Docker
    ├── README.md             doc + changelog dello strumento docker
    └── conf/example.ddep     template di configurazione
```

Ogni **progetto** che usa lo strumento fornisce, nel proprio repository:

1. **La configurazione** — `conf/<progetto>.dep` (bare) e/o `conf/<progetto>.ddep`
   (docker), partendo da `conf/example.*`.
2. **I tool di progetto** richiamati dalla config — tipicamente `tools/testenv.php`
   (self-test ambiente) e `tools/postdeploy.sh` (provisioning/azioni): sono
   **specifici** del progetto (estensioni, DBMS, cartelle scrivibili, build) e lo
   strumento li **invoca**, non li contiene.
3. **(bare)** i vhost nginx del progetto; **(docker)** `Dockerfile` /
   `docker-compose.yml` / entrypoint del progetto.

> **Regola pratica:** se un file sa *cos'è* il progetto → sta nel repo del
> progetto (config `conf/<progetto>.*` e `tools/…`). Se è la meccanica del deploy
> uguale per tutti → sta qui.

---

## Installare lo strumento in un progetto

1. **Copia lo strumento** nel repo del progetto:
   ```bash
   cp -r <path>/devops-deployer  <progetto>/tools/devops
   ```
   (Oppure aggiungilo come git submodule / subtree, se preferito.)

2. **Crea la config del progetto** dai template:
   ```bash
   cp tools/devops/bare/conf/example.dep     tools/devops/bare/conf/<progetto>.dep
   cp tools/devops/docker/conf/example.ddep  tools/devops/docker/conf/<progetto>.ddep
   ```
   e compila i campi (repo, target/service, stack, `POST_INSTALL`/`POST_UP`, …).

3. **Aggiungi i tool di progetto** in `tools/` (se servono) e falli combaciare
   con i comandi scritti nella config (`VERIFY`, `POST_INSTALL`, `HEALTHCHECK`).

4. **(bare)** metti i vhost in `tools/devops/bare/nginx/`; **(docker)** aggiungi
   `Dockerfile`/`docker-compose.yml` in `tools/devops/docker/`.

Verifica che lo strumento veda il progetto:

```bash
tools/devops/bare/deploy.sh       # elenca i progetti (.dep)
tools/devops/docker/ddeploy.sh    # elenca i progetti (.ddep)
```

---

## Deploy di più progetti

Sul server, **un solo `deploy.sh`** pubblica quanti progetti vuoi: ognuno è
descritto da un file `conf/<progetto>.dep` accanto allo script. Il flusso, dopo
l'[avvio rapido](#avvio-rapido-sul-server-wget):

**1. Aggiungi la configurazione di ogni progetto.** Scarica il template una volta
e copialo per ciascun progetto, poi compila i campi:

```bash
cd /opt/deployer/bare/conf
sudo wget -O example.dep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/bare/conf/example.dep

sudo cp example.dep shareforces.dep      # un .dep per progetto
sudo cp example.dep altroprogetto.dep
sudo nano shareforces.dep                # REPO_SSH_URL, TARGET_PATH, STACK, POST_INSTALL…
```

Campi minimi in ogni `.dep`: `REPO_SSH_URL` (repo del progetto), `TARGET_PATH`
(dove clonarlo sul server), `STACK` (profilo: `php-laravel`, `php-nginx`,
`static-nginx`, `node-spring-nginx`, `python-nginx`, `none`). Tutto il resto
eredita i default dello stack o si personalizza (`POST_INSTALL`, `VERIFY`, …).

**2. Il progetto deve supportare il tool.** Basta che nel suo repository ci siano
la config corrispondente e gli eventuali tool richiamati (`tools/testenv.php`,
`tools/postdeploy.sh`) — vedi [Strumento vs progetto](#strumento-vs-progetto).

**3. Pubblica.** Un progetto qualsiasi tra quelli configurati:

```bash
cd /opt/deployer/bare
sudo ./deploy.sh shareforces             # deploy completo (con migrazioni)
sudo ./deploy.sh shareforces --no-db     # solo codice/asset: non tocca il DB
sudo ./deploy.sh altroprogetto           # un altro progetto, stesso script
```

`./deploy.sh` senza argomenti elenca tutti i progetti configurati (`conf/*.dep`).

**Variante Docker:** identica, con `ddeploy.sh` e i file `conf/*.ddep`:

```bash
cd /opt/deployer/docker
./ddeploy.sh <progetto>                  # build + up + post-up + healthcheck
./ddeploy.sh <progetto> --no-build       # redeploy senza rebuild
```

**Aggiornare lo strumento** all'ultima versione (rifà il `wget`):

```bash
cd /opt/deployer/bare && sudo wget -O deploy.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/bare/deploy.sh
```

Parametri, passi e troubleshooting nei README delle due varianti:
[`bare/README.md`](bare/README.md) e [`docker/README.md`](docker/README.md).

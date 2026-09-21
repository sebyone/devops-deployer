# devops-deployer

> **Sebyone S.r.l.** — <https://sebyone.it> · proprietary, © 2026 Sebyone S.r.l.
> Version **2.1.0** · Author: Paolo Lo Giacco <p.logacco@sebyone.it>

Strumento di deploy parametrico per gli ambienti di **test, stage e locale**:
**un solo script**, molti progetti, due runtime. Pubblica un progetto
direttamente dalla sua **repository GitHub di sviluppo** (`fetch` + `reset
--hard` su un ramo). Ogni progetto è descritto da un file di configurazione, e
l'estensione del file decide come viene pubblicato:

| Config | Modalità | Runtime |
|---|---|---|
| `.deps/<progetto>.dep` | **bare** | app sul server (nginx + PHP-FPM / systemd) |
| `.deps/<progetto>.ddep` | **docker** | app in container (Docker Compose) |

```bash
./deployer.sh <progetto>              # deploy
./deployer.sh <progetto> --rollback   # torna al deploy precedente
./deployer.sh --update                # aggiorna lo strumento
./deployer.sh --help                  # tutti i comandi, autore e versione
```

> ## ⚠️ Non per la produzione
>
> `deployer.sh` serve a pubblicare su **test, stage e ambienti locali**, e lo fa
> prendendo il codice dalla repository di sviluppo: `fetch` + `reset --hard` su
> un ramo. Pubblica quindi **quello che il ramo contiene in quel momento**, non
> un artefatto versionato e riproducibile — ed è esattamente ciò che serve per
> provare in fretta un branch su un ambiente di prova.
>
> **La produzione si installa dai pacchetti di rilascio**, non dalle repository
> di sviluppo: una build produce un artefatto versionato, è *quell'artefatto* a
> essere testato e approvato, e sono gli stessi byte a finire su ogni macchina di
> produzione. Puntare questo strumento a un ambiente di produzione toglie proprio
> la garanzia che rende un rilascio tale: sapere, e poter rifare, esattamente
> cosa è stato installato.

Questo repository è la **copia canonica** dello strumento: le modifiche si fanno
qui, e sui server si allineano con `--update`.

- **[INSTALL.md](INSTALL.md)** — scaricare e installare lo strumento su Linux, in
  breve: requisiti, primo progetto, aggiornamento.
- **[docs/DEPLOYER.md](docs/DEPLOYER.md)** — la guida, in due parti: *lo
  strumento* (parametri, profili `STACK`, prerequisiti, troubleshooting) e *come
  rendere compatibile un progetto* (cartelle, config, i tool `postdeploy` /
  `testenv` da fornire).
- **[CHANGELOG.md](CHANGELOG.md)** — storico delle versioni e note di migrazione.

---

## Comandi e opzioni

`<progetto>` è il nome base della config, oppure il percorso a un file
`.dep`/`.ddep`.

### Comandi

| Comando | Effetto |
|---|---|
| `./deployer.sh <progetto>` | Pubblica il progetto |
| `./deployer.sh <progetto> --rollback` | Ripubblica il commit del **deploy precedente** |
| `./deployer.sh <progetto> --history` | Mostra i deploy registrati e il target di `--rollback` |
| `./deployer.sh --update` | Aggiorna lo script stesso dal repository Sebyone |
| `./deployer.sh --list` | Elenca i progetti configurati con la loro modalità |
| `./deployer.sh --help`, `-h` | Riferimento completo: descrizione, autore, versione, licenza, comandi, passi, esempi |
| `./deployer.sh --version`, `-v` | Stampa la versione |

### Opzioni di deploy

| Opzione | Modalità | Effetto |
|---|---|---|
| `--no-db` | entrambe | **Aggiornamento di solo codice**: salta i comandi marcati `db:` in `POST_INSTALL`/`POST_UP` (migrazioni, seed). Il database non viene toccato. |
| `--no-git` | entrambe | Pubblica il codice già su disco, senza fetch. |
| `--no-rollback` | entrambe | In caso di errore lascia l'albero alla versione fallita, invece di ripristinare il commit precedente (il default è ripristinare). |
| `--dry-run` | entrambe | Stampa i passi senza cambiare nulla. |
| `--no-build` | docker | Riavvia i container senza ricostruire l'immagine. |

Le opzioni si possono combinare e stanno in qualunque posizione:
`./deployer.sh shareforces --no-db --dry-run`.

> Un secondo `--rollback` va un passo **più indietro**, non torna al commit
> difettoso: il rollback viene registrato a sua volta nello storico. E il
> rollback ripristina **solo il codice** — le migrazioni non vengono annullate, va
> dichiarato in `ROLLBACK_CMDS` (vedi [DEPLOYER.md](docs/DEPLOYER.md)).

### Codici di uscita e variabili d'ambiente

| Codice | Significato |
|---|---|
| `0` | Deploy (o rollback, update, list, help) riuscito |
| `1` | Errore: passo fallito, opzione sconosciuta, config non trovata |
| `2` | Invocazione senza progetto (stampa l'uso breve) |

`--help` scrive su **stdout** ed esce `0`, così si può passare a `less` o `grep`;
l'uso breve degli errori va su stderr.

| Variabile | Default | Significato |
|---|---|---|
| `DEPLOYER_CONF_DIR` | `<script-dir>/.deps` | Cartella delle configurazioni |
| `DEPLOYER_STATE_DIR` | `<script-dir>/.state` | Storico dei deploy (serve a `--rollback`) |
| `DEPLOYER_UPDATE_URL` | `…/main/linux/debian/deployer.sh` | Sorgente di `--update`: valorizzala con un URL che porta un token se il repo privato non è raggiungibile altrimenti |

---

## Novità della 2.1.0

- **Le configurazioni stanno in `.deps/`** (era `conf/`), sempre accanto allo
  script. Il punto iniziale la rende **nascosta**: serve `ls -a`.
  `DEPLOYER_CONF_DIR` continua a sovrascrivere il percorso.
- **Nel repository script e template stanno in `linux/debian/`**: il percorso
  dichiara la piattaforma. Sul server il layout non cambia — `/opt/deployer` con
  `.deps/` e `.state/` accanto. Cambiano solo gli URL di download, e `--update`
  punta già al percorso nuovo. Nuovo `DEPLOYER_UPDATE_URL` per usare un URL con
  token.
- **Ambito dichiarato**: test, stage e locale, non produzione (vedi il riquadro a
  inizio pagina). Nessun cambiamento di comportamento — ora è scritto in `--help`,
  nei documenti e nei template.
- **Documentazione riorganizzata**: `DEPLOYER.md` e `ONBOARDING-PROGETTO.md`
  diventano un'unica guida in due parti; nuovi `INSTALL.md` e `CHANGELOG.md`.

### Aggiornare dalla 2.0.0

> **Servono due passaggi manuali, una volta sola per server**: la copia 2.0.0
> installata non sa né dove sta lo script nuovo né dove cercare le
> configurazioni, quindi il suo `--update` fallisce (senza toccare nulla).

```bash
cd /opt/deployer

# 1. scarica a mano dal percorso nuovo
sudo wget -O deployer.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
sudo chmod +x deployer.sh && ./deployer.sh --version   # deve dire v2.1.0

# 2. sposta le configurazioni
sudo mv conf .deps
./deployer.sh --list                                   # deve rielencare i progetti
```

Da qui in poi `./deployer.sh --update` funziona di nuovo da solo. In alternativa
al passo 2, lascia la cartella dov'è e valorizza
`DEPLOYER_CONF_DIR=/opt/deployer/conf`.

---

## Novità della 2.0.0

La 2.0.0 unifica `bare/deploy.sh` (v1.10.0) e `docker/ddeploy.sh` (v1.0.0) in un
unico `deployer.sh`, con **una sola versione** da tenere allineata:

- **Un solo script, due modalità** — l'estensione della config (`.dep` / `.ddep`)
  seleziona la modalità. Config, checkout git, rollback, `--no-db`, verifiche e
  `--update` sono codice condiviso: solo i passi specifici del runtime divergono.
- **Rollback** — se un passo fallisce *dopo* che il codice è stato sostituito, il
  commit che era in servizio viene ripristinato e rimesso in esercizio.
  `--rollback` lo fa a richiesta, `--history` mostra i deploy registrati.
- **`--update`** — scarica l'ultima versione dello script dal repository Sebyone,
  la valida (shebang, sintassi, versione dichiarata) e la sostituisce tenendo un
  `.bak`. Un download troncato o una pagina d'errore non arrivano mai sul file in
  esecuzione.
- **Docker: incongruenze risolte** — `PROJECT_ROOT` ora è **obbligatorio ed
  esplicito** (la v1 lo indovinava come "3 livelli sopra lo script", che con lo
  strumento installato in `/opt/deployer` diventava `/`); l'`.env` può non essere
  richiesto (`ENV_FILE_REQUIRED`); build/up/post-up/healthcheck falliti fanno
  rollback; `PROJECT_ROOT` inesistente e compose mancante danno errori
  azionabili invece di comportamenti impliciti.
- **`HTTP_CHECK`** — verifiche fatte **dall'host** con curl, con retry: provano
  che il servizio risponde attraverso porta pubblicata, reverse proxy e TLS, cosa
  che un check dentro il container non può dimostrare. Disponibile in entrambe le
  modalità.
- **`--dry-run`** — stampa i passi senza cambiare nulla.

### Migrare dalla 1.x

Le cartelle `bare/` e `docker/` non esistono più: nel repository script e
template stanno in `linux/debian/`. **Sul server il layout non cambia**: lo
script si installa in `/opt/deployer` con `.deps/` accanto.

```bash
cd /opt/deployer
sudo wget -O deployer.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
sudo chmod +x deployer.sh
sudo mkdir -p .deps
sudo mv bare/conf/*.dep docker/conf/*.ddep .deps/ 2>/dev/null  # sposta le config
sudo rm -rf bare docker                                        # via il vecchio
./deployer.sh --list                                           # verifica
```

I `.dep` esistenti funzionano **senza modifiche**: stack, toggle `DO_*`,
`POST_INSTALL`, `VERIFY`, `WRITABLE_DIRS` e `RUNTIME_DIRS` sono invariati, e il
rollback è attivo di default senza dover configurare nulla.

I `.ddep` richiedono **una modifica obbligatoria**: aggiungere `PROJECT_ROOT` con
il percorso assoluto del checkout del progetto. Senza, il deploy si ferma subito
con un errore esplicito invece di risolvere i percorsi da `/`.

```bash
# nel .ddep, aggiungere:
PROJECT_ROOT="/opt/www/progetto"
```

Cambia anche il nome dei comandi: `./deploy.sh <p>` e `./ddeploy.sh <p>`
diventano entrambi `./deployer.sh <p>`.

---

## Installazione sul server

```bash
sudo mkdir -p /opt/deployer/.deps
cd /opt/deployer
sudo wget -O deployer.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
sudo chmod +x deployer.sh
```

> **Nel repository lo script sta in `linux/debian/`**, il percorso dichiara la
> piattaforma su cui è costruito e provato. **Sul server si installa senza quel
> percorso**, in `/opt/deployer`, con `.deps/` accanto: è dalla cartella dello
> script che vengono risolte le configurazioni (`.deps/`) e lo storico
> (`.state/`). Entrambe iniziano con un punto: `ls` normale non le mostra.

> **Repository privato.** `sebyone/devops-deployer` è privato: il `wget` diretto
> funziona solo se il file è raggiungibile (repo reso accessibile o URL con
> token). In alternativa, clona con una deploy key:
> `git clone git@github.com:sebyone/devops-deployer.git /opt/deployer`.
> Con un token: `wget --header="Authorization: token <TOKEN>" -O deployer.sh <raw-url>`.
> Lo stesso vale per `--update`: se il download restituisce una pagina HTML
> anziché lo script, viene rifiutato e lo strumento resta quello installato.

Verifica:

```bash
./deployer.sh --version    # deployer.sh v2.1.0 — Sebyone S.r.l.
./deployer.sh --help       # riferimento completo: comandi, opzioni, esempi
./deployer.sh --list       # elenco progetti configurati, con la loro modalità
```

Da qui in avanti aggiungi un file di configurazione per **ogni progetto** da
pubblicare.

---

## Strumento vs progetto

Lo strumento è **generico** e non contiene logica di un progetto specifico:

```
devops-deployer/
├── linux/debian/          lo strumento per Debian (la piattaforma è nel percorso)
│   ├── deployer.sh        lo script (unica versione, entrambe le modalità)
│   └── .deps/            le configurazioni (nascosta: serve `ls -a`)
│       ├── example.dep    template bare — copialo in .deps/<progetto>.dep
│       └── example.ddep   template docker — copialo in .deps/<progetto>.ddep
├── docs/
│   └── DEPLOYER.md        la guida: lo strumento + onboarding di un progetto
├── INSTALL.md             installazione su Linux
├── CHANGELOG.md           storico delle versioni
└── README.md
```

`linux/debian/` rispecchia il layout d'installazione — script e `.deps/` accanto,
come in `/opt/deployer` — e lascia spazio a un'eventuale porta su un'altra
piattaforma **di fianco** a questa, non al posto di questa.

Ogni **progetto** che usa lo strumento fornisce, nel proprio repository:

1. **La configurazione** — `.deps/<progetto>.dep` (bare) e/o `.deps/<progetto>.ddep`
   (docker), partendo da `.deps/example.*`.
2. **I tool di progetto** richiamati dalla config — tipicamente `tools/testenv.php`
   (self-test ambiente) e `tools/postdeploy.sh` (provisioning/azioni): sono
   **specifici** del progetto (estensioni, DBMS, cartelle scrivibili, build) e lo
   strumento li **invoca**, non li contiene.
3. **(bare)** i vhost nginx del progetto; **(docker)** `Dockerfile` /
   `docker-compose.yml` / entrypoint del progetto.

> **Regola pratica:** se un file sa *cos'è* il progetto → sta nel repo del
> progetto (config e `tools/…`). Se è la meccanica del deploy uguale per tutti →
> sta qui.

Guida completa all'onboarding di un nuovo progetto — struttura delle cartelle,
contratto che i tool devono rispettare, esempi e errori tipici: **[Parte II della
guida](docs/DEPLOYER.md#parte-ii--rendere-compatibile-un-progetto)**.

---

## Deploy di più progetti

Sul server, **un solo `deployer.sh`** pubblica quanti progetti vuoi. Scarica i
template una volta e copiali per ciascun progetto:

```bash
cd /opt/deployer/.deps
sudo wget -O example.dep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.dep
sudo wget -O example.ddep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.ddep

sudo cp example.dep  shareforces.dep     # un progetto bare
sudo cp example.ddep altroprogetto.ddep  # un progetto docker
sudo nano shareforces.dep                # REPO_SSH_URL, TARGET_PATH, STACK, POST_INSTALL…
```

Campi minimi:

- **bare** (`.dep`) — `REPO_SSH_URL`, `TARGET_PATH`, `STACK` (profilo:
  `php-laravel`, `php-nginx`, `static-nginx`, `node-spring-nginx`,
  `python-nginx`, `none`). Tutto il resto eredita i default dello stack.
- **docker** (`.ddep`) — `PROJECT_ROOT`, `SERVICE` e un `COMPOSE_FILE` esistente.

Poi pubblica — lo stesso comando per entrambe le modalità:

```bash
cd /opt/deployer
sudo ./deployer.sh shareforces              # deploy completo (con migrazioni)
sudo ./deployer.sh shareforces --no-db      # solo codice/asset: non tocca il DB
sudo ./deployer.sh altroprogetto            # progetto docker, stesso script
sudo ./deployer.sh altroprogetto --no-build # redeploy senza rebuild
sudo ./deployer.sh shareforces --dry-run    # mostra i passi, non cambia nulla
```

Se qualcosa va storto:

```bash
sudo ./deployer.sh shareforces --history    # i deploy registrati
sudo ./deployer.sh shareforces --rollback   # torna al precedente
```

**Aggiornare lo strumento:**

```bash
cd /opt/deployer && sudo ./deployer.sh --update
```

Parametri, passi, stack e troubleshooting: **[DEPLOYER.md](docs/DEPLOYER.md)**.

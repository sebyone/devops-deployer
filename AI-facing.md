# AI-facing.md — istruzioni per agenti AI

> **Sebyone S.r.l.** — `deployer.sh` v3.6.2 · © 2026 Sebyone S.r.l.
> Riferimento umano: [docs/DEPLOYER.md](docs/DEPLOYER.md) · installazione:
> [INSTALL.md](INSTALL.md)

**A chi serve questo file.** Sei un agente AI che lavora sul repository di un
**progetto** (non su questo) e devi renderlo pubblicabile con `deployer.sh`.
Qui trovi il contratto da rispettare, la struttura da creare e i file da
scrivere, con criteri verificabili.

**Cosa NON devi fare:** non copiare `deployer.sh` dentro il progetto se sul
server esiste già un'installazione centralizzata; non inventare parametri di
configurazione (l'elenco completo è nella Parte I della guida); non far scrivere
al deploy i vhost nginx o le unit systemd — vanno predisposti una volta sul
server, il deploy li ricarica soltanto.

**Ambito:** `deployer.sh` pubblica su **test, stage e locale** prendendo il
codice dalla repository di sviluppo (`fetch` + `reset --hard` su un ramo). Non è
uno strumento di produzione: quella si installa dai pacchetti di rilascio. Se il
compito che ti è stato dato riguarda la produzione, fermati e segnalalo.

---

## 1. Decisioni da prendere prima di scrivere

Rispondi a queste domande **leggendo il progetto**, non per assunzione:

| Domanda | Come rispondere | Conseguenza |
|---|---|---|
| L'app gira sul server o in container? | Esiste `docker-compose.yml` / `Dockerfile`? | `.dep` (bare) vs `.ddep` (docker) |
| Che stack è? | Linguaggio, framework, presenza di `composer.json` / `package.json` / `pom.xml` | Valore di `STACK` |
| Ha una build? | Script in `package.json`, `pom.xml` | Serve `POST_INSTALL` e un tool `postdeploy` |
| Ha uno schema DB? | `database/`, `migrations/`, `*.sql` | Serve un set `db:` e idempotenza |
| Cosa scrive a runtime? | Log, cache, upload, SQLite | `RUNTIME_DIRS` / `WRITABLE_DIRS`, o stato **fuori** dall'albero |

`STACK` (solo modalità bare) ammette **solo** questi valori — un valore non
previsto è un errore fatale, non un default silenzioso:

| Se il progetto è… | usa | composer | nginx | scrivibili di default |
|---|---|:--:|:--:|---|
| Laravel su nginx + PHP-FPM | `php-laravel` | sì | sì | `storage bootstrap/cache` |
| PHP generico su nginx + PHP-FPM | `php-nginx` | sì | sì | `storage vendor` |
| sito statico | `static-nginx` | no | sì | *(nessuna)* |
| SvelteKit + Spring Boot dietro reverse proxy | `node-spring-nginx` | no | sì | *(nessuna)* |
| servizio Python (FastAPI, Flask) + systemd | `python-nginx` | no¹ | sì | *(nessuna)* |
| nessuna delle precedenti | `none` | no | **no** | *(nessuna)* |

¹ `python-nginx` non usa composer ma accende **`DO_VENV`**: il deploy crea il
virtualenv (`VENV_PATH`, default `.venv`) e installa `VENV_REQUIREMENTS`
(default `requirements.txt`). **Non** mettere la creazione del venv in
`POST_INSTALL`: lo fa già il deploy. Richiama l'interprete per percorso
(`.venv/bin/python …`), anche nella unit systemd.

Come riconoscerli leggendo il repository:

- `composer.json` **e** `artisan` → `php-laravel`
- `composer.json` senza `artisan` → `php-nginx`
- solo HTML/CSS/JS già buildati, nessun runtime → `static-nginx`
- `package.json` con `@sveltejs/adapter-node` **e** `pom.xml` → `node-spring-nginx`
- `requirements.txt` / `pyproject.toml` con un server ASGI/WSGI → `python-nginx`
- combinazioni che non rientrano → `none`, e dichiara **tutto** nella config

Due trappole, se scegli `python-nginx` o `none`: nessuna cartella del repo è
scrivibile per default, e il deploy fa `git reset --hard`. Lo stato che il
servizio scrive dentro l'albero viene riportato indietro a ogni pubblicazione —
vedi [§5](#5-idempotenza-il-deploy-rigira-ogni-volta).

---

## 2. Struttura da creare nel progetto

```
<progetto>/
├── tools/
│   ├── devops/
│   │   └── .deps/
│   │       └── <progetto>.dep        # o .ddep — LA config, versionata col codice
│   ├── postdeploy/
│   │   ├── PostDeploy.java           # o postdeploy.sh / .php — un solo file
│   │   └── README.md                 # doc del tool, accanto al tool
│   ├── testenv.php                   # self-test ambiente (o equivalente)
│   └── nginx/
│       └── <progetto>.conf           # vhost di riferimento (non applicato dal deploy)
├── database/
│   ├── schema-v<N>.sql
│   └── seed.sql                      # idempotente
└── …
```

> La cartella `.deps` inizia con un punto: usa `ls -a`. Dopo il checkout il
> deploy confronta la `CONF_REVISION` di questa copia con quella della config in
> uso sul server, e avvisa se divergono.

> **La config che scrivi nel progetto è la fonte dei passi del deploy.** Chi
> amministra il server la porta in uso con `deployer.sh <progetto> --import`, che
> prende da qui `STACK`, `POST_INSTALL`/`POST_UP`, `VERIFY` e `CONF_REVISION`, e
> conserva invece i valori della macchina (`TARGET_PATH`, `TARGET_USER`,
> `REPO_SSH_KEY`, `NGINX_VHOST`…). Per questo **alza `CONF_REVISION` ogni volta
> che la modifichi**: è il segnale che fa accorgere del disallineamento.

---

## 3. Il file di configurazione

È bash `source`d: `KEY=value`, **niente spazi attorno a `=`**. È codice
privilegiato, eseguito come root: mode `600`.

### Campi obbligatori

| Modalità | Obbligatori |
|---|---|
| **bare** (`.dep`) | `REPO_SSH_URL`, `TARGET_PATH`, `STACK` valido |
| **docker** (`.ddep`) | `PROJECT_ROOT` (**assoluto**), `SERVICE`, un `COMPOSE_FILE` esistente |

### Modello bare da adattare

```bash
MIN_DEPLOYER_VERSION="2.3.0"      # se usi i set db: con label
CONF_REVISION="1"                 # alzalo a ogni modifica di questo file

STACK="php-laravel"
REPO_SSH_URL="git@github.com:org/<progetto>.git"
BRANCH="main"
TARGET_PATH="/opt/www/<progetto>"
TARGET_USER="www-data"
TARGET_GROUP="www-data"

# Provisioning: come root, in TARGET_PATH, in ordine.
POST_INSTALL=(
  "npm ci && npm run build"
  "db: php artisan migrate --force"          # set "default"
  "db:seed php artisan db:seed"              # set "seed": gira SOLO con --db:seed
  "php artisan config:cache"
)

# Verifica: come TARGET_USER, dopo i permessi.
VERIFY=( "php tools/testenv.php --no-mail" )

# Verifica dall'host: prova vhost, TLS, routing.
HTTP_CHECK=( "https://<progetto>.example.com/ 200" )

# Cosa rimette in servizio il codice precedente dopo un rollback.
ROLLBACK_CMDS=(
  "php artisan migrate:rollback --force --step=1"
  "php artisan config:cache"
)

NGINX_VHOST="/etc/nginx/sites-enabled/<progetto>"
SITE_URL="https://<progetto>.example.com"
```

### Modello docker da adattare

```bash
MIN_DEPLOYER_VERSION="2.3.0"
CONF_REVISION="1"

PROJECT_ROOT="/opt/www/<progetto>"      # ASSOLUTO e obbligatorio
SERVICE="app"
COMPOSE_FILE="docker/docker-compose.yml"
ENV_FILE=".env"
ENV_FILE_REQUIRED="yes"

POST_UP=(
  "db: php artisan migrate --force"
  "db:seed php artisan db:seed"
  "php artisan config:cache"
)
HEALTHCHECK=( "php artisan about" )
HTTP_CHECK=( "http://127.0.0.1:8080/up" )
```

### Dove va cosa — la regola

| Il comando… | Va in | Gira come | Quando |
|---|---|---|---|
| costruisce, migra, riavvia | `POST_INSTALL` / `POST_UP` | **root** / nel container | prima dei permessi |
| tocca il database, **a ogni deploy** | prefisso **`db:`** (set `default`) | idem | saltabile con `--no-db` |
| tocca il database, **solo su richiesta** | prefisso **`db:<label>`** | idem | gira **solo** con `--db:<label>`: è opt-in |
| verifica l'ambiente dell'app | `VERIFY` | **`TARGET_USER`** | dopo i permessi |
| verifica il servizio HTTP | `HTTP_CHECK` | dall'**host** | per ultimo |
| rimette in servizio il codice vecchio | `ROLLBACK_CMDS` | come sopra | solo dopo un rollback |

**Errore ricorrente:** mettere un controllo tipo «`storage/` è scrivibile?» in
`POST_INSTALL`. Gira come root, passa sempre e non prova nulla. Va in `VERIFY`.

---

## 4. Il contratto dei tool — sei regole non negoziabili

Valgono per `postdeploy`, `testenv` e ogni comando invocato dalla config, in
**qualsiasi linguaggio**.

**4.1 — Esci non-zero quando fallisci.** Lo strumento decide se abortire (e fare
rollback) **solo** dal codice d'uscita. Un tool che stampa un errore ed esce `0`
produce un deploy verde su un'applicazione rotta.

```
0 = successo   1 = operazione fallita   2 = invocazione errata
```

In Java serve un `System.exit(1)` esplicito: un'eccezione catturata e stampata
**non** cambia il codice d'uscita. In bash, `set -euo pipefail` in testa.

**4.2 — Controlla l'exit code di ogni processo figlio.** `npm`, `mvn`, `psql`,
`systemctl`: un loro fallimento deve diventare un fallimento del tool.
Centralizzalo in un helper. Eredita stdout/stderr (`inheritIO()` o equivalente):
l'output deve finire nel log del deploy, altrimenti quando aborta non si sa
perché.

**4.3 — Lavora dalla root del progetto, con percorsi relativi.** La CWD è
garantita: lo strumento esegue ogni comando dentro `TARGET_PATH`. Usa
`database/schema.sql`, mai percorsi assoluti né relativi al file del tool.

**4.4 — Il primo token deve essere un eseguibile su `PATH`.** Il pre-flight
estrae la prima parola di ogni entry e verifica che sia su `PATH`, abortendo
prima di toccare qualsiasi cosa:

```bash
"java tools/postdeploy/PostDeploy.java build"   # OK: 'java' è su PATH
"bash tools/postdeploy.sh build"                # OK
"./tools/postdeploy.sh build"                   # NO: non è un nome su PATH
```

**4.5 — Nessuna credenziale hardcoded.** Deriva la connessione dalla
configurazione del progetto, non duplicarla. La password va nell'**ambiente**
del processo figlio (es. `PGPASSWORD`), mai come argomento: finirebbe in `ps` e
nel log del deploy.

**4.6 — Offri un sottocomando diagnostico.** Un `config` che risolve e stampa
tutto — connessione DB, profilo attivo, percorsi, servizi — **senza** toccare
nulla. È il modo più economico di rispondere a «perché scrive sul DB sbagliato?».

---

## 5. Idempotenza: il deploy rigira ogni volta

**Lo schema: guardia interrogata, non presunta.** Distingui «prima
installazione» da «redeploy» interrogando il database, non con un file marker.
Devono valere entrambe le condizioni: il comando esce `0` **e** l'output non è
vuoto.

**`ON_ERROR_STOP=1` è la riga più importante di tutte.** `psql` esce `0` anche
dopo che singoli statement sono falliti: senza questo flag una migrazione rotta
produce un deploy verde su uno schema incompleto.

```bash
psql -v ON_ERROR_STOP=1 -f database/schema-v8.sql
```

**I dati: idempotenti nel SQL**, non con logica nel tool. Id espliciti e
`ON CONFLICT DO NOTHING` senza target; dopo aver inserito id espliciti,
riallinea le sequenze IDENTITY.

**Lo stato non deve tornare indietro.** Il deploy fa `git reset --hard`:
qualunque cosa il servizio scrive dentro `TARGET_PATH` viene riportata indietro a
ogni pubblicazione. Il caso peggiore è il file **tracciato**, perché git
ripristina attivamente la copia committata **sopra i dati vivi**, senza errore.
Tieni DB SQLite, upload e cache **fuori** dall'albero e collegali con un symlink,
verificando che il link *sia* davvero un link: `ln -sfn` su una directory
esistente crea il link *dentro* di essa ed esce `0`, fallendo in silenzio.

---

## 6. Rollback: cosa deve fornire il progetto

Se un passo fallisce dopo la sostituzione del codice, lo strumento ripristina il
commit precedente e riesegue i `POST_INSTALL` **già riusciti** (esclusi quello
fallito e i `db:`). Al progetto restano due responsabilità:

1. **`ROLLBACK_CMDS`**, se il codice vecchio ha bisogno di qualcosa: rebuild,
   restart, cache ricostruita.
2. **Decidere cosa fare dello schema.** Il rollback riporta indietro *solo il
   codice*. Due strade oneste:
   - **migrazioni retrocompatibili** — il codice nuovo funziona sullo schema
     vecchio e viceversa (colonne nullable, niente rename o drop nella stessa
     release). È la strada consigliata;
   - **rollback esplicito** dello schema in `ROLLBACK_CMDS`, ma va testato: una
     `down` mai eseguita è una `down` rotta.

Se non fai né l'una né l'altra, dopo un rollback il codice vecchio girerà sullo
schema nuovo. A volte va bene — ma dev'essere una decisione, non un caso.

---

## 7. Checklist di completamento

Prima di dichiarare il lavoro finito, verifica **ognuno** di questi punti:

- [ ] La config esiste, ha i campi obbligatori della sua modalità, e `CONF_REVISION`.
- [ ] `STACK` è uno dei sei valori ammessi (solo bare).
- [ ] Ogni entry di `POST_INSTALL` / `POST_UP` / `VERIFY` inizia con un eseguibile su `PATH`.
- [ ] Ogni comando che tocca il DB è prefissato `db:` (o `db:<label>`).
- [ ] Ciò che deve girare **a ogni deploy** (es. `migrate`) è nel set `default`,
      cioè `db:` senza label: i set con label sono opt-in e non partono da soli.
- [ ] Nessun comando distruttivo (DROP + CREATE) nel flusso automatico.
- [ ] I tool escono non-zero sui fallimenti e propagano l'exit code dei figli.
- [ ] I tool usano percorsi relativi alla root del progetto.
- [ ] Nessuna credenziale hardcoded; password solo via ambiente.
- [ ] `psql` invocato con `-v ON_ERROR_STOP=1`.
- [ ] Il seeding è idempotente.
- [ ] Le cartelle scrivibili sono git-ignored, o lo stato sta fuori dall'albero.
- [ ] `VERIFY` contiene un self-test che gira come utente web.
- [ ] `HTTP_CHECK` prova almeno un URL pubblico.
- [ ] `ROLLBACK_CMDS` è dichiarato, oppure le migrazioni sono retrocompatibili.

Poi verifica sul campo, in quest'ordine — ogni passo valida il precedente:

`--init` è il passo che separa «portare giù il codice» da «eseguirlo»: clona e si
ferma, così vhost, unit systemd e `.env` si preparano su un albero reale. Al
termine elenca cosa resta da configurare, segnalando quali array sono ancora
vuoti — usalo come riscontro del lavoro fatto.

```bash
/opt/deployer/deployer.sh --list                  # lo strumento vede la config
/opt/deployer/deployer.sh <progetto> --list-db    # i set db: sono quelli attesi
sudo /opt/deployer/deployer.sh <progetto> --dry-run
sudo /opt/deployer/deployer.sh <progetto> --init  # clona e si ferma, non esegue nulla
# → predisponi vhost nginx / unit systemd / .env
sudo /opt/deployer/deployer.sh <progetto> --no-db # isola i problemi di codice
sudo /opt/deployer/deployer.sh <progetto>         # deploy completo
```

Due comandi che riguardano **ciò che scrivi nel progetto**:

- Se versioni la config in `tools/devops/.deps/`, chi amministra il server la
  porta in uso con `--import` (o `--import-all` per un monorepo): prende da lì i
  **passi** e conserva i valori della macchina. Per questo **alza
  `CONF_REVISION`** a ogni modifica.
- Se il progetto ha un `.env.example`, `--env-refresh` ricostruisce gli `.env`
  con la **struttura** dell'example e i **valori** esistenti. Tienilo aggiornato:
  è il contratto di cosa l'app si aspetta nell'ambiente. Una chiave tolta
  dall'example viene scartata dagli `.env`.

---

## 8. Errori tipici, in ordine di costo

| # | Errore | Conseguenza |
|---|---|---|
| 1 | `psql` senza `-v ON_ERROR_STOP=1` | Migrazione rotta, **deploy verde**, schema incompleto |
| 2 | Comando distruttivo in `POST_INSTALL` | Ogni redeploy azzera i dati |
| 3 | Tool che esce `0` dopo un errore | Nessun abort, nessun rollback |
| 4 | Exit code dei figli ignorato | `npm` / `mvn` falliti passano inosservati |
| 5 | Manca il tag `db:` | `--no-db` scrive comunque sul database |
| 6 | Stato scrivibile **tracciato** in `TARGET_PATH` | `git reset --hard` sovrascrive i dati vivi |
| 7 | Credenziali hardcoded nel tool | Scritture sul DB sbagliato |
| 8 | Password come argomento | Credenziali in `ps` e nel log |
| 9 | Health-check senza retry | Fallisce quasi sempre dopo un restart |
| 10 | Controlli d'ambiente in `POST_INSTALL` | Passano come root, l'app fallisce come `www-data` |
| 11 | Primo token non su `PATH` | Il pre-flight aborta il deploy |
| 12 | Il tool ha bisogno di una build | Non è disponibile proprio quando serve |
| 13 | Percorsi assoluti nei tool | Funziona in locale, rompe sul server |
| 14 | Seed non idempotente | Il secondo deploy aborta su collisione di PK |

---

## 9. Riferimenti

Quando questo file non basta, leggi — in quest'ordine:

1. **`./deployer.sh --help`** — sempre allineato alla versione installata.
2. **[docs/tools-specs.md](docs/tools-specs.md)** — come si scrivono `postdeploy` e `testenv`: helper, sottocomandi, specificità per stack.
3. **[docs/DEPLOYER.md](docs/DEPLOYER.md), Parte II** — il contratto con esempi di codice completi.
4. **[docs/DEPLOYER.md](docs/DEPLOYER.md), Parte I** — tutti i parametri, i profili `STACK`, i prerequisiti.
5. **`linux/debian/.deps/example.dep` / `.ddep`** — i template commentati da cui partire.

# deployer.sh — guida

> **Sebyone S.r.l.** — <https://sebyone.it>
> Parametric deploy tool per ambienti di test/stage/locale — bare-metal
> (nginx/systemd) e Docker Compose
> Version **3.6.2** · Author: Paolo Lo Giacco <p.logiacco@sebyone.it>
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.

Un solo script pubblica quanti progetti vuoi, in due modalità, sugli ambienti di
**test, stage e locale**, prendendo il codice dalla **repository GitHub di
sviluppo** del progetto. La configurazione del progetto è un file bash `source`d,
e la sua **estensione seleziona la modalità**:

| Config | `MODE` | Cosa fa |
|---|---|---|
| `.deps/<progetto>.dep` | `bare` | clona in `TARGET_PATH`, provisiona sul server, ricarica nginx |
| `.deps/<progetto>.ddep` | `docker` | checkout in `PROJECT_ROOT`, build + up con Docker Compose |

> ## ⚠️ Ambito: test, stage, locale — non produzione
>
> Pubblica con `git fetch` + `reset --hard` sul ramo configurato: arriva
> sull'ambiente *lo stato del ramo in quel momento*, non un artefatto versionato.
> **La produzione si installa dai pacchetti di rilascio**, un percorso diverso
> che questo strumento non copre.
>
> Conseguenze pratiche su un ambiente di prova: `--rollback` riporta indietro
> **un commit**, non una versione; il codice è sostituito in-place, quindi il
> deploy **non è atomico** ([Rollback](#rollback), [Note
> operative](#note-operative)); `POST_INSTALL` gira **come root** da un file di
> configurazione che è codice privilegiato.

Due parti: **[Parte I](#parte-i--lo-strumento)**, il riferimento di
`deployer.sh` (comandi, passi, rollback, parametri, `STACK`);
**[Parte II](#parte-ii--rendere-compatibile-un-progetto)**, cosa deve fornire il
*progetto* (struttura, tool `postdeploy` / `testenv` e il loro contratto).
Installazione: **[INSTALL.md](../INSTALL.md)** · versioni:
**[CHANGELOG.md](../CHANGELOG.md)**.

> **Copia canonica.** Le modifiche si fanno qui; sui server si allineano con
> `./deployer.sh --update`. Una config che dichiara uno `STACK` recente richiede
> un `deployer.sh` almeno di quella versione, altrimenti fallisce con «unknown
> STACK».

---

## Indice

**Parte I — Lo strumento**

1. [Uso](#uso)
2. [`--new` — creare una configurazione](#--new--creare-una-configurazione)
3. [`--import` — importare la config dal progetto](#--import--importare-la-config-dal-progetto)
4. [`--import-all` — monorepo con più progetti](#--import-all--monorepo-con-più-progetti)
5. [`--env-refresh` — ricostruire gli `.env`](#--env-refresh--ricostruire-gli-env-dagli-example)
6. [`--checkout` — aggiornare il codice e basta](#--checkout--aggiornare-il-codice-e-basta)
7. [`--init` — primo checkout locale](#--init--primo-checkout-locale)
8. [Passi del deploy](#passi-del-deploy)
9. [Rollback](#rollback)
10. [`--update` — aggiornare lo strumento](#--update--aggiornare-lo-strumento)
11. [File di configurazione](#file-di-configurazione)
12. [`POST_INSTALL` / `POST_UP`, `VERIFY`, `HTTP_CHECK`, directory](#post_install--post_up--comandi-di-provisioning)
13. [`STACK` — profili di deploy](#stack--profili-di-deploy-modalità-bare)
14. [Note operative](#note-operative)

**Parte II — Rendere compatibile un progetto**

9. [Checklist](#1-checklist)
10. [Struttura delle cartelle](#2-struttura-delle-cartelle)
11. [Il file di configurazione del progetto](#3-il-file-di-configurazione)
12. [Il contratto che i tool devono rispettare](#4-il-contratto-che-i-tool-devono-rispettare)
13. [`postdeploy` — provisioning](#5-postdeploy--provisioning)
14. [`testenv` — verifica come utente web](#6-testenv--verifica-come-utente-web)
15. [Migrazioni e dati: idempotenza](#7-migrazioni-e-dati-idempotenza)
16. [Rollback: cosa deve fornire il progetto](#8-rollback-cosa-deve-fornire-il-progetto)
17. [Prima pubblicazione](#9-prima-pubblicazione)
18. [Errori tipici](#10-errori-tipici)

---

# Parte I — Lo strumento

## Uso

```bash
./deployer.sh <progetto> [opzioni]
./deployer.sh --update            # aggiorna lo script dal repository Sebyone
./deployer.sh --list              # elenca i progetti configurati e la loro modalità
./deployer.sh --help              # riferimento completo: autore, versione, comandi
```

| Opzione | Modalità | Effetto |
|---|---|---|
| `--init` | entrambe | **primo checkout locale e nient'altro**: clona la repo e si ferma (vedi [sotto](#--init--primo-checkout-locale)) |
| `--checkout` | entrambe | **aggiorna il codice e basta**: porta l'albero alla punta di `BRANCH` ([sotto](#--checkout--aggiornare-il-codice-e-basta)) |
| `--env-refresh` | entrambe | **ricostruisce gli `.env`** dai rispettivi example ([sotto](#--env-refresh--ricostruire-gli-env-dagli-example)) |
| `--bare` | entrambe | forza `<progetto>.dep` (bare); serve solo se esistono entrambe le config |
| `--docker` | entrambe | forza `<progetto>.ddep` (docker); mutuamente esclusiva con `--bare` |
| `--no-db` | entrambe | **aggiornamento di solo codice**: salta i comandi marcati `db:` in `POST_INSTALL`/`POST_UP` (migrazioni, seed), lasciando il database intatto |
| `--db:<label>` | entrambe | esegue **solo** i set `db:` indicati, saltando gli altri; ripetibile ([sotto](#set-db-con-label)) |
| `--list-db` | entrambe | elenca i set `db:` dichiarati dalla config ([sotto](#set-db-con-label)) |
| `--new` | — | crea una configurazione da zero, interattivo ([sotto](#--new--creare-una-configurazione)) |
| `--import` | entrambe | importa la config versionata nel progetto ([sotto](#--import--importare-la-config-dal-progetto)) |
| `--import-all` | — | importa **tutte** le config che una repo espone ([sotto](#--import-all--monorepo-con-pi%C3%B9-progetti)) |
| `--no-git` | entrambe | pubblica il codice già su disco, senza fetch |
| `--rollback` | entrambe | ripubblica il commit del **deploy precedente** (vedi `--history`) |
| `--no-rollback` | entrambe | in caso di errore lascia l'albero alla versione fallita invece di ripristinarlo |
| `--history` | entrambe | mostra i deploy registrati e il target di `--rollback` |
| `--dry-run` | entrambe | stampa i passi senza cambiare nulla |
| `--no-build` | docker | riavvia i container senza ricostruire l'immagine |
| `--update` | — | aggiorna lo script stesso, poi verifica le config (vedi sotto) |
| `--check` | — | verifica le config contro la versione installata, senza aggiornare |
| `--list` | — | elenca i progetti configurati con la loro modalità (esclude i template `example.*`) |
| `-h`, `--help` | — | riferimento completo: descrizione, autore, versione, licenza, tutti i comandi, passi del deploy, variabili d'ambiente ed esempi |
| `-v`, `--version` | — | stampa la versione |

`--help` scrive su **stdout** ed esce `0`, così si può passare a `less` o
`grep`; l'uso breve degli errori va su stderr. Senza argomenti stampa l'uso
breve ed esce `2`; un'opzione sconosciuta esce `1`.

Si può passare un nome nudo oppure il percorso completo a un file di config. La
cartella delle config si cambia con `DEPLOYER_CONF_DIR`, quella dello stato con
`DEPLOYER_STATE_DIR`.

Esegui con `sudo` sul server in modalità bare (fa `chown` a `www-data` e ricarica
nginx). Il pre-flight dei permessi fa fallire subito una run `sudo`
mal configurata, invece di applicare modifiche a metà.

---

## `--new` — creare una configurazione

```bash
./deployer.sh --new              # chiede anche il nome
./deployer.sh progetto --new     # nome già dato
```

Interattivo per scelta: gira una volta per progetto, fatto da una persona, e le
domande sono il posto giusto per spiegare i default. Chiede nome, modalità
(bare/docker), repository, ramo, chiave SSH, percorso di destinazione, `STACK` e
owner — validando ogni risposta: un `STACK` inesistente o un percorso relativo
sono errori immediati, non problemi da scoprire al primo deploy.

Scrive uno **scheletro commentato** con mode `600`, già compatibile
(`MIN_DEPLOYER_VERSION` e `CONF_REVISION="1"` valorizzati), lasciando vuoti
`POST_INSTALL`, `VERIFY` e `HTTP_CHECK`: quelli li sa solo il progetto. Alla fine
stampa i passi successivi.

**Non sovrascrive mai** una config esistente: perdere una configurazione
funzionante per un nome digitato male non vale la comodità.

Le risposte si possono anche pipare, il che lo rende usabile in uno script:

```bash
printf 'progetto
bare
git@github.com:org/progetto.git
main

/opt/www/progetto
php-laravel
www-data:www-data
'   | ./deployer.sh --new
```

---

## `--import` — importare la config dal progetto

```bash
./deployer.sh progetto --import
```

Un progetto può versionare la propria config accanto al codice
(`tools/devops/.deps/<progetto>.dep`). Quella copia descrive **come si
pubblica**; la copia sul server descrive **dove**. `--import` le fonde:

| Da dove | Cosa |
|---|---|
| **dal progetto** | `STACK`, `POST_INSTALL`/`POST_UP`, `VERIFY`, `HEALTHCHECK`, `ROLLBACK_CMDS`, `CONF_REVISION` — i passi del deploy |
| **conservato dal server** | `TARGET_PATH`, `TARGET_USER`, `TARGET_GROUP`, `REPO_SSH_KEY`, `NGINX_VHOST`, `SITE_URL` (docker: `PROJECT_ROOT`, `ENV_FILE`, `DOCKER_NETWORK`) |

Senza questa distinzione ogni import punterebbe il deploy ai percorsi di un'altra
macchina — quelli scritti nel repository del progetto.

Il file viene cercato nel checkout già presente sul server, nelle stesse
posizioni del controllo di disallineamento: `tools/devops/.deps/`,
`tools/devops/deps/`, `tools/.deps/`, `tools/deps/`. Serve quindi che il progetto
sia già clonato (`--init` o un deploy precedente).

**La copia nel progetto non viene toccata**: è versionata col codice, ed è la
fonte. Con `--dry-run` mostra cosa farebbe senza scrivere.

### Backup

Prima di sovrascrivere, l'import salva la versione corrente in **due** copie:

```
progetto.dep                           la config in uso
progetto.dep.bak                       l'ultima versione sostituita
progetto.dep.2026-10-31T09-14-22.bak   una per ogni import
progetto.dep.2026-10-29T17-03-11.bak
```

Quella con il **timestamp si accumula**, così una serie di import resta
recuperabile: un solo `.bak` verrebbe sovrascritto dall'import successivo e
sopravviverebbe soltanto l'ultima versione. Il `.bak` semplice resta comunque,
puntando sempre alla più recente.

Vale per `--import` e `--import-all` allo stesso modo. Con `--dry-run` non viene
scritto nessun backup, perché non viene sovrascritto nulla.

---

## `--import-all` — monorepo con più progetti

```bash
./deployer.sh --import-all /opt/www/<repo>
```

Una repository può portare **più progetti pubblicabili**, ciascuno con la propria
`tools/devops` — in radice e dentro i sottoprogetti:

```
repo/
├── tools/devops/.deps/app.dep
├── web/app/tools/devops/.deps/app-web.dep
├── mobile/tools/devops/.deps/app-mobile.dep
└── extra/portal/tools/devops/.deps/app-portal.dep
```

`--import-all` percorre il checkout, trova **ogni** config sotto una
`tools/devops` (o le varianti che accetta `--import`), a qualsiasi profondità, e
la fonde in `.deps` con la stessa regola: i **passi** vengono dal progetto, i
valori che descrivono **questa macchina** restano quelli in uso.

Prende il percorso di un **checkout**, non un nome di progetto. Durante la
scansione salta `node_modules`, `.git`, `vendor` e `target`.

```
=== IMPORT-ALL from /opt/www/digidoc ===
Scanning for project configs under tools/devops/…
Found 5 config(s):
  ddmobile/tools/devops/.deps/digidoc-mobile.dep
  extra/portal/tools/devops/.deps/digidoc-portal.dep
  tools/devops/.deps/digidoc.ddep
  tools/devops/.deps/digidoc.dep
  web/app/tools/devops/.deps/digidoc-app.dep

web/app/tools/devops/.deps/digidoc-app.dep  ->  digidoc-app (bare)
  kept from the config in use: TARGET_PATH TARGET_USER REPO_SSH_KEY
  incoming CONF_REVISION: 2
  backup: digidoc-app.dep.bak
  imported into /opt/deployer/.deps/digidoc-app.dep (mode 600)

=== Import-all: 5 imported, 0 skipped, 0 failed ===
```

**Non pubblica.** Un deploy multiplo automatico lascerebbe uno stato misto al
primo fallimento — alcuni progetti pubblicati, altri no — e il rollback è
per-progetto. Le config arrivano, poi decidi tu cosa pubblicare:

```bash
./deployer.sh --list                  # i progetti ora configurati
./deployer.sh --check                 # sono compatibili con questa versione?
sudo ./deployer.sh <progetto> --dry-run
```

Un progetto che espone **sia** `.dep` sia `.ddep` viene importato in entrambe le
forme: è legittimo, ma al deploy lo strumento chiederà `--bare` o `--docker`
([modalità ambigua](#file-di-configurazione)). Due config con lo **stesso nome**
nella stessa repo vengono invece saltate con un avviso: importarle entrambe
farebbe vincere una in silenzio.

Con `--dry-run` elenca cosa farebbe senza scrivere. Esce `1` se almeno un import
fallisce, o se la repo non espone nessuna config.

---

## `--env-refresh` — ricostruire gli `.env` dagli example

```bash
./deployer.sh <progetto> --env-refresh
```

Quando un `.env.example` guadagna una chiave, quella chiave va aggiunta a mano
in ogni ambiente — senza perdere i valori già in uso. Il comando ricostruisce
ciascun `.env` con la **struttura** del suo example (chiavi, ordine, commenti) e
i **valori** dell'`.env` esistente.

Vengono trattati **tutti** gli example del checkout, quindi un monorepo si
sistema in un colpo solo:

```
.env-example   .env.example   *.env-example   *.env.example
```

Ogni `.env` viene scritto accanto al suo example, senza il suffisso:

```
repo/.env.example          ->  repo/.env
repo/backend/.env-example  ->  repo/backend/.env
```

### Cosa succede a ogni chiave

| La chiave è… | Esito |
|---|---|
| in **entrambi** | si conserva il **valore** esistente, verbatim |
| solo nell'**example** | si usa la riga dell'example (placeholder da compilare) |
| solo nel **`.env`** | **scartata**: il file rispecchia l'example. La chiave viene nominata nell'output e resta nel backup datato |

```
  .env  <-  .env.example
    4 value(s) carried over, 1 key(s) new (example's default)
    2 key(s) no longer in the example, DROPPED: OLD_API_KEY LEGACY_MODE
    They stay in the timestamped backup written below.
    backup: .env.2026-10-31T09-14-22.bak (and .bak)
    written (mode 600)
```

### Come legge i file

I file vengono letti **riga per riga, mai con `source`**: un `.env` contiene
segreti e testo arbitrario, e sourcearlo significherebbe eseguirlo come root. I
valori sono copiati **così come sono scritti** — virgolette, spazi e un `#`
dentro il valore vengono preservati:

```bash
APP_NAME="Mio Progetto"
DB_PASS=s3cr3t#con-cancelletto
```

Un `.env` assente viene creato dall'example. Il risultato è scritto con mode
`600`: contiene segreti.

Backup come per `--import`: una copia datata che si accumula, più il `.bak`
semplice. Con `--dry-run` riporta cosa farebbe senza scrivere, ed è
**idempotente**: rilanciarlo senza che l'example sia cambiato non modifica nulla.

> **Non fa parte del deploy**, di proposito: riscriverebbe gli `.env` a ogni
> pubblicazione anche quando non serve. Lancialo quando un example cambia, poi
> pubblica.

---

## `--checkout` — aggiornare il codice e basta

```bash
./deployer.sh <progetto> --checkout
```

Porta l'albero di lavoro alla punta di `BRANCH` — `fetch` + `reset --hard`, lo
stesso percorso di codice che usa un deploy — **e si ferma**: niente composer,
virtualenv, `POST_INSTALL`, migrazioni o reload di nginx.

**Differenza da `--init`**: `--init` clona solo quando l'albero **manca**, e su
un checkout esistente non fa nulla. `--checkout` aggiorna quello esistente (e lo
clona comunque se assente).

| Comando | Albero assente | Albero già presente |
|---|---|---|
| `--init` | clona | **non fa nulla**, lo segnala |
| `--checkout` | clona | **aggiorna** alla punta di `BRANCH` |

Serve a preparare il codice prima di una finestra di manutenzione, a guardare
cosa sta per essere pubblicato, o a riallineare un albero modificato a mano.

```
=== CHECKOUT of 'progetto' (bare) ===
Currently at: 5d76e43 (branch main)
Updated: 5d76e43 -> a3d1db1

NOTHING was deployed: no composer, no virtualenv, no POST_INSTALL,
  no migrations, no nginx reload — and nothing recorded in the history.
Publish it with:
  ./deployer.sh progetto --dry-run     # validate config and pre-flight
  ./deployer.sh progetto --no-git      # deploy the code already on disk
```

**Non viene registrato nello storico** e **non innesca rollback** in caso di
fallimento: non è stato costruito né migrato nulla, quindi non c'è uno stato a
metà da annullare, e `--rollback` non deve considerarlo un bersaglio. Con
`--dry-run` stampa i comandi git senza toccare l'albero.

Per pubblicare ciò che ha portato giù, salta il fetch:

```bash
sudo ./deployer.sh progetto --no-git
```

---

## `--init` — primo checkout locale

```bash
./deployer.sh <progetto> --init
```

Clona la repository in `TARGET_PATH` (bare) o `PROJECT_ROOT` (docker) **e si
ferma lì**: niente composer, niente virtualenv, niente `POST_INSTALL`, niente
migrazioni, niente reload di nginx.

Separa «portare giù il codice» da «eseguirlo». Un deploy clona anche lui quando
l'albero manca, ma poi tira dritto fino in fondo — e al primo giro spesso il
vhost nginx, la unit systemd o l'`.env` non ci sono ancora. Con `--init` il
codice è su disco, così quei file si preparano su qualcosa di reale.

Usa `BRANCH` dalla config, e rispetta `--bare`/`--docker` quando per lo stesso
nome esistono entrambe le config.

### I tre esiti

| Situazione | Cosa fa |
|---|---|
| cartella assente o vuota | clona, stampa il commit, poi **elenca cosa manca** |
| già un checkout git | lo segnala con ramo e commit, ricorda di verificare la config, esce `0` |
| esiste, non vuota, non git | **errore** (exit `1`) invece di clonarci dentro |

Il secondo caso lo rende **idempotente**: sicuro in uno script di provisioning
rieseguito più volte.

### Cosa stampa all'uscita

Non ti lascia indovinare il passo successivo: elenca ciò che resta da
configurare — segnalando quali array sono **ancora vuoti** — e i comandi da
rilanciare nell'ordine giusto.

```
=== Init of 'progetto' completed — the code is on disk, NOTHING was deployed ===

ACTION REQUIRED — the environment is not configured yet.
Set up the configuration below, then RE-RUN this tool to deploy:

  1. Review the project config:  /opt/deployer/.deps/progetto.dep
       POST_INSTALL is empty: no build/migration step will run
       VERIFY is empty: nothing will check the app as www-data
  2. Install the nginx vhost (document root, PHP-FPM socket) and any
     systemd unit the project needs — the deploy reloads them, it does
     not write them.
     Expected vhost: /etc/nginx/sites-enabled/progetto
  3. Create whatever the app reads at runtime but git does not carry
     (.env, secrets, state directories outside the tree).

Then re-run, in this order:
  ./deployer.sh progetto --dry-run     # validate config and pre-flight, change nothing
  ./deployer.sh progetto --no-db       # first deploy, leaving the database untouched
  ./deployer.sh progetto               # full deploy
```

In modalità docker i punti 2 e 3 cambiano di conseguenza: l'`.env` atteso
(`ENV_FILE`), il compose da verificare e l'eventuale rete esterna.

**Non viene registrato nello storico**: non è stato pubblicato nulla, quindi
`--rollback` non lo considera un bersaglio. Rispetta `--dry-run`, che stampa il
`git clone` senza eseguirlo.

### Ordine tipico alla prima pubblicazione

```bash
./deployer.sh progetto --dry-run     # 1. valida config e pre-flight
./deployer.sh progetto --init        # 2. codice su disco, niente eseguito
# 3. vhost nginx / unit systemd / .env
sudo ./deployer.sh progetto --no-db  # 4. primo deploy, DB intatto
sudo ./deployer.sh progetto          # 5. deploy completo
```

---

## Passi del deploy

### Modalità `bare`

1. **Pre-flight permessi** — da root (`sudo`) verifica *in anticipo* tutto quello
   che serve ai passi privilegiati: `TARGET_USER`/`TARGET_GROUP` esistono, le
   `WRITABLE_DIRS` sono scrivibili, il parent del target è creabile/scrivibile, la
   cartella di stato è scrivibile, la chiave SSH è leggibile, e ogni binario
   richiesto (`git`, `composer`, `nginx`, `systemctl`, `chown`/`chmod`/`find`, più
   il primo comando di ogni `POST_INSTALL`/`VERIFY` — solo per i passi attivi) è
   su `PATH`. Qualunque problema aborta **prima** della prima modifica. Se *non*
   root, avvisa soltanto quali passi richiederanno `sudo`.
2. **Pre-flight SSH** — verifica che la deploy key raggiunga `github.com` (solo se
   `REPO_SSH_KEY` è valorizzata).
3. **Commit corrente registrato** — l'ancora del rollback: la versione che sta
   servendo traffico, letta prima di toccare qualsiasi cosa.
4. **Clone / update** — clona il repo, oppure `fetch` + `reset --hard
   origin/<branch>` se è già presente.
5. **Runtime directories** (`RUNTIME_DIRS`) — crea le cartelle git-ignored che
   servono a runtime (es. `storage/`, `storage/sessions`) e le assegna a
   `TARGET_USER`, **prima** del post-install. Senza questo, un clone fresco non ha
   `storage/` e la migrazione fallisce con *"unable to open database file"*.
6. **composer install** (`DO_COMPOSER`) — se `composer.json` è presente.
7. **Post-install** (`POST_INSTALL`) — ogni comando configurato in `TARGET_PATH`,
   in ordine (migrazioni, cache, build asset). Un comando che fallisce aborta e
   fa **rollback**.
8. **Permessi** (`DO_PERMISSIONS`) — ogni cartella in `WRITABLE_DIRS` diventa di
   `TARGET_USER:TARGET_GROUP`, con dir `750` / file `640` (solo owner+group:
   queste cartelle non sono servite dal web).
9. **Verifica** (`VERIFY`) — ogni comando **come `TARGET_USER`**, dopo i permessi,
   così controlla ciò che vedrà l'app viva. Un fallimento aborta e fa rollback.
10. **Nginx** (`DO_NGINX`) — `nginx -t`, e solo se passa ricarica il servizio
    (`systemctl reload nginx`, con fallback a `nginx -s reload`). Una config
    invalida aborta **senza** ricaricare (un vhost rotto non può buttare giù il
    sito); ogni fallimento stampa suggerimenti mirati.
11. **HTTP check** (`HTTP_CHECK`) — richieste dall'host, con retry.
12. **Email** (`DO_EMAIL`) — notifica di deploy, opzionale.

### Modalità `docker`

1. **Pre-flight** — `docker` e il plugin **compose** presenti (accetta sia
   `docker compose` v2 sia `docker-compose` v1), daemon che risponde, `git` su
   `PATH`, `PROJECT_ROOT` esistente, `COMPOSE_FILE` esistente, `ENV_FILE`
   presente (se `ENV_FILE_REQUIRED="yes"`), `curl` se ci sono `HTTP_CHECK`. Se
   `DOCKER_NETWORK` è dichiarata e assente, la **crea**.
2. **Commit corrente registrato** — l'ancora del rollback.
3. **Checkout** (`DO_GIT_PULL`, salvo `--no-git`) — `fetch` + `reset --hard
   origin/<branch>` in `PROJECT_ROOT` (clona se assente e `REPO_SSH_URL` è
   valorizzata).
4. **Build** (`DO_BUILD`, salvo `--no-build`) — `compose build`.
5. **Up** — `compose up -d` (o i flag in `UP_FLAGS`).
6. **Post-up** (`POST_UP`) — ogni comando via `compose exec -T <SERVICE> sh -lc`
   (migrazioni, cache). I `db:` sono saltati da `--no-db`.
7. **Healthcheck** (`HEALTHCHECK`) — comandi di verifica **nel** container.
8. **HTTP check** (`HTTP_CHECK`) — richieste **dall'host**: provano che il
   servizio risponde attraverso porta pubblicata / reverse proxy / TLS, cosa che
   un check interno non dimostra.
9. **Prune** (`PRUNE_AFTER`) — `docker image prune -f` finale, opzionale.

Qualunque fallimento dal passo 4 in poi fa **rollback**.

---

## Rollback

Un deploy non è atomico: il codice viene sostituito in-place e *poi* girano i
passi di provisioning. Quando un passo fallisce l'albero è già nuovo, quindi lo
strumento ripristina il commit che era in servizio e rimette in esercizio quel
codice.

> Il rollback qui riporta indietro **un commit**, non una versione rilasciata:
> è la contropartita del pubblicare da un ramo di sviluppo. Su un rilascio di
> produzione, tornare indietro significa reinstallare il pacchetto precedente.

**Automatico** (default, `ROLLBACK="yes"`) — su fallimento di composer,
post-install, verifica, nginx, build, up, post-up, healthcheck o HTTP check:

```
1. git reset --hard <commit-precedente>
2. riesegue i comandi di ripristino
3. esce con codice 1 riportando l'errore originale
```

I comandi di ripristino sono, in ordine di precedenza:

- **`ROLLBACK_CMDS`** se definito nella config — quel che sai serve a rimettere in
  servizio il codice precedente (rollback dello schema, rebuild, restart);
- altrimenti, in **bare**, i comandi `POST_INSTALL` che erano **già riusciti** in
  questa run, riapplicati al codice ripristinato. Sono esclusi il comando fallito
  e i successivi (rieseguirlo fallirebbe di nuovo e mascherebbe l'esito del
  rollback) e i comandi `db:`;
- in **docker**, il rollback fa sempre `build` + `up` dai sorgenti ripristinati —
  i container in esecuzione hanno ancora l'immagine fallita — e solo se lo stack
  torna su esegue gli eventuali `ROLLBACK_CMDS`.

> **Le migrazioni non vengono annullate.** Un comando `db:` non si annulla
> rieseguendolo, e come si torna indietro sullo schema è specifico del progetto.
> Se il tuo deploy migra il DB e vuoi che il rollback lo riporti indietro, mettilo
> esplicitamente in `ROLLBACK_CMDS` (es. `php artisan migrate:rollback --force
> --step=1`). Altrimenti il rollback riporta indietro **solo il codice**: se lo
> schema nuovo non è compatibile con il codice vecchio, il rollback non basta.

**A richiesta** — `--rollback` ripubblica il commit del deploy precedente:

```bash
./deployer.sh <progetto> --history    # cosa è stato pubblicato, e quando
./deployer.sh <progetto> --rollback   # torna al precedente
```

Il rollback esplicito viene **registrato**: un secondo `--rollback` va un passo
più indietro, non torna al commit difettoso. Non fa fetch (pubblica un commit più
vecchio) e non ha rollback automatico a sua volta: un fallimento qui viene
riportato e lasciato all'operatore.

**Disattivare** — `--no-rollback` (o `ROLLBACK="no"` nella config) lascia
l'albero alla versione fallita, stampando il comando per tornare indietro a mano.
Utile quando vuoi ispezionare lo stato rotto.

### Storico dei deploy

Una riga per deploy riuscito in `<script-dir>/.state/<progetto>.history`:

```
<timestamp> <commit> <branch> <modalità> [rev.<CONF_REVISION>]
```

```
2026-08-03T14:31:35+0200 4eae066 main bare rev.2
2026-08-03T14:31:46+0200 5919fd6 main bare rev.3
```

L'ultimo campo è la **revisione della config** che ha prodotto quel deploy, se la
config dichiara `CONF_REVISION`: un progressivo che alzi quando modifichi il
file. `--history` mostra così con quale revisione è stato pubblicato cosa — la
domanda che ci si pone quando un deploy si comporta diversamente dal precedente
pur essendo lo stesso codice.

```
$ ./deployer.sh progetto --history
  2026-08-03T14:31:35+0200  4eae066  main  bare  rev.2  — fix login
  2026-08-03T14:31:46+0200  5919fd6  main  bare  rev.3  — aggiorna asset
  --rollback target: 4eae066
```

Il campo è **facoltativo e in coda**: le righe scritte da versioni precedenti, e
quelle di config che non lo dichiarano, restano leggibili e `--rollback`
continua a funzionare su entrambi i formati.

### Config versionata nel progetto: avviso di disallineamento

Un progetto può versionare la propria config accanto al codice (la posizione
canonica è `tools/devops/.deps/<progetto>.dep`, vedi la [Parte
II](#2-struttura-delle-cartelle)). La copia che lo strumento **usa davvero** è
però quella sul server, in `.deps/`: le due possono divergere, e la copia sul
server che resta indietro è proprio la cosa di cui nessuno si accorge finché un
deploy non si comporta in modo strano.

Dopo il checkout, se il progetto ha una cartella `tools/`, lo strumento cerca la
config del progetto e confronta le due `CONF_REVISION`:

```
Checkout at commit 3d634be
Project config found: tools/devops/.deps/progetto.dep
  CONFIG REVISION MISMATCH — the config on this server may be stale.
    in use     : /opt/deployer/.deps/progetto.dep  ->  rev. 2
    in project : tools/devops/.deps/progetto.dep  ->  rev. 5
    The deploy continues with the config in use. Review the differences and
    align it if the project's copy is the newer one:
      diff '/opt/deployer/.deps/progetto.dep' '/opt/www/progetto/tools/devops/.deps/progetto.dep'
```

Percorsi cercati, in ordine: `tools/devops/.deps/`, `tools/devops/deps/`,
`tools/.deps/`, `tools/deps/`. L'estensione cercata segue la modalità in corso
(`.dep` in bare, `.ddep` in docker).

È **solo un avviso**: il deploy prosegue con la config in uso. La copia sul
server è deliberatamente quella che comanda — contiene percorsi e chiavi
specifici di quella macchina — quindi allinearla è una decisione, non
un'operazione automatica. Se nessuna delle due dichiara `CONF_REVISION` il
confronto non è possibile e viene detto; se il progetto non ha `tools/`, o non
c'è una config con quel nome, non viene stampato nulla.

Sta accanto allo strumento, non nel progetto, così sopravvive al `reset --hard`
dell'albero. `KEEP_HISTORY` (default `10`) limita quante righe tenere. Se la
cartella non è scrivibile il deploy prosegue ma **senza** storico, quindi
`--rollback` non ha un target: il pre-flight bare lo segnala come errore.

---

## `--update` — aggiornare lo strumento

```bash
cd /opt/deployer && sudo ./deployer.sh --update
```

Scarica `deployer.sh` dal repository canonico Sebyone
(`raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh`,
con `curl` o `wget`) e lo sostituisce **solo dopo** averlo validato su una copia
temporanea:

1. il file non è vuoto;
2. inizia con uno shebang `bash` — una pagina HTML d'errore (tipica di un repo
   privato senza token) viene rifiutata;
3. `bash -n` non trova errori di sintassi;
4. lo script dichiara una versione;
5. se la versione è identica a quella locale, non fa nulla.

Solo allora fa un backup in `deployer.sh.bak` e sostituisce il file. Un download
troncato o corrotto non arriva mai sullo script in esecuzione. Per tornare
indietro: `mv deployer.sh.bak deployer.sh`.

### Verifica di compatibilità delle config

Aggiornato lo strumento, `--update` controlla **le config presenti in `.deps`**
contro la versione appena installata: lo strumento va avanti, le config no, e
scoprirlo al deploy successivo è tardi.

Una config può dichiarare la versione minima che le serve:

```bash
MIN_DEPLOYER_VERSION="2.2.0"
```

È **facoltativa**: una config che non la dichiara è considerata compatibile,
quindi niente smette di funzionare. Il confronto è numerico su
`MAJOR.MINOR.PATCH` (`2.10.0` è più recente di `2.2.0`).

La stessa verifica si lancia da sola, utile prima di aggiornare o in un cron:

```bash
./deployer.sh --check
```

```
Checking configs in /opt/deployer/.deps against deployer 2.2.0
  progetto.dep   —  ok (needs >= 2.1.0)
  altro.ddep     —  NEEDS deployer >= 3.0.0 (installed 2.2.0)
  terzo.dep      —  no MIN_DEPLOYER_VERSION (assumed compatible)
```

Gli esiti differiscono per proposito:

- **`--check`** esce `1` se almeno una config è incompatibile — è il risultato
  stesso del comando, così è usabile in uno script di provisioning.
- **`--update`** esce **`0`** comunque: l'aggiornamento è riuscito, e far
  sembrare fallito un update andato a buon fine sarebbe fuorviante. Le config
  problematiche restano elencate come avviso.
- **Un deploy** con una config che richiede una versione più recente **si ferma
  subito** (exit `1`), prima di toccare qualsiasi cosa, invece di fallire a metà
  provisioning.

> **Repo privato.** Se il `raw` non è raggiungibile senza credenziali, l'update
> viene rifiutato al punto 2 e lo strumento resta quello installato. In quel caso
> aggiorna con la deploy key: `git -C /opt/deployer pull`, oppure scarica a mano
> con `wget --header="Authorization: token <TOKEN>"`. In alternativa valorizza
> `DEPLOYER_UPDATE_URL` con un URL che porta il token:
> `sudo DEPLOYER_UPDATE_URL="<raw-url-con-token>" ./deployer.sh --update`.

> **Percorso della sorgente.** Nel repository lo script sta in `linux/debian/`;
> sul server si installa in `/opt/deployer`, da cui risolve `.deps/` e `.state/`.
> `--update` sa dove pescare la versione nuova a prescindere da dove è installato.

---

## File di configurazione

Ogni progetto ha la sua config in `.deps/`, un file bash `source`d
(`KEY=value`, niente spazi attorno a `=`):

```bash
./deployer.sh shareforces      # -> .deps/shareforces.dep   (bare)
./deployer.sh altroprogetto    # -> .deps/altroprogetto.ddep (docker)
```

Se esistono **sia** `<nome>.dep` **sia** `<nome>.ddep` la modalità è ambigua e lo
strumento **si ferma** (exit `1`): pubblicare nella modalità sbagliata è peggio
che non pubblicare. Indica quale vuoi:

```bash
./deployer.sh progetto --bare     # -> .deps/progetto.dep   (nginx + PHP-FPM / systemd)
./deployer.sh progetto --docker   # -> .deps/progetto.ddep  (Docker Compose)
```

Sono mutuamente esclusive, valgono per ogni comando (`--init`, `--rollback`,
deploy) e, se passi il percorso della config, devono concordare con la sua
estensione. In alternativa: percorso completo, o rinomina uno dei due file. Con
una sola config la modalità resta implicita.

`.deps/` è sempre **accanto allo script** (o dove punta `DEPLOYER_CONF_DIR`): sul
server è `/opt/deployer/.deps`, nel repository è `linux/debian/.deps`. Il punto
iniziale la rende **nascosta**: `ls` non la mostra, serve `ls -a`. In questo
repository (la copia canonica) contiene solo i template `example.dep` e
`example.ddep`: le config dei progetti vivono nei rispettivi repository, accanto
alla loro copia dello strumento.

> **Nuovo progetto?** La [Parte II](#parte-ii--rendere-compatibile-un-progetto)
> spiega cosa deve fornire il progetto per essere pubblicabile: struttura delle
> cartelle, config, e i tool `postdeploy` / `testenv` con il contratto che devono
> rispettare.

### Parametri comuni

| Chiave | Default | Significato |
|---|---|---|
| `MIN_DEPLOYER_VERSION` | *(vuoto)* | Versione minima di `deployer.sh` richiesta: un deploy con uno strumento più vecchio si ferma subito |
| `CONF_REVISION` | *(vuoto)* | Revisione di questo file: stampata a ogni deploy e registrata nello storico |
| `BRANCH` | `main` | Ramo da pubblicare |
| `REPO_SSH_URL` | *(vuoto)* | Origine git (**obbligatorio** in bare; in docker serve al primo clone) |
| `REPO_SSH_KEY` | *(vuoto)* | Deploy key SSH |
| `ROLLBACK` | `yes` | Rollback automatico su fallimento |
| `ROLLBACK_CMDS` | `()` | Comandi che rimettono in servizio il codice ripristinato |
| `KEEP_HISTORY` | `10` | Quanti deploy ricordare |
| `HTTP_CHECK` | `()` | Verifiche dall'host: `"<url>"` o `"<url> <status>"` (default `200`) |
| `HTTP_CHECK_RETRIES` | `10` | Tentativi per URL |
| `HTTP_CHECK_DELAY` | `3` | Secondi tra i tentativi |
| `SITE_URL` | *(vuoto)* | Informativo, stampato a fine deploy |

### Parametri `bare` (`.dep`)

| Chiave | Default | Significato |
|---|---|---|
| `STACK` | `php-nginx` | Profilo del progetto (vedi sotto) |
| `TARGET_PATH` | — | Dove clonare sul server (**obbligatorio**) |
| `TARGET_USER` / `TARGET_GROUP` | `www-data` | Proprietario delle cartelle scrivibili |
| `DO_COMPOSER` / `DO_VENV` / `DO_PERMISSIONS` / `DO_NGINX` / `DO_EMAIL` | *(dallo stack)* | Interruttori dei passi |
| `VENV_PATH` | `.venv` | Virtualenv: relativo a `TARGET_PATH` o assoluto ([vedi](#virtualenv-python-do_venv)) |
| `VENV_PYTHON` | `python3` | Interprete usato per creare il venv |
| `VENV_REQUIREMENTS` | `requirements.txt` | File dei requirements installato con pip |
| `VENV_PIP_FLAGS` | `--upgrade --disable-pip-version-check` | Flag di `pip install` |
| `COMPOSER_FLAGS` | `--no-dev --no-interaction --prefer-dist` | Flag di `composer install` |
| `WRITABLE_DIRS` | *(dallo stack)* | Cartelle rese scrivibili dal web user (**sostituisce** il default) |
| `WRITABLE_DIRS_EXTRA` | *(vuoto)* | Cartelle **aggiunte** al default dello stack |
| `RUNTIME_DIRS` | *(dallo stack)* | Cartelle git-ignored create prima del post-install |
| `POST_INSTALL` | `()` | Comandi in `TARGET_PATH` come root (prefisso `db:` = saltabile) |
| `VERIFY` | `()` | Comandi in `TARGET_PATH` come `TARGET_USER`, dopo i permessi |
| `NGINX_VHOST` | *(vuoto)* | Vhost di cui verificare l'esistenza (non viene scritto) |
| `SEND_EMAIL_BIN` | `/usr/local/sbin/send-deploy-email` | Binario della notifica |

### Parametri `docker` (`.ddep`)

| Chiave | Default | Significato |
|---|---|---|
| `PROJECT_ROOT` | — | Percorso **assoluto** del checkout: da qui si risolvono compose ed env, e qui si fa il checkout (**obbligatorio**) |
| `SERVICE` | `app` | Servizio compose su cui girano `exec`/health (**obbligatorio**) |
| `COMPOSE_FILE` | `docker-compose.yml` | Path al compose, assoluto o relativo a `PROJECT_ROOT` |
| `COMPOSE_PROJECT_NAME` | *(vuoto)* | `-p` di compose |
| `ENV_FILE` | `.env` | Env file, assoluto o relativo a `PROJECT_ROOT`; passato con `--env-file` |
| `ENV_FILE_REQUIRED` | `yes` | `"no"` se il compose non ha bisogno di env file |
| `DOCKER_NETWORK` | *(vuoto)* | Rete esterna richiesta: creata se assente |
| `DO_GIT_PULL` | `yes` | Checkout prima della build (`--no-git` per saltarlo) |
| `DO_BUILD` | `yes` | Build dell'immagine (`--no-build` per saltarla) |
| `BUILD_ARGS` | *(vuoto)* | Arg extra per `compose build` (es. `--no-cache`) |
| `UP_FLAGS` | `-d` | Flag per `compose up` |
| `PRUNE_AFTER` | `no` | `docker image prune -f` a fine deploy |
| `POST_UP` | `()` | Comandi `exec` nel container (prefisso `db:` = saltabile) |
| `HEALTHCHECK` | `()` | Comandi di verifica nel container |

> **`PROJECT_ROOT` è obbligatorio e assoluto.** La 1.x lo *indovinava* come "3
> livelli sopra lo script" (`tools/devops/docker` → root del repo): con lo
> strumento installato centralmente in `/opt/deployer/docker/` diventava `/`, e
> con esso il `git pull` e la risoluzione di `COMPOSE_FILE`/`ENV_FILE`. Le due
> modalità d'installazione documentate erano quindi incompatibili. Ora il percorso
> è dichiarato, e un valore mancante o relativo è un errore immediato.

---

## `POST_INSTALL` / `POST_UP` — comandi di provisioning

Array bash di comandi eseguiti in ordine: in **bare** dentro `TARGET_PATH` come
root, in **docker** dentro il container via `exec`. Lo strumento non fa **nessuna**
assunzione su cosa serva — ogni progetto elenca i suoi (migrazioni, cache, build
asset). Un comando che fallisce aborta il deploy e fa rollback.

Prefissa un elemento con **`db:`** per marcarlo come comando che tocca il
database: `--no-db` salta esattamente quelli (e solo quelli), per un aggiornamento
di solo codice che lascia il DB intatto.

```bash
POST_INSTALL=(
  "npm ci && npm run build"            # gira sempre
  "db: php artisan migrate --force"    # saltato da --no-db
  "php artisan config:cache"
)
```

### Set `db:` con label

Il tag accetta una **label** dopo i due punti, che raggruppa i comandi in set
distinti:

```bash
POST_INSTALL=(
  "npm ci && npm run build"                 # nessun tag: gira sempre
  "db: php artisan migrate --force"         # set "default"
  "db:seed php artisan db:seed"             # set "seed"
  "db:fixtures php artisan fixtures:load"   # set "fixtures"
)
```

Un `db:` senza label appartiene al set **`default`**, quindi le config esistenti
non vanno riscritte: continuano a funzionare esattamente come prima.

> **Senza flag gira solo il set `default`.** I set con label sono **opt-in**: si
> eseguono solo chiedendoli per nome. È il punto di dargli un nome — un seed o un
> ricaricamento di fixtures non deve partire a ogni deploy solo perché è
> dichiarato nella config.

`--db:<label>` esegue **solo** i set indicati, ed è ripetibile:

| Comando | Cosa esegue |
|---|---|
| `./deployer.sh p` | build + migrate (**solo `default`**) |
| `./deployer.sh p --no-db` | solo build |
| `./deployer.sh p --db:seed` | build + seed |
| `./deployer.sh p --db:seed --db:fixtures` | build + seed + fixtures |
| `./deployer.sh p --db:default` | build + migrate |
| `./deployer.sh p --db:default --db:seed --db:fixtures` | tutti |

I comandi **senza** tag girano sempre, in ogni combinazione: la selezione
riguarda solo i `db:`. Serve a rigirare un singolo passo — «ricarica le
fixtures» — senza trascinarsi dietro le migrazioni, e a non farlo partire da
solo quando non lo si è chiesto.

`--list-db` mostra cosa dichiara una config, senza doverla aprire:

```
$ ./deployer.sh progetto --list-db
DB SETS of 'progetto' (bare, POST_INSTALL)
  default   (runs without any --db: flag)
      $ php artisan migrate --force
  seed   (opt-in: --db:seed)
      $ php artisan db:seed
  fixtures   (opt-in: --db:fixtures)
      $ php artisan fixtures:load

  Default set only   : ./deployer.sh progetto
  Skip every set     : ./deployer.sh progetto --no-db
  One set            : ./deployer.sh progetto --db:default
  Several sets       : ./deployer.sh progetto --db:default --db:seed
  Every set          : ./deployer.sh progetto --db:default --db:seed --db:fixtures
```

Una label è fatta di lettere, cifre, `_` e `-`. Chiedere un set che la config
non dichiara produce un avviso esplicito (è quasi sempre un refuso: senza
l'avviso, la run salterebbe ogni comando `db:` sembrando riuscita), ma non
blocca il deploy.

## `VERIFY` — verifiche come `TARGET_USER` (solo bare)

Array di comandi eseguiti in `TARGET_PATH` **dopo** il passo permessi e **come
`TARGET_USER`** (via `runuser`/`sudo -u`). Girando come utente del web server,
validano ciò che l'app viva vedrà davvero. Un fallimento aborta.

```bash
VERIFY=( "php tools/testenv.php --no-mail" )
```

> Perché separato da `POST_INSTALL`: il post-install gira come root prima dei
> permessi (così le migrazioni possono scrivere), mentre la verifica deve girare
> come utente web non privilegiato dopo — altrimenti un controllo tipo "`storage/`
> è scrivibile?" passerebbe da root e fallirebbe per `www-data` a runtime.

## `HTTP_CHECK` — verifiche dall'esterno

Array di URL richiesti **dall'host** con `curl`, dopo tutti gli altri passi. È
l'unica verifica che prova la catena completa — porta pubblicata, reverse proxy,
TLS, routing — che né un comando in `TARGET_PATH` né un `exec` nel container
possono dimostrare. Ogni URL è riprovato (`HTTP_CHECK_RETRIES` ×
`HTTP_CHECK_DELAY`), perché l'applicazione può essere ancora in avvio.

```bash
HTTP_CHECK=(
  "http://127.0.0.1:8080/up"              # atteso 200
  "https://progetto.example.com/ 200"
  "https://progetto.example.com/admin 302"
)
```

## `RUNTIME_DIRS` — cartelle create prima del post-install

Cartelle (relative a `TARGET_PATH`) che servono a runtime ma sono **git-ignored**,
quindi un clone/reset fresco non le contiene. Il deploy le crea (di
`TARGET_USER`) *prima* di `POST_INSTALL`, così la migrazione può aprire il file
SQLite.

## `WRITABLE_DIRS` — bersagli dei permessi

Cartelle (relative a `TARGET_PATH`) rese di proprietà del web user, con dir `750`
e file `640`. Impostare `WRITABLE_DIRS` **sostituisce** il default dello stack;
`WRITABLE_DIRS_EXTRA` viene sempre **aggiunto**. Niente è hardcoded nello script.

---

## `STACK` — profili di deploy (modalità bare)

Uno stack è un **profilo**: riempie i toggle dei passi e le cartelle scrivibili
per una classe di progetto. Ciò che la config imposta esplicitamente **vince
sempre**, quindi è un punto di partenza, mai un vincolo. Vale **solo in modalità
bare**: un `.ddep` ignora `STACK`.

### Quale scegliere

| Il progetto è… | STACK |
|---|---|
| un'app **Laravel** servita da nginx + PHP-FPM | `php-laravel` |
| PHP **generico** (no Laravel) su nginx + PHP-FPM | `php-nginx` |
| un sito **statico** (HTML/CSS/JS già pronti) | `static-nginx` |
| **SvelteKit + Spring Boot** (o altri jar) dietro reverse proxy | `node-spring-nginx` |
| un servizio **Python** (FastAPI, Flask) con unit systemd | `python-nginx` |
| nessuna delle precedenti | `none` |

### Cosa fa ciascuno

| STACK | composer | permessi | nginx | `WRITABLE_DIRS` di default |
|---|:--:|:--:|:--:|---|
| `php-laravel` | sì | sì | sì | `storage bootstrap/cache` |
| `php-nginx` | sì | sì | sì | `storage vendor` |
| `static-nginx` | no | sì | sì | *(nessuna)* |
| `node-spring-nginx` | no | sì | sì | *(nessuna)* |
| `python-nginx` | no¹ | sì | sì | *(nessuna)* |
| `none` | no | sì | **no** | *(nessuna)* |

- **`php-laravel`** — crea prima del post-install `storage/framework/{cache,
  sessions,views}`, `storage/logs` e `bootstrap/cache`: sono git-ignored, quindi
  un clone fresco non le ha e il primo `php artisan` fallirebbe («Please provide
  a valid cache path»). `vendor/` è popolata da composer come root e solo letta a
  runtime, perciò è deliberatamente **non** scrivibile.
- **`php-nginx`** — PHP generico. Scrivibili `storage` e `vendor`; `RUNTIME_DIRS`
  copre `storage`, `storage/sessions`, `storage/packages`.
- **`static-nginx`** — nessun composer, nessuna build: si pubblica il contenuto e
  si ricarica nginx.
- **`node-spring-nginx`** — niente composer: build (`npm`/`mvn`) e
  `systemctl restart` stanno in `POST_INSTALL`, nginx fa solo reverse proxy. Gli
  artefatti sono letti dall'utente delle unit systemd, quindi per default nessuna
  cartella del repo è scrivibile.
¹ `python-nginx` non usa composer ma accende `DO_VENV`: vedi
[Virtualenv Python](#virtualenv-python-do_venv).

- **`python-nginx`** — niente composer, ma **`DO_VENV="yes"`**: il deploy crea
  il virtualenv e vi installa i `requirements.txt` (vedi
  [sotto](#virtualenv-python-do_venv)). Unit systemd e riavvio restano in
  `POST_INSTALL`. **Nessuna cartella scrivibile per scelta**: il deploy fa
  `git reset --hard`, quindi lo stato tenuto dentro l'albero viene riportato
  indietro a ogni pubblicazione — e un file **tracciato** viene attivamente
  sovrascritto con la copia committata. Tieni SQLite, upload e cache **fuori**
  dall'albero e collegali con un symlink.
- **`none`** — nessuna assunzione: tutti i passi vengono dalla config. I permessi
  girano comunque, nginx **no**.

### Virtualenv Python (`DO_VENV`)

Acceso di default **solo** per `python-nginx`, ma attivabile su qualsiasi stack.
Crea il venv se manca e installa i requirements; un redeploy **riusa** il venv
esistente e reinstalla solo i requirements — il che rende anche il rollback
rapido.

| Parametro | Default | Significato |
|---|---|---|
| `DO_VENV` | *(dallo stack)* | `yes` crea il venv e installa i requirements |
| `VENV_PATH` | `.venv` | Relativo a `TARGET_PATH`, oppure **assoluto** |
| `VENV_PYTHON` | `python3` | Interprete usato per **creare** il venv (verificato dal pre-flight) |
| `VENV_REQUIREMENTS` | `requirements.txt` | Relativo a `TARGET_PATH`, oppure assoluto |
| `VENV_PIP_FLAGS` | `--upgrade --disable-pip-version-check` | Flag di `pip install` |

Serve `python3-venv` sul server:

```bash
sudo apt install -y python3 python3-venv
```

**Il venv non viene attivato** per i passi successivi: un `activate` resterebbe
appiccicato a ogni comando seguente. Richiama l'interprete **per percorso**, sia
in `POST_INSTALL` sia nella unit systemd:

```bash
POST_INSTALL=(
  ".venv/bin/python manage.py migrate --noinput"
  ".venv/bin/python manage.py collectstatic --noinput"
)
```

```ini
ExecStart=/opt/www/progetto/.venv/bin/uvicorn main:app --host 127.0.0.1 --port 8000
```

> **Attenzione a dove lo metti.** Un `.venv` dentro `TARGET_PATH` sopravvive al
> `git reset --hard` del deploy **solo perché è git-ignored**. Se non lo è —
> oppure se preferisci che non venga toccato affatto — punta `VENV_PATH` fuori
> dall'albero:
>
> ```bash
> VENV_PATH="/var/lib/progetto/venv"
> ```

### Sovrascrivere i default

Ogni valore dello stack si sovrascrive nella config:

```bash
STACK="php-nginx"
DO_COMPOSER="no"                  # questo progetto non usa composer
DO_VENV="yes"                     # ...ma ha un virtualenv Python
WRITABLE_DIRS_EXTRA="public/media" # aggiunge al default dello stack
# WRITABLE_DIRS="..."             # SOSTITUISCE il default dello stack
```

`DO_COMPOSER`, `DO_PERMISSIONS`, `DO_NGINX`, `DO_EMAIL` accettano `yes`/`no`;
`WRITABLE_DIRS` sostituisce l'elenco dello stack, `WRITABLE_DIRS_EXTRA` lo
estende, `RUNTIME_DIRS` sostituisce le cartelle create prima del post-install.

Uno `STACK` non previsto è un **errore fatale**, non un default silenzioso.
Aggiungerne uno è un ramo `case` in `apply_stack_defaults()` — nient'altro
cambia.

### Prerequisiti `php-nginx` / `php-laravel`: PHP & Composer (Debian)

Il deploy assume che PHP (≥ 8.1, con le estensioni che l'app richiede), Composer,
git e nginx siano già sul server. Una volta sola:

```bash
sudo apt update
sudo apt install -y \
  curl git unzip nginx \
  php-cli php-fpm php-sqlite3 php-mbstring php-curl php-xml
# php-sqlite3 fornisce pdo_sqlite; mbstring/openssl servono a config e PHPMailer.
# Verifica:  php -v  e  php -m | grep -i -E 'sqlite|mbstring'
```

Composer globale, verificando l'installer contro la firma pubblicata:

```bash
sudo curl -sS https://getcomposer.org/installer -o composer-setup.php
HASH=`curl -sS https://composer.github.io/installer.sig`
php -r "if (hash_file('SHA384', 'composer-setup.php') === '$HASH') { echo 'Installer verified'; } else { echo 'Installer corrupt'; unlink('composer-setup.php'); } echo PHP_EOL;"
sudo php composer-setup.php --install-dir=/usr/local/bin --filename=composer
rm -f composer-setup.php
composer --version
```

### nginx vhost + PHP-FPM (obbligatorio — l'app è dinamica)

Lo strumento tira il codice e ricarica nginx, ma **non** scrive il vhost: si
configura una volta sul server. Il document root deve essere la cartella
**`public/`** dell'app, e nginx deve passare i `.php` a **PHP-FPM**. Senza il
blocco `location ~ \.php$`, nginx serve il *sorgente PHP come file statico* e
ogni chiamata API restituisce codice invece di JSON.

```nginx
server {
    listen 80;
    server_name progetto.example.com;
    root /opt/www/progetto/public;      # <-- public/, NON la root del progetto
    index index.html index.php;

    location / {
        try_files $uri $uri/ =404;
    }

    # Esegue PHP via PHP-FPM. Il socket DEVE corrispondere alla versione
    # installata (controlla con: ls /run/php/ — es. php8.4-fpm.sock).
    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php8.4-fpm.sock;
    }

    # Mai servire i dotfile (.env, .git, …).
    location ~ /\.(?!well-known) { deny all; }
}
```

```bash
sudo ln -s /etc/nginx/sites-available/progetto /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
```

Verifica che PHP venga eseguito (non servito come sorgente):

```bash
curl -s -o /dev/null -w '%{http_code} %{content_type}\n' https://progetto.example.com/api/session.php
# atteso:  200 application/json
# se vedi application/octet-stream -> il blocco location ~ \.php$ manca o non matcha
```

La stessa verifica, resa parte del deploy:

```bash
HTTP_CHECK=( "https://progetto.example.com/api/session.php 200" )
```

**Troubleshooting `502 Bad Gateway`** su `/api/*.php` — nginx raggiunge il
`fastcgi_pass` ma PHP-FPM non risponde:

```bash
systemctl status 'php*-fpm' --no-pager          # FPM è attivo?
ls /run/php/                                     # quale socket esiste davvero
grep -R fastcgi_pass /etc/nginx/sites-enabled/   # quale socket si aspetta il vhost
sudo tail -n 30 /var/log/nginx/error.log         # la causa esatta
```

| Riga in error.log | Causa | Rimedio |
|---|---|---|
| `connect() to unix:/run/php/…sock failed (2: No such file or directory)` | socket assente (versione sbagliata / FPM giù) | punta `fastcgi_pass` al socket reale da `ls /run/php/`, `systemctl restart php<ver>-fpm` |
| `connect() … failed (13: Permission denied)` | `www-data` non accede al socket | imposta `listen.owner`/`listen.group = www-data` in `www.conf` di FPM |
| `upstream prematurely closed connection` | PHP-FPM è crashato sulla richiesta | leggi il fatal in `/var/log/php*-fpm.log` |

### Stack `php-laravel`

Applicazione **Laravel** su nginx + PHP-FPM: stessi prerequisiti di `php-nginx`,
ma con il layout di cartelle scrivibili di Laravel invece di `storage vendor`:

| | `php-nginx` | `php-laravel` |
|---|---|---|
| `WRITABLE_DIRS` | `storage vendor` | `storage bootstrap/cache` |
| `RUNTIME_DIRS` | `storage storage/sessions storage/packages` | `storage` + `storage/framework/{cache,sessions,views}` + `storage/logs` + `bootstrap/cache` |

Perché lo split è diverso:

- Laravel scrive in **`storage/`** (log, cache, sessioni file, **view Blade
  compilate**) e in **`bootstrap/cache/`** (cache di `config:cache` /
  `route:cache` / `view:cache`). Entrambe devono essere del web-server user, o il
  primo `php artisan` fallisce.
- Le sottocartelle di `storage/framework` sono **git-ignored**: un clone fresco
  non le contiene, quindi vanno **create prima del post-install**
  (`RUNTIME_DIRS`), altrimenti `migrate` / `config:cache` muoiono con *"Please
  provide a valid cache path"*.
- **`vendor/` non è scrivibile a runtime**: lo popola `composer install` come root
  e l'app lo legge soltanto, quindi resta fuori da `WRITABLE_DIRS` (a differenza
  di `php-nginx`).

Config tipica:

```bash
STACK="php-laravel"
POST_INSTALL=(
  "npm ci && npm run build"          # asset Vite (serve node/npm sul server)
  "db: php artisan migrate --force"  # saltato da --no-db
  "php artisan config:cache"
  "php artisan route:cache"
  "php artisan view:cache"
  "php artisan storage:link || true"
)
VERIFY=( "php artisan migrate:status" )      # come www-data: valida DB + permessi
ROLLBACK_CMDS=(                              # cosa rimette in servizio il codice vecchio
  "php artisan migrate:rollback --force --step=1"
  "php artisan config:cache"
)
HTTP_CHECK=( "https://progetto.example.com/ 200" )
```

### Stack `node-spring-nginx`

Stack multi-servizio: **frontend SvelteKit** (adapter-node) + **backend Spring
Boot** + eventuali microservizi (jar Java), database, dietro un **reverse proxy
nginx**. Niente PHP/composer: build (npm/maven) e restart dei servizi systemd
stanno in `POST_INSTALL`; nginx fa solo reverse proxy e viene ricaricato. Gli
artefatti (`frontend/build`, `*/target/*.jar`) sono letti dall'utente delle unit
systemd, quindi per default non serve nessuna cartella scrivibile nel repo.

La logica specifica del progetto va incapsulata in un comando del progetto (es.
`tools/postdeploy/PostDeploy.java`, single-file JDK 21+), invocato da
`POST_INSTALL`, così la config resta generica:

```bash
STACK="node-spring-nginx"
POST_INSTALL=(
  "java tools/postdeploy/PostDeploy.java build"     # npm ci + build, mvn package
  "java tools/postdeploy/PostDeploy.java restart"   # systemctl restart dei servizi
  "db: java tools/postdeploy/PostDeploy.java db --seed"
)
VERIFY=( "java tools/postdeploy/PostDeploy.java verify" )
HTTP_CHECK=( "http://127.0.0.1:8084/actuator/health" "http://127.0.0.1:3000/ 200" )
```

Prerequisiti sul server (Debian):

```bash
sudo apt update
sudo apt install -y curl git nginx postgresql maven openjdk-21-jdk
curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -   # Node LTS ≥ 20
sudo apt install -y nodejs
node -v && npm -v && java -version && mvn -v
```

Le **unit systemd** vanno predisposte una volta (il deploy fa build +
`systemctl restart`, non le scrive). Esempio backend Spring Boot:

```ini
[Unit]
Description=Backend (Spring Boot)
After=network.target postgresql.service
[Service]
User=www-data
WorkingDirectory=/opt/www/progetto/backend
ExecStart=/usr/bin/java -jar /opt/www/progetto/backend/target/backend.jar
Environment=SPRING_PROFILES_ACTIVE=postgres
Restart=on-failure
[Install]
WantedBy=multi-user.target
```

Frontend SvelteKit adapter-node:

```ini
[Unit]
Description=Frontend (SvelteKit adapter-node)
After=network.target
[Service]
User=www-data
WorkingDirectory=/opt/www/progetto/frontend
ExecStart=/usr/bin/node build
Environment=PORT=3000
Environment=ORIGIN=https://progetto.example.com
Restart=on-failure
[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now progetto-backend progetto-frontend
```

Il vhost nginx instrada `/`→frontend (3000), `/api`→backend, e va abilitato una
volta con `nginx -t && systemctl reload nginx`.

> **`db` vs `migrate`** nei tool di progetto: conviene che il comando di default
> applichi la baseline **solo se lo schema è assente** (non distruttivo sui
> redeploy) e che il rebuild completo (DROP + CREATE) sia un comando separato ed
> esplicito. Entrambi vanno marcati `db:` in `POST_INSTALL`, così `--no-db` li
> salta.

### Stack `python-nginx`

Servizio **Python** (FastAPI/uvicorn, Flask, qualunque WSGI/ASGI) avviato da una
**sua unit systemd** dietro nginx come reverse proxy. Niente PHP/composer, ma il
**virtualenv è gestito dal deploy** (`DO_VENV="yes"`, vedi
[Virtualenv Python](#virtualenv-python-do_venv)): unit systemd e riavvio restano
in `POST_INSTALL`, nginx fa solo reverse proxy e viene ricaricato.

Prerequisiti sul server (Debian):

```bash
sudo apt update
sudo apt install -y python3 python3-venv nginx
```

Config tipica:

```bash
STACK="python-nginx"
TARGET_PATH="/opt/www/progetto"

# VENV_PATH=".venv"                  # default; assoluto se lo vuoi fuori dall'albero
# VENV_REQUIREMENTS="requirements.txt"

POST_INSTALL=(
  "db: .venv/bin/python manage.py migrate --noinput"
  ".venv/bin/python manage.py collectstatic --noinput"
  "systemctl restart progetto"
)
VERIFY=( ".venv/bin/python tools/testenv.py" )
HTTP_CHECK=( "http://127.0.0.1:8000/health" "https://progetto.example.com/ 200" )
```

L'interprete si richiama **per percorso**: il deploy non attiva il venv, e la
unit systemd fa lo stesso.

```ini
[Unit]
Description=Progetto (FastAPI/uvicorn)
After=network.target
[Service]
User=www-data
WorkingDirectory=/opt/www/progetto
ExecStart=/opt/www/progetto/.venv/bin/uvicorn main:app --host 127.0.0.1 --port 8000
Restart=on-failure
[Install]
WantedBy=multi-user.target
```

> **Perché questo stack non dà nessuna cartella scrivibile nel repo.** Un progetto
> Python tiene il suo stato in una directory che il servizio scrive (SQLite,
> upload, cache), e il deploy fa `git reset --hard`: lo stato dentro
> `TARGET_PATH` viene riportato indietro a ogni pubblicazione. Peggio quando il
> file è **tracciato**, perché allora git **ripristina attivamente la copia
> committata sopra i dati vivi**, senza errore. Tieni lo stato **fuori**
> dall'albero e collegalo con un symlink, verificando che il link *sia* davvero un
> link: `ln -sfn` su una directory esistente crea il link *dentro* di essa ed esce
> `0`, fallendo silenziosamente. In alternativa elencalo in `WRITABLE_DIRS` solo
> se è genuinamente git-ignored e ricostruibile.

---

## Note operative

- **Le config sono codice privilegiato.** Sono file bash `source`d, e i comandi in
  `POST_INSTALL`/`POST_UP` sono eseguiti con `eval` come root (bare). Tienile con
  permessi restrittivi (`600`, proprietario root) e trattale come parte dello
  strumento, non come dati: chi può scrivere un `.dep` può eseguire codice come
  root al deploy successivo.
- **Il deploy non è atomico.** Il codice viene sostituito in-place: durante i
  passi di provisioning il sito serve già il codice nuovo. Il rollback limita il
  danno ma non lo azzera; per una finestra davvero nulla serve un altro modello
  (release dir + symlink), che imporrebbe di ripuntare vhost e unit systemd.
- **`git reset --hard` cancella le modifiche locali** in `TARGET_PATH` /
  `PROJECT_ROOT`. Non modificare i file sul server: non sopravvivono al deploy.
- **Lo stato del deploy** (`.state/`) sta accanto allo strumento. Se sposti
  l'installazione, portalo con te o perdi lo storico e con esso `--rollback`.
- **Ambiti di prova, non produzione.** I tre punti qui sopra — config eseguite
  come root, deploy non atomico, albero sovrascritto da `reset --hard` — sono
  accettabili su test, stage e locale, dove la velocità di iterazione vale più
  della garanzia. Non lo sono su un ambiente di produzione, che va installato da
  un pacchetto di rilascio versionato.

---

---

# Parte II — Rendere compatibile un progetto

Questa parte elenca **tutto** quello che un progetto deve fornire per essere
pubblicabile con `deployer.sh` sui suoi ambienti di **test, stage e locale**:
cartelle, file di configurazione e i due tool di progetto (`postdeploy` e
`testenv`). È scritta a partire dai tool realmente in uso nei progetti Sebyone,
non da convenzioni teoriche.

> Quanto segue riguarda gli ambienti di prova. Il percorso verso la produzione
> parte da un **pacchetto di rilascio** costruito dal progetto, non da questo
> strumento; ciò non toglie che i tool descritti qui (`postdeploy`, `testenv`) e
> le regole di idempotenza delle migrazioni siano gli stessi che quel percorso
> riuserà.

**La divisione del lavoro:** lo strumento è generico e non sa nulla del tuo
progetto — clona, provisiona, applica permessi, ricarica nginx, verifica e in
caso di errore fa rollback. Tutto quello che *sa cos'è* il progetto (quali
estensioni servono, come si costruisce, quale schema ha il DB) sta nel repository
del progetto, e lo strumento lo **invoca**.

## 1. Checklist

Il minimo indispensabile, in ordine di dipendenza:

- [ ] **Config** — `tools/devops/.deps/<progetto>.dep` (bare) o `.ddep` (docker),
      partendo dal template `.deps/example.*` dello strumento.
- [ ] **`postdeploy`** — il tool che costruisce, migra e riavvia. Serve appena il
      progetto ha una build, un servizio da riavviare o uno schema DB.
- [ ] **`testenv`** — il self-test dell'ambiente, eseguito **come utente web**.
      Serve sempre: è quello che distingue "il deploy è finito" da "l'app funziona".
- [ ] **(bare)** vhost nginx del progetto; **(docker)** `Dockerfile`,
      `docker-compose.yml`, entrypoint.
- [ ] **Unit systemd** (se il progetto è un servizio) — predisposte una volta sul
      server, non scritte dal deploy.
- [ ] **Cartelle di stato** — dichiarate in `RUNTIME_DIRS`/`WRITABLE_DIRS`, oppure
      tenute **fuori** dall'albero (vedi [§7](#7-migrazioni-e-dati-idempotenza)).
- [ ] **`.gitignore`** — le cartelle scrivibili a runtime devono essere ignorate.

---

## 2. Struttura delle cartelle

Convenzione consigliata, nel repository del **progetto**:

```
<progetto>/
├── tools/
│   ├── devops/                      copia dello strumento (o submodule)
│   │   ├── deployer.sh
│   │   └── .deps/                   (nascosta: serve `ls -a`)
│   │       └── <progetto>.dep       LA config del progetto  ← la scrivi tu
│   ├── postdeploy/
│   │   ├── PostDeploy.java          il tool di provisioning ← lo scrivi tu
│   │   └── README.md                doc del tool, accanto al tool
│   ├── testenv.php                  il self-test ambiente   ← lo scrivi tu
│   └── nginx/
│       └── <progetto>.conf          vhost di riferimento
├── database/
│   ├── schema-v<N>.sql              baseline dello schema
│   └── seed.sql                     dati iniziali (idempotenti)
└── …                                il progetto vero e proprio
```

Due punti che contano:

- **La documentazione del tool sta accanto al tool** (`tools/postdeploy/README.md`),
  non solo nel README del progetto: chi debugga un deploy alle 2 di notte guarda lì.
- **Lo strumento può stare altrove.** Sul server tipicamente è installato una volta
  in `/opt/deployer/` e serve tutti i progetti; la copia in `tools/devops/` serve a
  versionare la config accanto al codice. Le due cose non si escludono: il file
  `.dep` è lo stesso.

> Se copi lo strumento nel progetto, `.deps/` è dentro la copia. Se usi
> l'installazione centralizzata, la config va in `/opt/deployer/.deps/`. In
> entrambi i casi puoi puntare altrove con `DEPLOYER_CONF_DIR`.

> **Dove prendere lo script.** Nel repository dello strumento sta in
> `linux/debian/deployer.sh` (il percorso dichiara la piattaforma). **Quel
> percorso non si replica** dove lo installi: `deployer.sh` e la sua `.deps/`
> stanno accanto, come nell'albero qui sopra.

---

## 3. Il file di configurazione

Parti dal template (`.deps/example.dep` o `.deps/example.ddep`) e compila. È un file
bash `source`d: `KEY=value`, niente spazi attorno a `=`.

### Campi obbligatori

| Modalità | Obbligatori |
|---|---|
| **bare** (`.dep`) | `REPO_SSH_URL`, `TARGET_PATH`, e uno `STACK` valido |
| **docker** (`.ddep`) | `PROJECT_ROOT` (assoluto), `SERVICE`, un `COMPOSE_FILE` esistente |

Tutto il resto eredita i default dello stack. L'elenco completo dei parametri è
nella [Parte I](#file-di-configurazione).

### Esempio: progetto Laravel (bare)

```bash
STACK="php-laravel"

REPO_SSH_URL="git@github.com:sebyone/progetto.git"
REPO_SSH_KEY="/root/.ssh/id_ed25519_github"
BRANCH="main"

TARGET_PATH="/opt/www/progetto"
TARGET_USER="www-data"
TARGET_GROUP="www-data"

# Provisioning, come root, in TARGET_PATH. L'ordine conta.
POST_INSTALL=(
  "npm ci && npm run build"           # asset: prima di tutto il resto
  "db: php artisan migrate --force"   # tocca il DB -> tag 'db:'
  "php artisan config:cache"
  "php artisan route:cache"
  "php artisan storage:link || true"
)

# Verifica, come TARGET_USER, dopo i permessi.
VERIFY=( "php tools/testenv.php --no-mail" )

# Verifica dall'esterno: prova vhost, TLS e routing.
HTTP_CHECK=( "https://progetto.example.com/ 200" )

# Cosa rimette in servizio il codice precedente dopo un rollback.
ROLLBACK_CMDS=(
  "php artisan migrate:rollback --force --step=1"
  "php artisan config:cache"
)

NGINX_VHOST="/etc/nginx/sites-enabled/progetto"
SITE_URL="https://progetto.example.com"
```

### Esempio: servizio multi-componente (bare)

Quando il provisioning è complesso, **non gonfiare il `.dep`**: incapsula la
logica in un tool di progetto e limitati a invocarlo. La config resta leggibile e
il tool è testabile a mano.

```bash
STACK="node-spring-nginx"
REPO_SSH_URL="git@github.com:sebyone/progetto.git"
TARGET_PATH="/opt/www/progetto"

POST_INSTALL=(
  "java tools/postdeploy/PostDeploy.java build"
  "java tools/postdeploy/PostDeploy.java restart"
  "db: java tools/postdeploy/PostDeploy.java db --seed"
)
VERIFY=( "java tools/postdeploy/PostDeploy.java verify" )
HTTP_CHECK=( "https://progetto.example.com/ 200" )
```

### Esempio: container (docker)

```bash
PROJECT_ROOT="/opt/www/progetto"       # ASSOLUTO e obbligatorio
SERVICE="app"
COMPOSE_FILE="docker/docker-compose.yml"
ENV_FILE=".env"
DOCKER_NETWORK="progetto-net"

POST_UP=(
  "db: php artisan migrate --force"
  "php artisan config:cache"
)
HEALTHCHECK=( "php artisan about" )
HTTP_CHECK=( "http://127.0.0.1:8080/up" "https://progetto.example.com/ 200" )
```

### Dove va cosa

Sbagliare il passo è l'errore più comune. La regola:

| Il comando… | Va in | Gira come | Quando |
|---|---|---|---|
| costruisce, migra, riavvia | `POST_INSTALL` / `POST_UP` | **root** / nel container | prima dei permessi |
| tocca il database | idem, con prefisso **`db:`** | idem | saltabile con `--no-db` |
| verifica l'ambiente dell'app | `VERIFY` | **`TARGET_USER`** | dopo i permessi |
| verifica il servizio HTTP | `HTTP_CHECK` | dall'**host** | per ultimo |
| rimette in servizio il codice vecchio | `ROLLBACK_CMDS` | come sopra | solo dopo un rollback |

`POST_INSTALL` gira **come root e prima** dei permessi, così le migrazioni possono
scrivere; `VERIFY` gira **come utente web e dopo**, così valida ciò che l'app viva
vedrà davvero. Un controllo tipo «`storage/` è scrivibile?» messo in
`POST_INSTALL` passa sempre (root scrive tutto) e non prova nulla.

---

## 4. Il contratto che i tool devono rispettare

Vale per `postdeploy`, `testenv` e qualunque altro comando invocato dalla config,
in **qualsiasi linguaggio**. Sono sei regole, e sono tutte load-bearing.

### 4.1 Esci non-zero quando fallisci

Lo strumento decide se abortire (e fare rollback) **solo** dal codice d'uscita. Un
tool che stampa un errore ed esce `0` produce un deploy verde su un'applicazione
rotta.

Convenzione a tre livelli:

| Codice | Significato |
|---|---|
| `0` | successo |
| `1` | l'operazione è fallita |
| `2` | invocazione errata (comando sconosciuto, argomenti mancanti) |

In Java serve un `System.exit` esplicito: un'eccezione catturata e stampata **non**
cambia il codice d'uscita.

```java
public static void main(String[] args) {
    try {
        // …
    } catch (Exception e) {
        err(e.getMessage() == null ? e.toString() : e.getMessage());
        System.exit(1);          // senza questo, exit 0 = "tutto bene"
    }
}
```

In bash basta `set -euo pipefail` in testa; in PHP, `exit(1)` nei rami d'errore.

### 4.2 Controlla il codice d'uscita di ogni processo figlio

Se il tool lancia `npm`, `mvn`, `psql`, `systemctl`, un loro fallimento deve
diventare un fallimento del tool. Centralizzalo in un helper, così non puoi
dimenticartelo:

```java
static void run(Path cwd, Map<String,String> env, List<String> cmd) throws Exception {
    log("  $ " + String.join(" ", cmd));
    ProcessBuilder pb = new ProcessBuilder(cmd).inheritIO();   // output nel log del deploy
    if (cwd != null) pb.directory(cwd.toFile());
    pb.environment().putAll(env);
    int code = pb.start().waitFor();
    if (code != 0)
        throw new IllegalStateException("comando fallito (exit " + code + "): " + String.join(" ", cmd));
}
```

`inheritIO()` è deliberato: l'output di `npm`/`mvn` deve finire nel log del deploy,
altrimenti quando lo strumento aborta non sai perché. (Bufferizzare e stampare
solo in caso di successo è esattamente il contrario di quello che serve — e con un
`mvn` verboso rischia anche il deadlock sulla pipe non drenata.)

### 4.3 Lavora dalla root del progetto, con percorsi relativi

Lo strumento esegue ogni comando dentro `TARGET_PATH` (`cd "$TARGET_PATH" && …`),
quindi la **CWD è la root del repo**. Usa percorsi relativi (`database/schema.sql`,
`frontend`, `backend`) e dichiaralo nell'help del tool. Se un file manca, fallisci
con un messaggio che lo dica:

```java
if (!Files.exists(Path.of(SCHEMA_SQL)))
    throw new IllegalStateException("schema non trovato: " + SCHEMA_SQL + " (CWD errata?)");
```

Non usare percorsi assoluti, né percorsi relativi al file del tool.

### 4.4 Il primo token del comando deve essere un eseguibile su `PATH`

Il pre-flight dello strumento estrae la **prima parola** di ogni entry di
`POST_INSTALL`/`VERIFY` e verifica che sia su `PATH`, abortendo prima di toccare
qualsiasi cosa. Quindi:

```bash
POST_INSTALL=( "java tools/postdeploy/PostDeploy.java build" )   # ✓ 'java' è su PATH
POST_INSTALL=( "php tools/postdeploy.php build" )                # ✓ 'php'
POST_INSTALL=( "bash tools/postdeploy.sh build" )                # ✓ 'bash'
POST_INSTALL=( "./tools/postdeploy.sh build" )                   # ✗ non è un nome su PATH
```

Se preferisci lo script direttamente eseguibile, invocalo comunque con
l'interprete davanti: risolve anche il bit `+x` perso in un clone e i CRLF.

### 4.5 Nessuna credenziale hardcoded, nessuna password sulla riga di comando

Il tool deve **derivare** la connessione dalla configurazione del progetto, non
duplicarla: altrimenti dev, staging e produzione divergono in silenzio e un
redeploy scrive sul database sbagliato.

Il pattern reale, con precedenze esplicite:

```java
static final String PROP_DIR = System.getProperty("prop.dir", "backend/src/main/resources");

Properties base = loadProps(Path.of(PROP_DIR, "application.properties"));
String profile = firstNonBlank(
        System.getenv("SPRING_PROFILES_ACTIVE"),                  // 1. ambiente
        base.getProperty("spring.profiles.active"),                // 2. file base
        "postgres");                                              // 3. default
Properties prof = loadProps(Path.of(PROP_DIR, "application-" + profile + ".properties"));
String url = pick(prof, base, "spring.datasource.url");           // profilo > base
if (url == null || !url.startsWith("jdbc:postgresql://"))
    throw new IllegalStateException("spring.datasource.url non trovato (" + PROP_DIR + ", profilo " + profile + ")");
```

La password va passata **nell'ambiente del processo figlio**, mai come argomento
(finirebbe in `ps` e nel log del deploy), e mascherata nelle diagnostiche:

```java
Map<String,String> env() { return pass == null || pass.isEmpty() ? Map.of() : Map.of("PGPASSWORD", pass); }
// e in stampa:  "pass = " + (pass == null || pass.isEmpty() ? "<vuota>" : "***")
```

### 4.6 Offri un sottocomando diagnostico che non tocca nulla

Un `config` (o `--show`, `--check`) che risolve e stampa tutto — connessione DB
risolta, profilo attivo, percorsi, servizi — **senza** accedere al database né
modificare niente. È il modo più economico di rispondere a «perché sta scrivendo
sul DB sbagliato?», e si può lanciare in produzione senza pensarci.

---

## 5. `postdeploy` — provisioning

> Questa sezione dà il **contratto**. Il manuale di implementazione — helper da
> scrivere una volta, sottocomandi e specificità per stack — è in
> **[tools-specs.md](tools-specs.md)**.

Il tool che costruisce, migra e riavvia. Serve appena il provisioning supera un
paio di comandi: `POST_INSTALL` deve restare una lista di invocazioni leggibili,
non uno script bash annidato in un array.

### Perché un solo file, senza dipendenze

Il tool deve funzionare **prima** che il progetto sia costruito — è lui che lo
costruisce. Se richiede una build (un modulo Maven, un `pom.xml`, dei pacchetti
npm), non è disponibile esattamente quando serve. Quindi: **un file, solo la
libreria standard, nessun passo di build.**

- Java (JDK 21+): `java tools/postdeploy/PostDeploy.java <cmd>` — esecuzione
  diretta del sorgente, nessuna compilazione.
- PHP: `php tools/postdeploy.php <cmd>`.
- Bash: `bash tools/postdeploy.sh <cmd>`, con `set -euo pipefail`.

`npm`, `mvn`, `psql`, `systemctl` si invocano come processi esterni, non si
linkano.

### Sottocomandi consigliati

Modello collaudato — adatta i nomi, mantieni la separazione:

| Comando | Fa | Distruttivo |
|---|---|---|
| `build` | build del frontend e del backend (`npm ci && npm run build`, `mvn package`) | no |
| `restart` | riavvia i servizi, **tutti in una sola invocazione** | no |
| `db [--seed]` | applica la baseline **solo se lo schema è assente**; semina solo con `--seed` | no |
| `seeder` | solo seeding; **rifiuta** di girare se lo schema manca | no |
| `migrate [--seed]` | applica sempre la baseline (DROP + CREATE) | **SÌ** |
| `config` | stampa la connessione risolta, non accede al DB | no |
| `verify` | health-check HTTP con retry | no |
| `help` | uso, e la nota che la CWD deve essere la root | no |

Due dettagli non ovvi:

- **Riavvia i servizi in un colpo solo** — `systemctl restart a b c`, non tre
  chiamate: sequenziali lasciano finestre con metà stack su e metà giù.
- **Il comando distruttivo non va nel flusso automatico.** `migrate` esiste per i
  rebuild consapevoli, lanciati a mano. Nel `.dep` mettilo al massimo come
  commento. Nel flusso ci va `db`, che è guardato.

### Costanti in testa, non sparse

Portare il tool su un nuovo progetto deve significare cambiare otto righe:

```java
static final String[] SERVICES     = { "progetto-backend", "progetto-frontend" };
static final String   SCHEMA_SQL   = "database/schema-v8.sql";
static final String   SEED_SQL     = "database/seed.sql";
static final String   BACKEND_HEALTH = "http://127.0.0.1:8084/actuator/health";
static final String   PROP_DIR     = System.getProperty("prop.dir", "backend/src/main/resources");
```

### Log attribuibile

Prefissa ogni riga, stdout per il normale e stderr per gli errori, ed echo di ogni
shell-out. Le righe finiscono mescolate nel log dello strumento: devono dire da
dove vengono.

```java
static void log(String s) { System.out.println("[postdeploy] " + s); }
static void err(String s) { System.err.println("[postdeploy] ERRORE: " + s); }
```

### `verify`: il retry sta qui, non nello strumento

Un health-check lanciato subito dopo `systemctl restart` fallisce quasi sempre —
Spring Boot ci mette decine di secondi. Il budget di tentativi è responsabilità
del tool, che conosce i suoi servizi:

```java
for (int i = 1; i <= attempts; i++) {
    try {
        HttpResponse<Void> r = client.send(req, HttpResponse.BodyHandlers.discarding());
        if (r.statusCode() >= 200 && r.statusCode() < 400) { log("  " + name + " raggiungibile"); return; }
    } catch (Exception ignore) { /* non ancora pronto */ }
    Thread.sleep(2000);
}
throw new IllegalStateException(name + " non risponde dopo " + attempts + " tentativi: " + url);
```

Tre cose da copiare: budget **asimmetrici** per servizio (backend lento, sidecar
veloce), banda di successo **2xx–3xx** (un `302` verso il login significa che il
servizio è su), e timeout di connessione/richiesta, così un socket appeso non si
mangia tutto il budget. Il budget deve essere **finito**: un retry infinito
appende il deploy invece di abortirlo.

> `HTTP_CHECK` nella config e `verify` nel tool non si escludono: `verify` prova i
> servizi **interni** (`127.0.0.1:8084`), `HTTP_CHECK` prova la catena **pubblica**
> (vhost, TLS, routing). Servono entrambi.

---

## 6. `testenv` — verifica come utente web

Il self-test dell'ambiente, invocato da `VERIFY` e quindi eseguito **come
`TARGET_USER`**. È il controllo che distingue «il deploy è finito» da «l'app
funziona»: gira come l'utente del web server, dopo che i permessi sono stati
applicati, quindi vede esattamente quello che vedrà l'applicazione viva.

### Cosa deve controllare

- **Runtime** — versione dell'interprete, e le **estensioni** che l'app usa
  davvero (`pdo_sqlite`/`pdo_pgsql`, `mbstring`, `curl`, `openssl`).
- **Scrivibilità** — ogni cartella che l'app scrive: prova a **creare e cancellare
  un file**, non fidarti di `is_writable()`. Con ACL, `noexec` o mount read-only,
  i due esiti divergono.
- **Database** — connessione con le credenziali reali del progetto, e schema
  presente alla versione attesa.
- **Configurazione** — le variabili obbligatorie ci sono e non sono i placeholder
  del template (`APP_KEY` generata, segreti non vuoti).
- **Web server** — il socket PHP-FPM atteso esiste e il processo è attivo; è il
  controllo che intercetta il `502 Bad Gateway` prima dell'utente.
- **Effetti collaterali, dietro un flag** — se il tool sa mandare una mail di
  prova, `--no-mail` deve poterla sopprimere. La config usa quel flag
  (`VERIFY=( "php tools/testenv.php --no-mail" )`): un deploy automatico non deve
  spedire posta a ogni pubblicazione.

### Forma

```php
#!/usr/bin/env php
<?php
// tools/testenv.php — self-test dell'ambiente. CWD = root del progetto.
// Uso: php tools/testenv.php [--no-mail]
// Esce 0 se tutto passa, 1 al primo controllo fallito.

$noMail = in_array('--no-mail', $argv, true);
$fail   = 0;

function ok(string $m): void  { echo "  [ok]   $m\n"; }
function bad(string $m): void { global $fail; fwrite(STDERR, "  [FAIL] $m\n"); $fail++; }

// Estensioni richieste
foreach (['pdo_pgsql', 'mbstring', 'curl', 'openssl'] as $ext) {
    extension_loaded($ext) ? ok("estensione $ext") : bad("estensione $ext mancante");
}

// Scrivibilità reale: crea e cancella, non solo is_writable()
foreach (['storage', 'storage/logs', 'bootstrap/cache'] as $dir) {
    $probe = "$dir/.deploy-probe";
    if (@file_put_contents($probe, 'x') !== false && @unlink($probe)) {
        ok("scrivibile: $dir (come " . get_current_user() . ")");
    } else {
        bad("NON scrivibile: $dir (come " . get_current_user() . ")");
    }
}

// … connessione DB, versione schema, config obbligatoria, socket FPM …

if ($fail > 0) {
    fwrite(STDERR, "\n$fail controllo/i falliti — l'utente dell'app non soddisfa i requisiti.\n");
    exit(1);                       // aborta il deploy (e innesca il rollback)
}
echo "\nTutti i controlli passati.\n";
exit(0);
```

Esegui **tutti** i controlli e riporta il totale, invece di fermarti al primo: un
solo deploy ti dice tutto quello che manca. Ma esci comunque non-zero.

> **Sui progetti senza PHP** vale identico, cambiando linguaggio: il ruolo
> `VERIFY` è «un comando che gira come utente web e valida l'ambiente». Nei
> progetti Java quel ruolo lo copre il sottocomando `verify` di `PostDeploy`.

---

## 7. Migrazioni e dati: idempotenza

Il deploy **rigira su ogni pubblicazione**. Tutto ciò che sta in `POST_INSTALL`
deve poter girare N volte senza danni.

### Lo schema: guardia interrogata, non presunta

Distinguere il caso «prima installazione» da «redeploy» va fatto **interrogando lo
stato reale del database**, non con un file marker né spargendo
`CREATE TABLE IF NOT EXISTS`:

```java
// schema_info leggibile e non vuoto => schema presente.
static boolean schemaPresent(Db c) {
    try {
        Proc p = capture(c.env(), psql(c, "-tAc", "SELECT version FROM schema_info LIMIT 1"));
        return p.exit == 0 && !p.out.trim().isEmpty();
    } catch (Exception e) {
        return false;          // tabella assente => psql esce non-zero => schema assente
    }
}
```

Devono valere **entrambe** le condizioni: `psql` esce `0` **e** l'output non è
vuoto. `-tAc` (tuples-only, unaligned) rende l'output confrontabile con un
`trim()`.

Poi il ramo è banale:

```java
if (full)                    { /* migrate: DROP + CREATE, distruttivo */ }
else if (schemaPresent(c))   { log("Schema già presente — baseline NON riapplicata"); }
else                         { /* prima installazione: applica la baseline */ }
```

### `ON_ERROR_STOP=1`: l'omissione più costosa

`psql` esce **`0`** anche dopo che singoli statement sono falliti. Senza questo
flag, una migrazione rotta produce un deploy verde su uno schema incompleto:

```java
run(null, c.env(), psql(c, "-v", "ON_ERROR_STOP=1", "-f", file));
```

È una riga. È la più importante di tutta la guida.

### I dati: idempotenti nel SQL

Il seeding va reso ripetibile **nel SQL**, non con logica nel tool: id espliciti e
`ON CONFLICT DO NOTHING` **senza target**, così qualunque collisione di PK o
UNIQUE viene assorbita senza abortire la transazione. Dopo aver inserito id
espliciti, **riallinea le sequenze IDENTITY**, o il primo insert applicativo
esplode.

### Lo stato che non deve tornare indietro

Il deploy fa `git reset --hard`. Qualunque cosa che il servizio **scrive** dentro
`TARGET_PATH` viene riportata indietro a ogni pubblicazione. Il caso peggiore è il
file **tracciato**: git ripristina attivamente la copia committata **sopra i dati
vivi**, senza un errore.

Quindi, per DB SQLite, upload e cache:

- **Tienili fuori dall'albero** (es. `/var/lib/<progetto>/`) e collegali con un
  symlink;
- verifica che il link **sia** un link: `ln -sfn` su una directory esistente crea
  il link *dentro* di essa ed esce `0`, fallendo in silenzio;
- oppure elencali in `WRITABLE_DIRS`/`RUNTIME_DIRS` **solo** se sono davvero
  git-ignored e ricostruibili.

---

## 8. Rollback: cosa deve fornire il progetto

Se un passo fallisce dopo la sostituzione del codice, lo strumento ripristina il
commit precedente. Per default riesegue i comandi `POST_INSTALL` **già riusciti**
(esclusi quello fallito e i `db:`). Al progetto restano due responsabilità.

**1. Dichiarare `ROLLBACK_CMDS` se il codice vecchio ha bisogno di qualcosa** —
un rebuild, un restart, una cache ricostruita:

```bash
ROLLBACK_CMDS=(
  "java tools/postdeploy/PostDeploy.java build"
  "java tools/postdeploy/PostDeploy.java restart"
)
```

**2. Decidere cosa fare dello schema.** Il rollback riporta indietro **solo il
codice**: le migrazioni non si annullano rieseguendole. Se il tuo deploy migra il
DB, hai due strade oneste:

- **Migrazioni retrocompatibili** — il codice nuovo funziona sullo schema vecchio e
  viceversa (aggiungi colonne nullable, non rinominare né droppare nella stessa
  release). Il rollback del solo codice basta. È la strada consigliata.
- **Rollback esplicito dello schema** in `ROLLBACK_CMDS`
  (`migrate:rollback --step=1`, o un `down` scritto a mano). Funziona, ma va
  testato: una `down` mai eseguita è una `down` rotta.

Se non fai né l'una né l'altra, sappilo: dopo un rollback il codice vecchio girerà
sullo schema nuovo. A volte va bene, a volte no — ma è una decisione, non un caso.

---

## 9. Prima pubblicazione

Sul server, in ordine. Ogni passo verifica il precedente — sostituisci il nome del
progetto nella prima riga e il resto è copiabile così com'è:

```bash
PROG=progetto                                      # il nome del tuo progetto

# 1. Prerequisiti dello stack (una volta): interprete, estensioni, nginx,
#    Composer/Node/JDK, DB. Vedi la Parte I, sezione STACK.

# 2. Config in posizione, e lo strumento la vede
sudo cp "$PROG.dep" /opt/deployer/.deps/
sudo chmod 600 "/opt/deployer/.deps/$PROG.dep"      # è codice privilegiato
/opt/deployer/deployer.sh --list                   # deve elencare il progetto

# 3. Prova a vuoto: nessuna modifica, ma valida config e pre-flight
sudo /opt/deployer/deployer.sh "$PROG" --dry-run

# 4. Primo checkout: porta giù il codice e basta, senza eseguire nulla
sudo /opt/deployer/deployer.sh "$PROG" --init

# 5. Predisponi vhost nginx e unit systemd (una volta) — ora i percorsi
#    del progetto esistono davvero, poi:
sudo nginx -t

# 6. Primo deploy, senza toccare il DB: isola i problemi di codice/permessi
sudo /opt/deployer/deployer.sh "$PROG" --no-db

# 7. Verifica la connessione al DB risolta dal tool, prima di migrare
cd "/opt/www/$PROG" && java tools/postdeploy/PostDeploy.java config

# 8. Deploy completo
sudo /opt/deployer/deployer.sh "$PROG"

# 9. Storico: da qui in poi --rollback ha un bersaglio
sudo /opt/deployer/deployer.sh "$PROG" --history
```

Il passo 6 conviene sempre: separa «il codice non si costruisce / i permessi sono
sbagliati» da «la migrazione fallisce», che è la metà dei primi deploy.

---

## 10. Errori tipici

Raccolti dai deploy reali, in ordine di quanto costano.

| # | Errore | Conseguenza | Rimedio |
|---|---|---|---|
| 1 | `psql` senza `-v ON_ERROR_STOP=1` | Migrazione rotta, **deploy verde**, schema incompleto | Aggiungi il flag |
| 2 | Comando distruttivo in `POST_INSTALL` | Ogni redeploy azzera i dati dell'ambiente | Nel flusso solo il comando guardato; il distruttivo a mano |
| 3 | Tool che esce `0` dopo un errore | Lo strumento non aborta, nessun rollback | `System.exit(1)` / `exit 1` espliciti |
| 4 | Exit code dei processi figli ignorato | `npm`/`mvn`/`systemctl` falliti passano inosservati | Un helper `run()` che solleva su exit ≠ 0 |
| 5 | Manca il tag `db:` sui comandi che scrivono sul DB | `--no-db` scrive comunque: non è più un update di solo codice | Prefissa `db:` |
| 6 | Stato scrivibile dentro `TARGET_PATH` e **tracciato** | `git reset --hard` ripristina il file committato **sopra i dati vivi** | Stato fuori dall'albero + symlink verificato |
| 7 | Credenziali DB hardcoded nel tool | Ambienti divergenti, scritture sul DB sbagliato | Derivale dalla config del progetto |
| 8 | Password come argomento di `psql` | Credenziali in `ps` e nel log del deploy | `PGPASSWORD` nell'ambiente del figlio |
| 9 | Health-check senza retry | Fallisce quasi sempre dopo un restart | Retry con budget finito, banda 2xx–3xx |
| 10 | Controlli d'ambiente in `POST_INSTALL` | Passano come root, l'app fallisce come `www-data` | Spostali in `VERIFY` |
| 11 | Primo token non su `PATH` (`./tools/x.sh`) | Il pre-flight aborta il deploy | `bash tools/x.sh`, `php …`, `java …` |
| 12 | Il tool ha bisogno di una build | Non è disponibile proprio quando serve | File unico, solo libreria standard |
| 13 | Percorsi assoluti o relativi al file del tool | Funziona in locale, rompe sul server | Relativi alla root; la CWD è garantita |
| 14 | Seed non idempotente | Il secondo deploy aborta su collisione di PK | `ON CONFLICT DO NOTHING` + riallinea le sequenze |
| 15 | Output dei figli bufferizzato | Il deploy aborta e non sai perché | `inheritIO()` |
| 16 | Servizi riavviati uno per uno | Finestre con metà stack giù | `systemctl restart a b c` |
| 17 | `testenv` che manda mail a ogni deploy | Posta a ogni pubblicazione | Flag `--no-mail`, usato nella config |

---

## Riferimenti

- **[INSTALL.md](../INSTALL.md)** — scaricare e installare lo strumento su Linux.
- **[tools-specs.md](tools-specs.md)** — manuale di implementazione dei tool
  `postdeploy` e `testenv`: forma, helper riusabili, sottocomandi, e le
  specificità di ciascuno `STACK`.
- **[AI-facing.md](../AI-facing.md)** — la Parte II in forma operativa, per
  agenti AI che devono adeguare un progetto: struttura, config, contratto e una
  checklist verificabile.
- **[CHANGELOG.md](../CHANGELOG.md)** — storico delle versioni e note di migrazione.
- **`.deps/example.dep` / `.deps/example.ddep`** — i template commentati da cui
  partire, accanto allo script (`linux/debian/.deps/` nel repository).
- **`./deployer.sh --help`** — comandi, opzioni, passi del deploy ed esempi,
  sempre allineati alla versione installata.

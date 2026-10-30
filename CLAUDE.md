# CLAUDE.md

Guida per lavorare su questo repository. Sebyone S.r.l. — proprietario, © 2026.

## Cos'è

`devops-deployer` è la **copia canonica** di uno strumento di deploy parametrico:
un solo script bash (`deployer.sh`) pubblica molti progetti su due runtime. Non
è un'applicazione: non ha build, non ha dipendenze, non ha test runner.

**Ambito: test, stage e locale — mai produzione.** Lo strumento pubblica
direttamente dalla repository GitHub di sviluppo (`fetch` + `reset --hard` su un
ramo), quindi porta sull'ambiente lo stato corrente del ramo, non un artefatto
versionato. La produzione si installa dai **pacchetti di rilascio**. Questo
vincolo è deliberato e va preservato: se una modifica introduce funzionalità che
hanno senso solo in produzione (deploy atomici con release dir + symlink,
installazione da artefatto versionato, orchestrazione multi-host), è il segnale
che appartiene a un altro strumento, non a questo. Le descrizioni in `--help`,
README, INSTALL e guida dichiarano tutte l'ambito: tienile allineate.

Il repository contiene **solo la meccanica del deploy**, mai la logica di un
progetto specifico. La regola sta in [README.md](README.md#strumento-vs-progetto)
e va rispettata in ogni modifica:

> Se un file sa *cos'è* il progetto (config `.deps/<progetto>.dep`, `tools/…`) →
> sta nel repo del progetto. Se è la meccanica uguale per tutti → sta qui.

Perciò `.deps/` traccia **solo** `example.dep` e `example.ddep`: i `.dep`/`.ddep`
reali sono git-ignored e vivono sui server o nei repo dei progetti.

## Struttura

| Percorso | Cosa contiene |
|---|---|
| [linux/debian/deployer.sh](linux/debian/deployer.sh) | L'intero strumento: ~1400 righe, bash, `set -euo pipefail`. Unico artefatto eseguibile. |
| [linux/debian/.deps/example.dep](linux/debian/.deps/example.dep) | Template modalità **bare** (nginx + PHP-FPM / systemd). |
| [linux/debian/.deps/example.ddep](linux/debian/.deps/example.ddep) | Template modalità **docker** (Docker Compose). |
| [docs/DEPLOYER.md](docs/DEPLOYER.md) | **La guida**, in due parti: *Parte I* lo strumento (passi, parametri, stack, prerequisiti, troubleshooting), *Parte II* come rendere compatibile un progetto e il contratto dei tool `postdeploy`/`testenv`. |
| [INSTALL.md](INSTALL.md) | Installazione su Linux: requisiti, primo progetto, aggiornamento, disinstallazione. |
| [CHANGELOG.md](CHANGELOG.md) | Storico delle versioni e note di migrazione. |
| [docs/tools-specs.md](docs/tools-specs.md) | Manuale di implementazione dei tool di progetto `postdeploy`/`testenv`: forma, helper, sottocomandi, specificità per `STACK`. Da aggiornare quando cambia uno stack o il contratto. |
| [AI-facing.md](AI-facing.md) | Contratto in forma operativa per **agenti AI** che adeguano un progetto: struttura, config, sei regole dei tool, checklist verificabile. |

**Il percorso `linux/debian/` è la piattaforma, non la struttura d'installazione.**
Lo strumento è costruito e provato per Debian; una porta su un'altra piattaforma
andrà *di fianco*, non al posto di questa. Sul server quel percorso **non si
replica**: `deployer.sh` si installa in `/opt/deployer` con `.deps/` accanto e
`.state/` (storico dei deploy, git-ignored) scritto dallo script stesso.
`CONF_DIR` e `STATE_DIR` derivano da `SCRIPT_DIR`, quindi restano accanto allo
script ovunque sia installato — nel repo risolvono a `linux/debian/.deps`, ed è
per questo che i template stanno lì e non in root.

## Architettura di `deployer.sh`

Un solo file, letto dall'alto in basso; le sezioni sono marcate da commenti
`# ── … ──` e `# === … ===`. L'ordine è: helper e `--help` → parsing argomenti →
risoluzione config e **modalità** → default globali → `apply_stack_defaults` →
validazione per modalità → stato/rollback → `git_checkout` → `deploy_bare` /
`deploy_docker` → dispatch finale.

Punti da conoscere prima di toccare qualcosa:

- **L'estensione della config sceglie la modalità.** `.dep` → `MODE=bare`,
  `.ddep` → `MODE=docker`. Un `.dep` può dichiarare `MODE` esplicitamente. Se
  esistono entrambe le config per lo stesso nome la risoluzione **si ferma**:
  serve `--bare`/`--docker` (`FORCE_MODE`). Non reintrodurre un default
  implicito — pubblicare nella modalità sbagliata è peggio che non pubblicare.
- **La config è bash `source`d**, non un formato dati. È **codice privilegiato**:
  `POST_INSTALL`/`POST_UP` vengono eseguiti con `eval` come root in modalità
  bare. Ogni nuovo parametro va dichiarato con il suo default nella sezione dei
  default globali, altrimenti `set -u` fa fallire lo script.
- **Codice condiviso vs specifico.** Config, checkout git, stato, rollback,
  `--no-db`, `HTTP_CHECK`, `--update` sono condivisi: solo i passi del runtime
  divergono in [`deploy_bare`](linux/debian/deployer.sh#L764) e
  [`deploy_docker`](linux/debian/deployer.sh#L1169). Una funzionalità che vale per entrambe le
  modalità va nel codice condiviso, non duplicata nei due rami.
- **`run …`** esegue, oppure stampa soltanto sotto `--dry-run`. Ogni comando che
  **modifica** qualcosa passa da `run`; le letture no. Aggiungendo un passo,
  verifica che `--dry-run` resti innocuo.
- **Prefisso `db:` e set con label** — le voci di `POST_INSTALL`/`POST_UP` che
  toccano il database si marcano `"db: …"` (set `default`) o `"db:<label> …"`
  (set nominato). `cmd_db_label` estrae il set, `cmd_strip` toglie il tag,
  `cmd_db_selected` decide se eseguire in base a `--no-db` e `DB_ONLY`
  (`--db:<label>`). Il tag vale **solo in testa** all'entry: `php artisan
  db:seed` è un comando, non un tag. `--list-db` elenca i set dichiarati.
  **Senza flag gira solo il set `default`**: i set con label sono opt-in (3.0.0).
  Non reintrodurre l'esecuzione automatica di tutti i set — un seed che riparte a
  ogni deploy è ciò che il tag esiste per evitare.
- **Virtualenv Python.** `DO_VENV` è il passo speculare a `DO_COMPOSER`: acceso
  di default solo da `python-nginx`, crea il venv se manca e installa i
  requirements. **Non attivare mai il venv** per i passi successivi — un
  `activate` resterebbe appiccicato a ogni comando: la config richiama
  l'interprete per percorso (`.venv/bin/python …`). `VENV_PYTHON` va verificato
  nel pre-flight, come ogni binario richiesto.
- **Stack (solo bare).** [`apply_stack_defaults`](linux/debian/deployer.sh#L422) riempie **solo
  i valori vuoti**: ciò che la config imposta vince sempre. Per aggiungere uno
  stack basta un `case` qui — e aggiornare l'elenco nel messaggio d'errore, in
  `--help`, in `.deps/example.dep` e in `docs/DEPLOYER.md`.
- **Rollback.** Il commit in produzione è registrato *prima* di ogni modifica;
  un fallimento dopo la sostituzione del codice lo ripristina. Lo storico è
  `.state/<progetto>.history` (una riga per deploy riuscito), anche il rollback
  viene registrato. Le **migrazioni non vengono annullate**: è il progetto a
  dichiararle in `ROLLBACK_CMDS`.
- **`ACTION` decide il ramo finale**: `deploy` (default), `rollback`, `init`,
  `checkout`, `update`, `check`, `list-db`, `new`, `import`, `import-all`.
  `checkout` aggiorna l'albero e si ferma: come `init` **non** chiama
  `state_record` e non innesca rollback — non c'è stato a metà da annullare. `new` dispatcha **prima** della
  risoluzione della config (scrive un file che non esiste ancora); `import` e
  `list-db` **dopo** (servono `REPO_DIR` e `MODE`). `init` e `update` escono prima di `deploy_bare`/`deploy_docker`; un
  comando nuovo che non è un deploy si aggiunge lì, non dentro i due rami. `init`
  **non** chiama `state_record`: registrare qualcosa che non è stato pubblicato
  darebbe a `--rollback` un bersaglio falso.
- **Formato dello storico**: `<timestamp> <commit> <branch> <mode> [rev.<n>]`,
  una riga per deploy riuscito. Campi nuovi si aggiungono **in coda**: le righe
  già scritte restano leggibili e `state_prev_commit` (che legge `$2`) non si
  rompe. `CONF_REVISION` è opzionale e traccia la revisione della config, non la
  compatibilità.
- **`--env-refresh` non fa `source` degli `.env`.** Li legge riga per riga: un
  `.env` contiene segreti e testo arbitrario, e sourcearlo lo eseguirebbe come
  root. I valori si copiano verbatim (virgolette, spazi, `#` nel valore), il
  risultato è mode 600. Non inserirlo fra i passi del deploy: riscriverebbe gli
  `.env` a ogni pubblicazione.
- **`--import-all` scansiona un monorepo.** Prende il percorso di un *checkout*
  (non un nome di progetto), quindi dispatcha **prima** della risoluzione della
  config. Importa ma **non pubblica**: un deploy multiplo automatico lascerebbe
  uno stato misto al primo fallimento. La fusione è in `merge_one_config()`,
  condivisa con `--import`: non duplicarla. Prima di sovrascrivere scrive due
  backup — uno datato che **si accumula** e il `.bak` semplice che punta
  all'ultimo: un solo `.bak` verrebbe sovrascritto dall'import successivo.
- **`--import` fonde, non copia.** La config del progetto porta i *passi*
  (`STACK`, `POST_INSTALL`, `VERIFY`…), quella in `CONF_DIR` conserva i valori
  della *macchina* (`TARGET_PATH`, `REPO_SSH_KEY`, `NGINX_VHOST`…). L'elenco da
  preservare è in `import_config`: se aggiungi un parametro che descrive il
  server, aggiungilo lì o un import lo azzererà.
- **Config del progetto vs config in uso.** Dopo il checkout,
  `check_project_conf_revision` cerca la config versionata nel progetto (sotto
  `tools/`) e confronta la `CONF_REVISION` con quella in uso. È **solo un
  avviso**: la config in `CONF_DIR` comanda, perché contiene percorsi e chiavi
  della macchina. Non trasformarlo in un errore né in una sincronizzazione
  automatica.
- **Compatibilità config/strumento.** Una config può dichiarare
  `MIN_DEPLOYER_VERSION`; `check_configs` la confronta con `ver_lt` (numerico su
  `MAJOR.MINOR.PATCH`). Il campo si legge con `sed`, **mai** facendo `source`:
  la verifica passa su tutte le config di `.deps`, e sourcearle eseguirebbe
  codice root di progetti che non si stanno pubblicando. Se aggiungi una
  funzionalità che rompe le config vecchie, alza `DEPLOYER_VERSION` e documenta
  quale `MIN_DEPLOYER_VERSION` serve.
- **`--update` scarica con cache-busting.** `raw.githubusercontent.com` ha una
  cache CDN di 5 minuti: senza `Cache-Control: no-cache` e il parametro `_cb=`
  un edge può servire il file precedente, e l'update conclude «già aggiornato»
  senza fare nulla. Non togliere quei due accorgimenti da `self_update`.
- **`--update` si autosostituisce** e per questo valida prima di scrivere:
  non-vuoto, shebang bash, `bash -n`, versione dichiarata, backup `.bak`. Se
  cambi il formato di `--version`, controlla l'estrazione in
  [`self_update`](linux/debian/deployer.sh#L193) — una regressione lì rompe l'aggiornamento
  su tutti i server.

## Convenzioni

- **Bash su Debian.** Target: bash 4.4+ su Debian stable. `set -euo pipefail` è
  attivo. Niente dipendenze oltre coreutils, `git`, `curl`/`wget` e ciò che il
  passo richiede (`composer`, `nginx`, `docker`).
- **Line ending LF, sempre.** [.gitattributes](.gitattributes) lo forza su
  `*.sh`, `*.dep`, `*.ddep`, `*.md`. Un CRLF rompe lo shebang (`bad interpreter:
  …bash^M`) e lascia un carriage return in coda alle variabili della config. Si
  sviluppa da Windows: non aggirare questa regola.
- **Commenti in inglese nello script, documentazione in italiano.** Nel codice i
  commenti spiegano *perché*, non *cosa*: le sezioni lunghe di
  `apply_stack_defaults` documentano il motivo per cui uno stack ha quei default.
  Mantieni questa densità.
- **Errori azionabili.** `die` deve dire cosa è andato storto **e** come
  rimediare (`Fix: …`), non solo il sintomo. È lo stile di tutto lo script.
- **Fallire prima di modificare.** Ogni modalità ha un pre-flight che verifica
  utenti, permessi, binari su `PATH` e prerequisiti *prima* della prima
  modifica. Un nuovo passo che richiede un binario va aggiunto al pre-flight.
- **`--help` su stdout ed esce `0`** (pipeable); l'uso breve degli errori va su
  **stderr**. Codici d'uscita: `0` ok, `1` errore, `2` invocazione senza
  progetto.

## Fare una modifica

Non c'è build né suite di test. Il ciclo è:

```bash
cd linux/debian
bash -n deployer.sh                      # sintassi: obbligatorio prima di committare
shellcheck deployer.sh                   # se disponibile
./deployer.sh --help                     # il riferimento è nello script: va aggiornato con la modifica
./deployer.sh --list
./deployer.sh <progetto> --dry-run       # su un server, con una config reale
```

Prima di considerare finita una modifica funzionale, controlla che restino
allineati:

1. `DEPLOYER_VERSION` e l'intestazione `# Version :` in [deployer.sh](linux/debian/deployer.sh#L9) — **due punti nello stesso file**.
2. `show_help` in [deployer.sh](linux/debian/deployer.sh#L73).
3. `linux/debian/.deps/example.dep` / `.ddep` — i template sono documentazione: ogni parametro nuovo si commenta lì.
4. [docs/DEPLOYER.md](docs/DEPLOYER.md) — **Parte I** per parametri e passi, **Parte II** se cambia il contratto con i progetti.
5. [CHANGELOG.md](CHANGELOG.md) — **sempre**, con le note di migrazione se la modifica è incompatibile.
6. [README.md](README.md) — se cambiano comandi, opzioni o versione.
7. [INSTALL.md](INSTALL.md) — se cambiano requisiti, percorsi d'installazione o la procedura di update.
8. [AI-facing.md](AI-facing.md) — se cambia il contratto con i progetti o l'elenco degli `STACK`: è la fonte che gli agenti AI seguono, e un'informazione stale lì produce progetti non conformi.
9. [docs/tools-specs.md](docs/tools-specs.md) — se cambia uno `STACK` o ciò che il deploy fa *al posto* del progetto (es. il venv dalla 3.2.0): il documento dice esplicitamente cosa NON rifare in `postdeploy`.

Una versione nuova va rilasciata su `main`: i server si allineano con
`./deployer.sh --update`, che scarica da
`raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh`
(sovrascrivibile con `DEPLOYER_UPDATE_URL`, es. un URL che porta un token).
Una modifica retrocompatibile a metà non esiste: appena è su `main`, il prossimo
`--update` la porta in produzione.

Se sposti di nuovo lo script nel repository, ricordati che **`--update` è
asimmetrico**: la copia installata usa l'URL che aveva *quando è stata
installata*, non quello nuovo. Un cambio di percorso rompe l'update delle copie
già in campo — falliscono in modo pulito, senza toccare lo script in esecuzione,
ma il primo allineamento va fatto a mano (vedi il changelog in
[docs/DEPLOYER.md](docs/DEPLOYER.md)).

## Compatibilità

I `.dep` e `.ddep` esistenti stanno su server in produzione e **non** sono in
questo repository. Rinominare o rimuovere un parametro rompe silenziosamente un
deploy che non puoi vedere. Preferisci sempre aggiungere un parametro con un
default che conserva il comportamento attuale; se un cambiamento è
incompatibile, va dichiarato nel changelog con le istruzioni di migrazione (come
fu per `PROJECT_ROOT` in 2.0.0).

## Git

Paolo fa da sé commit e push: apporta le modifiche ai file e fermati lì.

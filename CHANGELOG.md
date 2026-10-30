# Changelog

> **Sebyone S.r.l.** — <https://sebyone.it> · `deployer.sh`
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.

Storico delle versioni dello strumento. La versione installata si legge con
`./deployer.sh --version`; l'aggiornamento si fa con `./deployer.sh --update`
(vedi [INSTALL.md](INSTALL.md)).

Fino alla 1.x lo strumento erano due script separati, `bare/deploy.sh` e
`docker/ddeploy.sh`, numerati indipendentemente: i loro storici sono in coda,
sotto [Storico 1.x](#storico-1x--bare-deploysh).

---

## Versioni

- **3.6.2** — README riorganizzato: un esempio d'uso per ogni comando e opzione.

  Il README elencava i comandi in due tabelle, ma **nessuno aveva un esempio**
  accanto: per sapere come si invoca un comando bisognava passare da `--help` o
  dalla guida.

  La sezione «Comandi» è ora un ricettario, raggruppato per intento —
  *Pubblicare*, *Preparare il codice senza pubblicare*, *Tornare indietro*,
  *Configurazioni*, *Lo strumento* — con un blocco shell per gruppo e una riga
  di commento per comando. Le tabelle restano, spostate sotto «Riferimento».

  Nel giro: la vecchia sezione «Pubblicare» ripeteva buona parte di quegli
  esempi e diventa «Prima pubblicazione», con il solo flusso di avvio; le note
  sostanziali (regola di fusione di `--import`, backup, set `db:` opt-in)
  restano, spostate accanto all'esempio che le riguarda. Tolto anche un
  `--list-db` che compariva sia fra i comandi sia fra le opzioni.

  Verificato eseguendo: ogni flag citata negli esempi è riconosciuta dallo
  script, e i comandi completabili in locale escono `0`.

- **3.6.1** — documentazione completata per i comandi recenti. Nessuna modifica
  al comportamento dello strumento.

  Un controllo di copertura ha mostrato che i comandi aggiunti fra la 3.4.0 e la
  3.6.0 erano documentati in `--help`, guida, README e changelog, ma **non**
  negli altri documenti:

  - **`INSTALL.md`** guadagna una sezione «Manutenzione corrente» con
    `--checkout`, `--env-refresh`, `--import` e `--import-all`: prima si fermava
    alla prima pubblicazione e all'aggiornamento dello strumento.
  - **`AI-facing.md`** spiega i due comandi che riguardano ciò che l'agente
    scrive nel progetto — `--import` (da cui la regola di alzare
    `CONF_REVISION`) e `--env-refresh`.
  - **`docs/tools-specs.md`** aggiunge la sezione «Il file `.env` e il suo
    example»: l'example non è solo documentazione, è ciò da cui `--env-refresh`
    ricostruisce gli `.env` degli ambienti. Da qui le regole su cosa succede a
    una chiave tolta, ai commenti e ai placeholder, più una voce di checklist.

- **3.6.0** — nuovo **`--env-refresh`**: ricostruisce gli `.env` dai loro example.

  Quando un `.env.example` guadagna una chiave, quella chiave va aggiunta a mano
  in ogni ambiente senza perdere i valori già in uso. Il comando ricostruisce
  ciascun `.env` con la **struttura** del suo example (chiavi, ordine, commenti)
  e i **valori** dell'`.env` esistente.

  ```bash
  ./deployer.sh <progetto> --env-refresh
  ```

  Tratta **tutti** gli example del checkout — `.env-example`, `.env.example`,
  `*.env-example`, `*.env.example` — quindi un monorepo si sistema in un colpo
  solo; ogni `.env` viene scritto accanto al suo example.

  | La chiave è… | Esito |
  |---|---|
  | in **entrambi** | si conserva il **valore** esistente, verbatim |
  | solo nell'**example** | si usa la riga dell'example (placeholder) |
  | solo nel **`.env`** | **scartata**, ma nominata nell'output e conservata nel backup datato |

  I file sono letti **riga per riga, mai con `source`**: un `.env` contiene
  segreti e testo arbitrario, e sourcearlo significherebbe eseguirlo come root.
  I valori sono copiati così come sono scritti — virgolette, spazi e un `#`
  dentro il valore vengono preservati. Il risultato è scritto mode `600`.

  Backup come per `--import` (datato + `.bak`), rispetta `--dry-run` ed è
  **idempotente**. **Non fa parte del deploy** di proposito: riscriverebbe gli
  `.env` a ogni pubblicazione anche quando non serve.

- **3.5.1** — i backup di `--import` / `--import-all` non si sovrascrivono più.

  Entrambi i comandi salvavano già la config sostituita in un `.bak`, ma quel
  file veniva **sovrascritto dall'import successivo**: di una serie di import
  sopravviveva solo l'ultima versione.

  Ora il backup è **datato e si accumula**, e il `.bak` semplice resta comunque,
  puntando alla più recente — così nulla che cerchi quel nome smette di
  funzionare:

  ```
  progetto.dep                           la config in uso
  progetto.dep.bak                       l'ultima versione sostituita
  progetto.dep.2026-10-31T09-14-22.bak   una per ogni import
  progetto.dep.2026-10-29T17-03-11.bak
  ```

  `--dry-run` continua a non scrivere nessun backup, perché non sovrascrive
  nulla. Aggiunta la regola `.gitignore` per `linux/debian/.deps/*.bak`: le
  regole `*.dep` / `*.ddep` non coprivano questi nomi.

- **3.5.0** — nuovo **`--checkout`**: aggiorna il codice e si ferma.

  `--init` clona soltanto quando l'albero **manca**: su un checkout esistente
  segnala e non fa nulla. Mancava quindi il modo di portare un albero già
  presente alla punta di `BRANCH` senza pubblicare.

  ```bash
  ./deployer.sh <progetto> --checkout
  ```

  | Comando | Albero assente | Albero già presente |
  |---|---|---|
  | `--init` | clona | **non fa nulla**, lo segnala |
  | `--checkout` | clona | **aggiorna** alla punta di `BRANCH` |

  Fa `fetch` + `reset --hard` passando dallo stesso `git_checkout()` del deploy,
  così il risultato è identico a quello che un deploy avrebbe messo su disco — e
  poi si ferma: niente composer, virtualenv, `POST_INSTALL`, migrazioni o reload
  di nginx.

  Serve a preparare il codice prima di una finestra di manutenzione, a guardare
  cosa sta per essere pubblicato, o a riallineare un albero modificato a mano.
  Per pubblicare quello che ha portato giù: `./deployer.sh <progetto> --no-git`.

  Come `--init`, **non viene registrato nello storico** e **non innesca
  rollback**: non è stato costruito né migrato nulla, quindi non c'è uno stato a
  metà da annullare e `--rollback` non deve considerarlo un bersaglio. Rispetta
  `--dry-run`.

- **3.4.0** — nuovo **`--import-all`**: importa tutte le config che una repository
  espone.

  Una repo può portare **più progetti pubblicabili**, ciascuno con la propria
  `tools/devops` — in radice e dentro i sottoprogetti. Finora andavano importati
  uno per uno, sapendo in anticipo quali esistono.

  ```bash
  ./deployer.sh --import-all /opt/www/<repo>
  ```

  Percorre il checkout, trova **ogni** config sotto una `tools/devops` (o le
  varianti che accetta `--import`) a qualsiasi profondità, e la fonde in `.deps`
  con la stessa regola di `--import`: i **passi** vengono dal progetto, i valori
  che descrivono **questa macchina** (`TARGET_PATH`, `REPO_SSH_KEY`,
  `NGINX_VHOST`…) restano quelli in uso. Durante la scansione salta
  `node_modules`, `.git`, `vendor` e `target`.

  Prende il percorso di un **checkout**, non un nome di progetto.

  **Non pubblica.** Un deploy multiplo automatico lascerebbe uno stato misto al
  primo fallimento — alcuni progetti pubblicati, altri no — e il rollback è
  per-progetto. Le config arrivano, l'operatore decide cosa pubblicare; il
  comando chiude elencando `--list`, `--check` e il `--dry-run` per progetto.

  Due config con lo **stesso nome** nella stessa repo vengono saltate con un
  avviso: importarle entrambe farebbe vincere una in silenzio. Un progetto che
  espone sia `.dep` sia `.ddep` viene invece importato in entrambe le forme — è
  legittimo, e al deploy lo strumento chiederà `--bare`/`--docker`.

  Nel giro: la fusione di `--import` è stata estratta in `merge_one_config()`,
  condivisa dai due comandi, così la regola non può divergere fra loro.

- **3.3.0** — nuovo **[docs/tools-specs.md](docs/tools-specs.md)**: manuale per
  sviluppare `postdeploy` e `testenv`.

  La Parte II della guida dava il **contratto** — le sei regole, i codici
  d'uscita, l'idempotenza — ma non come si scrivono i tool, e soprattutto non
  cosa cambia da uno `STACK` all'altro. Quella parte si ricavava leggendo
  implementazioni esistenti.

  Il documento copre: forma dei tool (un file, nessuna dipendenza, nessun passo
  di build, con la tabella delle invocazioni per linguaggio), i tre **helper da
  scrivere una volta** (`run()` con `inheritIO()`, `capture()`, `main()` con
  l'exit esplicito), i sottocomandi di `postdeploy`, cosa deve controllare
  `testenv`, l'idempotenza del database e una **checklist** finale.

  La parte che mancava davvero è §5, **le specificità per stack**: per ciascuno
  dei sei profili dice cosa fa già il deploy e che quindi **non va rifatto** nel
  tool — `composer install` e i `RUNTIME_DIRS` in `php-laravel`, il **virtualenv**
  in `python-nginx` (dalla 3.2.0) — più le trappole proprie di ognuno. Include la
  modalità docker, dove `STACK` è ignorato, la CWD è quella dell'immagine e
  `VERIFY` non esiste: l'equivalente è `HEALTHCHECK`.

  Collegato da README, guida (Parte II, §5), `AI-facing.md` e CLAUDE.md. Nessuna
  modifica al comportamento dello strumento.

- **3.2.2** — documentazione di `--init`: era descritto in poche righe, e per di
  più fra le *opzioni* invece che fra i comandi.

  **In `--help`** `--init` ha ora una sezione propria, come gli altri comandi, e
  sparisce dall'elenco delle opzioni dove figurava per errore. Documenta ciò che
  prima andava scoperto provando: i **tre esiti** (cartella vuota → clona ed
  elenca cosa manca; già un checkout → lo segnala ed esce `0`; esistente non
  vuota e non git → errore, exit `1`), il fatto che usa `BRANCH` dalla config e
  rispetta `--bare`/`--docker`, e che salta anche il **virtualenv** oltre a
  composer e `POST_INSTALL`.

  **Nella guida** la sezione si articola in «I tre esiti», «Cosa stampa
  all'uscita» — con l'output reale del comando, verificato eseguendolo — e
  «Ordine tipico alla prima pubblicazione», ora corretto: `--dry-run` viene
  *prima* di `--init`, non dopo.

  **README**: `--init` compariva sia fra i comandi sia fra le opzioni; resta solo
  fra i comandi. **INSTALL.md** e **AI-facing.md** aggiungono idempotenza, codici
  d'uscita e il fatto che non viene registrato nello storico.

  Nessuna modifica al comportamento.

- **3.2.1** — avanzamento di versione senza modifiche funzionali: lo strumento si
  comporta esattamente come la 3.2.0. Nessuna azione richiesta sui server, oltre
  al consueto `./deployer.sh --update`.

- **3.2.0** — **supporto nativo al virtualenv Python** nello stack
  `python-nginx`.

  Prima il venv era lasciato interamente a `POST_INSTALL`: ogni progetto Python
  se lo ricreava a mano, con le sue convenzioni e i suoi errori. Ora è un passo
  dello strumento, speculare a `composer install` per i progetti PHP.

  ```bash
  STACK="python-nginx"       # DO_VENV="yes" è il default di questo stack
  # VENV_PATH=".venv"
  # VENV_REQUIREMENTS="requirements.txt"
  ```

  | Parametro | Default | Significato |
  |---|---|---|
  | `DO_VENV` | *(dallo stack)* | `yes` crea il venv e installa i requirements |
  | `VENV_PATH` | `.venv` | Relativo a `TARGET_PATH`, oppure **assoluto** |
  | `VENV_PYTHON` | `python3` | Interprete usato per **creare** il venv |
  | `VENV_REQUIREMENTS` | `requirements.txt` | File installato con pip |
  | `VENV_PIP_FLAGS` | `--upgrade --disable-pip-version-check` | Flag di `pip install` |

  Il venv viene creato solo se manca: un redeploy **riusa** quello esistente e
  reinstalla soltanto i requirements, il che rende rapido anche il rollback.
  `VENV_PYTHON` è verificato dal pre-flight, quindi un `python3-venv` mancante
  è un errore *prima* che il deploy tocchi qualcosa.

  **Il venv non viene attivato** per i passi successivi: un `activate`
  resterebbe appiccicato a ogni comando seguente. L'interprete si richiama per
  percorso, in `POST_INSTALL` come nella unit systemd:

  ```bash
  POST_INSTALL=( "db: .venv/bin/python manage.py migrate --noinput" )
  ```

  > Un `.venv` dentro `TARGET_PATH` sopravvive al `git reset --hard` del deploy
  > **solo perché git-ignored**. Se non lo è, punta `VENV_PATH` fuori dall'albero
  > (es. `/var/lib/progetto/venv`).

  **Nessuna regressione**: `DO_VENV` è `no` per tutti gli altri cinque stack —
  verificato eseguendo un `--dry-run` per ognuno — ed è sovrascrivibile in
  entrambe le direzioni (`DO_VENV="no"` su `python-nginx`, `DO_VENV="yes"` su
  qualunque altro).

- **3.1.1** — avanzamento di versione senza modifiche funzionali: lo strumento si
  comporta esattamente come la 3.1.0. Nessuna azione richiesta sui server, oltre
  al consueto `./deployer.sh --update`.

- **3.1.0** — documentazione degli `STACK`: prima non bastava a sceglierne uno.

  Gli stack erano elencati per nome ma quasi mai spiegati: `--help` non li
  elencava affatto (li si scopriva sbagliando un valore), il README non li
  nominava, e la guida aveva la tabella dei default ma non diceva **quando usare
  quale**.

  **`--help` guadagna una sezione `STACKS`** con la tabella dei default
  (composer, nginx, cartelle scrivibili) e una descrizione per ciascuno: cosa
  assume, cosa crea prima del post-install e perché. Include i due punti che
  costano di più se ignorati — `vendor/` non scrivibile in `php-laravel`, e
  nessuna cartella scrivibile in `python-nginx` perché il `git reset --hard`
  riporterebbe indietro lo stato tenuto nell'albero.

  **La guida** aggiunge «Quale scegliere» (tabella tipo-di-progetto → stack),
  «Cosa fa ciascuno» e «Sovrascrivere i default», chiarendo che uno stack è un
  punto di partenza e non un vincolo, e che vale **solo in modalità bare**.

  **Il README** guadagna la tabella di scelta, che prima mancava del tutto.
  **`AI-facing.md`** aggiunge i criteri per riconoscere lo stack leggendo il
  repository (`composer.json` + `artisan` → `php-laravel`, e così via), che è
  esattamente la deduzione richiesta a un agente nella sezione 1.

  Nessuna modifica al comportamento: i valori documentati sono stati verificati
  eseguendo un deploy `--dry-run` per ognuno dei sei stack e confrontando passi
  e `WRITABLE_DIRS` effettivi con le tabelle.

- **3.0.2** — **fix: `--update` poteva non aggiornare per via della cache CDN.**

  `raw.githubusercontent.com` serve i file attraverso una CDN con
  `Cache-Control: max-age=300`. Per un massimo di cinque minuti dopo un push, un
  nodo edge può restituire ancora il file **precedente**. `--update` leggeva
  quindi la versione vecchia, concludeva di essere già aggiornato e non faceva
  nulla — con un messaggio che sembrava corretto:

  ```
  Current version: 2.5.0
  Fetching: https://raw.githubusercontent.com/.../linux/debian/deployer.sh
  Already at the latest version (2.5.0) — nothing to do.
  ```

  Il download ora chiede esplicitamente una copia fresca (`Cache-Control:
  no-cache`, `Pragma: no-cache`) e aggiunge un parametro `_cb=<timestamp>`
  all'URL, che bypassa anche gli edge che ignorano l'header.

  Nessuna modifica al resto del comportamento. **Le copie installate fino alla
  3.0.1 hanno ancora il download senza cache-busting**: se una di esse dice «già
  aggiornato» pur non essendolo, riprova dopo qualche minuto oppure allinea a
  mano una volta sola —

  ```bash
  cd /opt/deployer
  sudo wget --no-cache -O deployer.sh     https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
  sudo chmod +x deployer.sh && ./deployer.sh --version
  ```

- **3.0.1** — avanzamento di versione senza modifiche funzionali: lo strumento si
  comporta esattamente come la 3.0.0. Nessuna azione richiesta sui server, oltre
  al consueto `./deployer.sh --update`.

- **3.0.0** — **i set `db:` con label diventano opt-in.** Modifica di
  comportamento: da qui un deploy senza flag esegue **solo il set `default`**.

  > **⚠️ Cosa cambia.** Fino alla 2.x un deploy senza `--db:` eseguiva **tutti**
  > i set dichiarati. Ora i set con label girano solo se richiesti per nome.
  >
  > **Interessa solo le config che usano le label** (`db:seed …`,
  > `db:fixtures …`), introdotte nella 2.3.0. Le config con i soli `db:` senza
  > label — cioè tutte quelle precedenti alla 2.3.0 — **non cambiano
  > comportamento**: quei comandi sono il set `default`, che continua a girare.
  >
  > Se un set con label deve girare a ogni deploy, hai due strade:
  >
  > ```bash
  > # 1. togligli la label: entra nel set "default"
  > "db: php artisan db:seed"
  >
  > # 2. oppure chiedilo esplicitamente a ogni invocazione
  > ./deployer.sh progetto --db:default --db:seed
  > ```
  >
  > `./deployer.sh <progetto> --list-db` dice quali set esistono e quale gira
  > senza flag.

  **Perché.** Dare un nome a un set serve a poterlo chiedere; se poi parte
  comunque, il nome non serve a niente. Un seed o un ricaricamento di fixtures
  che riparte a ogni pubblicazione è esattamente il tipo di effetto collaterale
  che il tag `db:` esiste per controllare.

  Il log lo dice a ogni deploy — il riepilogo segnala «DB set 'default' only
  (labelled sets are opt-in)», e ogni comando saltato indica la flag che lo
  eseguirebbe:

  ```
  Post-install: 4 command(s) — DB set 'default' only (labelled sets are opt-in: --db:<label>)
    $ npm ci && npm run build
    $ php artisan migrate --force
    (skip, db set 'seed' is opt-in: pass --db:seed) php artisan db:seed
  ```

  `--list-db` marca ogni set con il suo stato — `(runs without any --db: flag)`
  oppure `(opt-in: --db:<label>)` — e stampa il comando pronto per eseguirli
  tutti.

- **2.5.0** — nuovi `--new` e `--import`: creare una configurazione e portarla in
  uso dal progetto.

  **Nuovo: `--new`**, crea una configurazione da zero. Interattivo per scelta —
  gira una volta per progetto, fatto da una persona, e le domande sono il posto
  giusto per spiegare i default. Chiede nome, modalità, repository, ramo, chiave
  SSH, percorso di destinazione, `STACK` e owner, validando ogni risposta: uno
  `STACK` inesistente o un percorso relativo sono errori immediati, non problemi
  da scoprire al primo deploy.

  Scrive uno scheletro commentato con mode `600`, già compatibile
  (`MIN_DEPLOYER_VERSION` e `CONF_REVISION="1"` valorizzati), e **non sovrascrive
  mai** una config esistente. Le risposte si possono pipare, quindi resta usabile
  in uno script.

  ```bash
  ./deployer.sh --new
  ```

  **Nuovo: `--import`**, porta in uso la config che il progetto versiona col
  codice (`tools/devops/.deps/<progetto>.dep` e le varianti già note allo
  strumento). Non è una copia: è una **fusione**, perché i due file descrivono
  cose diverse.

  | Da dove | Cosa |
  |---|---|
  | dal progetto | `STACK`, `POST_INSTALL`/`POST_UP`, `VERIFY`, `HEALTHCHECK`, `ROLLBACK_CMDS`, `CONF_REVISION` — i passi del deploy |
  | conservato dal server | `TARGET_PATH`, `TARGET_USER`/`GROUP`, `REPO_SSH_KEY`, `NGINX_VHOST`, `SITE_URL` (docker: `PROJECT_ROOT`, `ENV_FILE`, `DOCKER_NETWORK`) |

  Senza questa distinzione ogni import punterebbe il deploy ai percorsi scritti
  nel repository del progetto, cioè quelli di un'altra macchina. La versione
  precedente resta come `.bak` e **la copia nel progetto non viene toccata**: è
  la fonte, versionata col codice. `--dry-run` mostra cosa farebbe senza
  scrivere.

  ```bash
  ./deployer.sh progetto --import
  ```

- **2.4.0** — nuovo `AI-facing.md`, sezione README su come istruire un agente AI,
  esempi d'uso aggiornati.

  **Nuovo: [`AI-facing.md`](AI-facing.md)**, istruzioni per gli **agenti AI**
  che devono rendere un progetto conforme al contratto di `deployer.sh`. Non
  duplica la Parte II della guida: la riformula in modo operativo, con le
  decisioni da prendere leggendo il progetto, i modelli di config da adattare,
  le sei regole del contratto dei tool, i criteri di idempotenza e una
  **checklist verificabile** punto per punto, più la sequenza di comandi con cui
  provare il risultato.

  Dice anche cosa *non* fare: non copiare lo strumento nel progetto se c'è
  un'installazione centralizzata, non inventare parametri, non far scrivere al
  deploy vhost e unit systemd. E dichiara l'ambito: se il compito riguarda la
  produzione, l'agente deve fermarsi.

  Il README guadagna la sezione **«Far adeguare un progetto da un agente AI»**:
  come consegnare il file (il repository è privato, quindi l'agente non può
  scaricarlo da solo) e tre prompt pronti — primo adeguamento, revisione contro
  la checklist, adeguamento parziale. Il prompt principale chiede all'agente di
  **fermarsi dopo l'analisi** e attendere conferma: modalità e `STACK` decidono
  tutto il resto, e correggerli dopo significa rifare il lavoro.

  Aggiornati gli esempi d'uso in README e `INSTALL.md` con i set `db:` e
  `--list-db` introdotti nella 2.3.0.

- **2.3.0** — set `db:` con label, nuovi `--db:<label>` e `--list-db`.

  **Nuovo: i comandi `db:` possono stare in set distinti.** Il tag accetta una
  label dopo i due punti:

  ```bash
  POST_INSTALL=(
    "npm ci && npm run build"                 # nessun tag: gira sempre
    "db: php artisan migrate --force"         # set "default"
    "db:seed php artisan db:seed"             # set "seed"
    "db:fixtures php artisan fixtures:load"   # set "fixtures"
  )
  ```

  Un `db:` senza label appartiene al set **`default`**: le config esistenti non
  vanno toccate e si comportano esattamente come prima.

  **Nuovo: `--db:<label>`** esegue **solo** i set indicati, saltando gli altri, ed
  è ripetibile. I comandi senza tag girano comunque, in ogni combinazione:

  | Comando | Esegue |
  |---|---|
  | `./deployer.sh p` | tutti i set (come prima) |
  | `./deployer.sh p --no-db` | nessun set |
  | `./deployer.sh p --db:seed` | solo `seed` |
  | `./deployer.sh p --db:seed --db:fixtures` | `seed` e `fixtures` |

  Serve a rigirare un singolo passo — «ricarica le fixtures» — senza trascinarsi
  dietro le migrazioni.

  **Nuovo: `--list-db`** elenca i set che una config dichiara, con i comandi di
  ciascuno e gli esempi d'uso, così non serve aprire il file per sapere cosa
  passare a `--db:`.

  Chiedere un set che la config non dichiara produce un **avviso esplicito**: è
  quasi sempre un refuso, e senza l'avviso la run salterebbe ogni comando `db:`
  sembrando riuscita. Non blocca il deploy, che per il resto è valido.

  Il tag va riconosciuto solo in testa all'entry: `php artisan db:seed` resta un
  comando normale, non un tag.

- **2.2.0** — verifica di compatibilità delle configurazioni, revisione della
  config nello storico e avviso di disallineamento con quella versionata nel
  progetto, nuovo `--check`, correzione dell'indirizzo dell'autore.

  **Nuovo: le config possono dichiarare la versione minima dello strumento.**

  ```bash
  MIN_DEPLOYER_VERSION="2.2.0"
  ```

  È **facoltativo**: una config che non lo dichiara è considerata compatibile,
  quindi nessuna configurazione esistente smette di funzionare. Il confronto è
  numerico su `MAJOR.MINOR.PATCH`, quindi `2.10.0` risulta più recente di
  `2.2.0`.

  Il campo viene letto **senza fare `source`** della config: la verifica passa su
  tutti i file di `.deps`, e sourcearli significherebbe eseguire codice root
  arbitrario di progetti che non si stanno pubblicando.

  Tre punti in cui il controllo interviene, con esiti diversi per proposito:

  - **`--update`** esegue la verifica in coda, contro la versione **appena
    installata**: lo strumento va avanti, le config no, e accorgersene al deploy
    successivo è tardi. Esce comunque `0` — l'aggiornamento è riuscito, e far
    sembrare fallito un update andato a buon fine sarebbe fuorviante.
  - **`--check`** (nuovo) esegue la stessa verifica da sola, senza aggiornare, ed
    esce `1` se almeno una config è incompatibile: lì l'esito *è* il risultato
    del comando, quindi è usabile in un provisioning o in un cron.
  - **Un deploy** con una config che richiede una versione più recente **si ferma
    subito** (exit `1`), prima di toccare qualsiasi cosa, invece di fallire a
    metà provisioning.

  **Nuovo: `CONF_REVISION`, la revisione del file di configurazione.** Un campo
  distinto da `MIN_DEPLOYER_VERSION`, perché risponde a un'altra domanda: non
  «questa config funziona con questo script?» ma «con quale versione della config
  è stato fatto quel deploy?».

  ```bash
  CONF_REVISION="3"
  ```

  Viene stampata all'avvio di ogni deploy e registrata nello **storico**, come
  quinto campo:

  ```
  <timestamp> <commit> <branch> <modalità> [rev.<CONF_REVISION>]
  ```

  ```
  $ ./deployer.sh progetto --history
    2026-08-03T14:31:35+0200  4eae066  main  bare  rev.2  — fix login
    2026-08-03T14:31:46+0200  5919fd6  main  bare  rev.3  — aggiorna asset
  ```

  Serve quando un deploy si comporta diversamente dal precedente pur essendo lo
  stesso commit: la differenza è nella config, e ora lo storico lo dice.

  Il campo è **facoltativo e in coda**: gli storici già scritti (quattro campi) e
  le config che non lo dichiarano restano leggibili, e `--rollback` — che legge
  il commit, cioè il secondo campo — funziona su entrambi i formati senza
  migrazioni.

  **Nuovo: avviso di disallineamento con la config versionata nel progetto.**
  Dopo il checkout, se il progetto clonato ha una cartella `tools/`, lo strumento
  cerca la sua copia della config — `tools/devops/.deps/`, `tools/devops/deps/`,
  `tools/.deps/`, `tools/deps/`, con l'estensione della modalità in corso — e
  confronta la sua `CONF_REVISION` con quella della config in uso in `.deps/`.

  Se differiscono avvisa, indicando entrambe le revisioni e il comando `diff`
  pronto da incollare. È **solo un avviso**: il deploy prosegue con la config in
  uso, che è deliberatamente quella che comanda perché contiene percorsi e chiavi
  specifici della macchina. Serve a intercettare la copia sul server rimasta
  indietro rispetto a quella versionata col codice — un disallineamento che
  altrimenti si scopre solo quando un deploy si comporta in modo inatteso.

  **Correzione:** l'indirizzo dell'autore era `p.logacco@sebyone.it`, ora
  `p.logiacco@sebyone.it` — nell'intestazione dello script, in `--help`, nel
  README e nella guida.

- **2.1.1** — documentazione più sintetica e orientata ai comandi. Nessuna
  modifica al comportamento dello strumento.

  Il README passa da 346 a ~180 righe: resta la panoramica, l'ambito, i blocchi
  di comandi per installare / configurare / pubblicare e le tabelle di comandi e
  opzioni. Sparisce quello che era duplicato altrove — installazione dettagliata
  ([INSTALL.md](INSTALL.md)), novità di versione e migrazione dalla 1.x (questo
  file). `INSTALL.md` diventa una sequenza numerata di blocchi shell copiabili,
  con il testo ridotto all'indispensabile. Nella guida sono state asciugate
  l'introduzione e le sezioni `--init`, `--update` e modalità ambigua, senza
  togliere materiale di riferimento.

- **2.1.0** — nuovi `--init` e `--bare`/`--docker`, rename della cartella delle
  configurazioni, riorganizzazione del repository e della documentazione, ambito
  dichiarato.

  **Nuovo: `--bare` / `--docker`, per scegliere la modalità.** Quando esistono
  sia `<progetto>.dep` sia `<progetto>.ddep` la modalità è ambigua, e prima
  vinceva il `.dep` con un semplice avviso su stderr: un deploy poteva quindi
  partire in bare su un progetto che andava pubblicato in docker, e l'unico modo
  per scegliere l'altro era passare il percorso completo della config.

  Ora quel caso **si ferma** (exit `1`) indicando le due flag, e `--bare` /
  `--docker` selezionano esplicitamente l'estensione. Sono mutuamente esclusive,
  valgono per ogni comando (`--init`, `--rollback`, deploy) e, se si passa
  direttamente il percorso della config, devono concordare con la sua estensione.
  Chiedere una modalità la cui config non esiste dà un errore che dice quale
  delle due c'è.

  > **Modifica di comportamento** per i progetti che hanno **entrambe** le
  > config: un comando che prima partiva in bare ora si ferma finché non si
  > aggiunge `--bare` (o `--docker`). I progetti con una sola config non sono
  > toccati: la modalità resta implicita.

  **Nuovo: `--init`, il primo checkout locale.** Clona la repository in
  `TARGET_PATH` (bare) o `PROJECT_ROOT` (docker) **e si ferma lì**: niente
  composer, niente `POST_INSTALL`, niente migrazioni, niente reload di nginx. Un
  deploy clona anche lui quando l'albero manca, ma poi tira dritto fino in fondo,
  e al primo giro spesso non è quello che serve — il vhost, la unit systemd o
  l'`.env` non ci sono ancora. Con `--init` il codice è su disco e ispezionabile,
  e quei file si mettono a posto prima che qualcosa giri.

  **All'uscita dice cosa manca**: avvisa che l'ambiente non è ancora configurato,
  elenca i punti da sistemare — config del progetto (segnalando quali fra
  `POST_INSTALL`/`VERIFY`/`HTTP_CHECK`, o `POST_UP`/`HEALTHCHECK`, sono ancora
  vuoti), vhost e unit systemd in bare, `.env` e compose in docker — e chiude con
  i comandi da **rilanciare** nell'ordine giusto (`--dry-run`, `--no-db`, deploy
  completo).

  È **idempotente** (un checkout già presente viene segnalato ed esce `0`,
  ricordando comunque di verificare la configurazione: è sicuro in un
  provisioning rieseguibile), **non viene registrato nello storico** (non è stato
  pubblicato nulla: `--rollback` non deve considerarlo un bersaglio), rispetta
  `--dry-run`, e fallisce con un errore esplicito se la cartella esiste, non è
  vuota e non è un repository git.

  Nel giro: i messaggi di configurazione mancante in bare (`REPO_SSH_URL`,
  `TARGET_PATH`) e docker (`SERVICE`) passano da `${VAR:?}` — che stampa un
  errore interno di bash — a un `die` con la riga `Fix:`, come il resto dello
  script.

  > **⚠️ Aggiornando da 2.0.0 servono due passaggi manuali, uno per server.** Il
  > numero minore di versione non li segnala da solo: falli entrambi, in
  > quest'ordine, **prima** di aspettarti che un deploy funzioni.
  >
  > ```bash
  > cd /opt/deployer
  >
  > # 1. Lo script si scarica da un percorso nuovo: il --update della 2.0.0
  > #    punta ancora a quello vecchio e fallisce (senza toccare nulla).
  > sudo wget -O deployer.sh \
  >   https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
  > sudo chmod +x deployer.sh && ./deployer.sh --version     # deve dire v2.1.0
  >
  > # 2. Le configurazioni ora si cercano in .deps, non più in conf.
  > sudo mv conf .deps
  > ./deployer.sh --list                                     # deve rielencare i progetti
  > ```
  >
  > Dal 2.1.0 in poi `./deployer.sh --update` funziona di nuovo da solo. Se
  > preferisci non spostare la cartella, tienila dov'è e valorizza
  > `DEPLOYER_CONF_DIR=/opt/deployer/conf`.

  **Configurazioni in `.deps` (era `conf`).** La cartella sta sempre accanto allo
  script, e `DEPLOYER_CONF_DIR` continua a sovrascriverne il percorso. Il punto
  iniziale la rende **nascosta**: un `ls` normale non la mostra, serve `ls -a`.
  Finché le config non vengono spostate, `--list` non elenca nulla e ogni deploy
  fallisce con «config file not found». `--list` resta il comando per vedere i
  progetti configurati, ora dichiarando che legge da `.deps`; `--help` guadagna
  una sezione **CONFIGURATION** con i percorsi effettivi e la nota sulla cartella
  nascosta.

  **Layout del repository.** `deployer.sh` e i template delle configurazioni si
  spostano in **`linux/debian/`**: il percorso dichiara la piattaforma per cui lo
  strumento è costruito e provato, e una porta su un'altra piattaforma può stare
  di fianco invece che al posto di questa. Lo script e la sua cartella di config
  restano accanto, come una volta installati. **Sui server il layout non cambia**
  (`/opt/deployer` con `.deps/` e `.state/` accanto): cambia solo **da dove si
  scarica**, perché gli URL `raw` ora includono `linux/debian/`. Nuovo
  **`DEPLOYER_UPDATE_URL`** come variabile d'ambiente, per puntare `--update` a un
  URL che porta un token quando il repo privato non è raggiungibile altrimenti.

  **Ambito dichiarato: test, stage e locale, non produzione.** Nessun cambiamento
  di comportamento — lo strumento ha sempre pubblicato dalla repository GitHub di
  sviluppo (`fetch` + `reset --hard` su un ramo), portando sull'ambiente lo stato
  corrente del ramo e non un artefatto versionato e riproducibile. Ora lo dicono
  anche `--help`, l'intestazione dello script, il README, `INSTALL.md`, la guida e
  i template, così l'ambito non va dedotto dal codice. La produzione si installa
  **dai pacchetti di rilascio**: una build produce un artefatto versionato,
  quell'artefatto viene testato e approvato, e gli stessi byte vengono installati
  su ogni macchina. È un percorso diverso, che questo strumento non copre.

  **Documentazione riorganizzata.** `DEPLOYER.md` e `ONBOARDING-PROGETTO.md`
  diventano un'unica guida in due parti — *Lo strumento* e *Rendere compatibile un
  progetto* — in [docs/DEPLOYER.md](docs/DEPLOYER.md): erano due documenti che si
  rimandavano a vicenda a ogni sezione, e il confine tra «cosa fa lo strumento» e
  «cosa deve fornire il progetto» cadeva in mezzo alle stesse spiegazioni. Nuovi
  [INSTALL.md](INSTALL.md) (scaricare e installare su Linux, sintetico) e questo
  `CHANGELOG.md`, estratto dalla guida.

- **2.0.0** — **unificazione**: `bare/deploy.sh` (1.10.0) e `docker/ddeploy.sh`
  (1.0.0) diventano un solo `deployer.sh` in root, con **una sola versione**. La
  modalità è scelta dall'estensione della config (`.dep` → bare, `.ddep` →
  docker); config, checkout git, `--no-db`, rollback, storico, `HTTP_CHECK` e
  `--update` sono codice condiviso, e solo i passi specifici del runtime
  divergono. Le cartelle `bare/` e `docker/` sono rimosse; i template stanno in
  `conf/`.

  Nuovo: **rollback**. Il commit in servizio viene registrato prima di ogni
  modifica; se un passo successivo alla sostituzione del codice fallisce, quel
  commit viene ripristinato e rimesso in servizio (`ROLLBACK_CMDS`, o i
  `POST_INSTALL` già riusciti — escluso quello fallito e i `db:`; in docker
  sempre build + up dai sorgenti ripristinati). `--rollback` torna al deploy
  precedente a richiesta, `--history` mostra i deploy registrati
  (`.state/<progetto>.history`, `KEEP_HISTORY`), `--no-rollback` disattiva
  l'automatico. Le migrazioni **non** vengono annullate: va dichiarato in
  `ROLLBACK_CMDS`.

  Nuovo: **`--update`**. Scarica lo script dal repository canonico Sebyone e lo
  sostituisce solo dopo aver validato non-vuoto, shebang bash, `bash -n` e
  versione dichiarata, con backup in `.bak`; una pagina HTML d'errore (repo
  privato senza token) o un download troncato vengono rifiutati senza toccare lo
  script in esecuzione.

  Nuovo: **`HTTP_CHECK`** in entrambe le modalità — verifiche fatte dall'host con
  `curl` e retry, che provano porta pubblicata / reverse proxy / TLS: l'unico
  controllo che un `exec` nel container non può fare. E **`--dry-run`**, che
  stampa i passi senza cambiare nulla.

  Nuovo: **`--help`** completo — descrizione dello strumento, autore, versione,
  licenza, sorgente, tutti i comandi e le opzioni con la loro spiegazione, i passi
  del deploy per modalità, dove vive lo storico, le variabili d'ambiente ed
  esempi. Scrive su stdout ed esce `0` (pipeable), mentre l'uso breve degli
  errori resta su stderr. `--list` elenca i progetti configurati con la loro
  modalità, escludendo i template `example.*`.

  **Docker, incongruenze risolte:** `PROJECT_ROOT` è ora obbligatorio ed
  esplicito — la 1.0.0 lo indovinava come "3 livelli sopra lo script", che con lo
  strumento installato in `/opt/deployer/docker/` risolveva a `/`, rendendo
  incompatibili le due modalità d'installazione documentate; un valore mancante o
  relativo è un errore immediato. `ENV_FILE` può non essere richiesto
  (`ENV_FILE_REQUIRED`); `PROJECT_ROOT` inesistente, compose mancante e `curl`
  assente con `HTTP_CHECK` configurato danno errori azionabili; `git` è
  verificato nel pre-flight; build/up/post-up/healthcheck falliti fanno rollback.

  **Compatibilità:** i `.dep` esistenti funzionano senza modifiche (stack, toggle
  `DO_*`, `POST_INSTALL`, `VERIFY`, `WRITABLE_DIRS`, `RUNTIME_DIRS` invariati) e
  il rollback è attivo di default. I `.ddep` richiedono l'aggiunta di
  `PROJECT_ROOT`. I comandi diventano `./deployer.sh <progetto>` per entrambe le
  modalità.

  > **Migrare da una 1.x installata.** Le cartelle `bare/` e `docker/` non
  > esistono più. Sul server (i percorsi sono quelli attuali, 2.1.x):
  >
  > ```bash
  > cd /opt/deployer
  > sudo wget -O deployer.sh \
  >   https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
  > sudo chmod +x deployer.sh
  > sudo mkdir -p .deps
  > sudo mv bare/conf/*.dep docker/conf/*.ddep .deps/ 2>/dev/null   # sposta le config
  > sudo rm -rf bare docker                                         # via il vecchio
  > ./deployer.sh --list                                            # verifica
  > ```
  >
  > Ogni `.ddep` va completato con `PROJECT_ROOT` (percorso assoluto del
  > checkout), altrimenti il deploy si ferma con un errore esplicito:
  >
  > ```bash
  > PROJECT_ROOT="/opt/www/progetto"
  > ```
  >
  > `./deploy.sh <p>` e `./ddeploy.sh <p>` diventano entrambi
  > `./deployer.sh <p>`.

## Storico 1.x — bare (`deploy.sh`)

- **1.10.0** — nuovo stack **`php-laravel`** per app Laravel su nginx + PHP-FPM:
  come `php-nginx` (composer, permessi, nginx) ma con il layout scrivibile di
  Laravel — `WRITABLE_DIRS="storage bootstrap/cache"` e `RUNTIME_DIRS` che copre
  `storage/framework/{cache,sessions,views}`, `storage/logs` e `bootstrap/cache`
  (git-ignored, quindi creati prima del post-install); `vendor/` volutamente
  **non** scrivibile.
- **1.9.0** — nuovo stack **`python-nginx`** per servizi Python (FastAPI/uvicorn,
  Flask) con unit systemd dietro reverse proxy nginx: nessun composer, nessuna
  cartella scrivibile nel repo per default. Documentata la trappola del
  `git reset --hard` che **ripristina un DB tracciato sopra i dati vivi**, con la
  mitigazione (stato fuori dall'albero + symlink, verificando che il link sia
  davvero un link: `ln -sfn` su una directory esistente crea il link *dentro* ed
  esce `0`).
- **1.8.0** — nuovo stack **`node-spring-nginx`** (SvelteKit adapter-node +
  Spring Boot + microservizi, PostgreSQL, reverse proxy nginx): nessun composer,
  build e restart dei servizi in `POST_INSTALL`, logica di progetto incapsulata in
  un comando Java single-file, connessione DB parametrizzata dai properties del
  backend anziché hardcodata.
- **1.7.1** — docs: vhost nginx + PHP-FPM per `php-nginx` (document root
  `public/`, `location ~ \.php$`, deny dei dotfile), troubleshooting "servito come
  sorgente" / `502 Bad Gateway`.
- **1.7.0** — nuovo passo `VERIFY`: comandi eseguiti come `TARGET_USER` dopo i
  permessi, così il self-test valida l'ambiente come vero utente web (spostato
  fuori da `POST_INSTALL`, che gira come root). `composer install` con
  `COMPOSER_ALLOW_SUPERUSER=1`.
- **1.6.0** — permessi più stretti: `WRITABLE_DIRS` con dir `750` / file `640`
  (solo owner+group), così DB/log/sessioni non sono leggibili da tutti (era
  `755`/`644`).
- **1.5.1** — docs: prerequisiti PHP + Composer (Debian) per `php-nginx`.
- **1.5.0** — fix "unable to open database file" su installazione fresca: i
  `RUNTIME_DIRS` git-ignored (`storage/` e sottocartelle) vengono creati prima del
  post-install, così la migrazione può aprire il DB SQLite.
- **1.4.0** — flag `--no-db` per aggiornamenti di solo codice: salta i
  `POST_INSTALL` marcati `db:`. Parser argomenti che accetta opzioni in qualunque
  posizione.
- **1.3.0** — multi-stack: nuovo parametro `STACK` (`php-nginx`, `static-nginx`,
  `none`) che guida passi e cartelle scrivibili di default. Tutte le cartelle dei
  permessi spostate nella config (`WRITABLE_DIRS` / `WRITABLE_DIRS_EXTRA`, niente
  hardcoded). Migrazioni sostituite dall'array generico `POST_INSTALL`.
- **1.2.0** — passo nginx irrobustito: esecuzione sotto root/`sudo` con i giusti
  privilegi, abort senza reload su config invalida, suggerimenti mirati per errori
  di config e fallimenti del servizio (unit mascherata, servizio giù, assenza di
  systemd → fallback `nginx -s reload`).
- **1.1.0** — pre-flight permessi: da root verifica tutti i prerequisiti
  privilegiati (utenti/gruppi, percorsi scrivibili, chiave SSH, binari richiesti) e
  aborta prima di qualunque modifica; se non root avvisa quali passi richiedono
  `sudo`.
- **1.0.0** — prima release: config parametriche per-progetto `conf/*.dep`;
  clone/update, composer, migrate, permessi, reload nginx, email opzionale.

## Storico 1.x — docker (`ddeploy.sh`)

- **1.0.0** — prima release: deploy Docker parametrico per-progetto via
  `conf/*.ddep`, con la stessa architettura di `bare/deploy.sh`. Pre-flight
  (docker/compose/daemon/env/rete), git pull opzionale, build, up, `POST_UP` via
  `exec` (tag `db:` + `--no-db`), `HEALTHCHECK`, prune opzionale. Flag
  `--no-build` e `--no-git`.

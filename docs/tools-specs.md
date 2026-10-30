# Sviluppare `postdeploy` e `testenv`

> **Sebyone S.r.l.** — <https://sebyone.it> · `deployer.sh` v3.6.2
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.
> Contratto e regole generali: [DEPLOYER.md, Parte II](DEPLOYER.md#parte-ii--rendere-compatibile-un-progetto)

I due tool che ogni progetto fornisce nel **proprio** repository, e che
`deployer.sh` si limita a invocare:

| Tool | Invocato da | Gira come | Risponde a |
|---|---|---|---|
| **`postdeploy`** | `POST_INSTALL` / `POST_UP` | **root** (o nel container) | «costruisci, migra, riavvia» |
| **`testenv`** | `VERIFY` | **`TARGET_USER`** | «l'app funzionerà davvero?» |

Questo documento è il **manuale di implementazione**: forma dei tool, helper da
scrivere una volta, e le specificità di ciascuno `STACK`. Le sei regole del
contratto — exit code, propagazione ai figli, percorsi relativi, primo token su
`PATH`, credenziali, sottocomando diagnostico — stanno nella
[Parte II della guida](DEPLOYER.md#4-il-contratto-che-i-tool-devono-rispettare) e
qui si danno per acquisite.

---

## Indice

1. [Forma dei tool](#1-forma-dei-tool)
2. [Helper da scrivere una volta](#2-helper-da-scrivere-una-volta)
3. [`postdeploy`: sottocomandi](#3-postdeploy-sottocomandi)
4. [`testenv`: cosa controllare](#4-testenv-cosa-controllare)
5. [Specificità per stack](#5-specificità-per-stack)
6. [Il file `.env` e il suo example](#6-il-file-env-e-il-suo-example)
7. [Database: idempotenza](#7-database-idempotenza)
8. [Checklist](#8-checklist)

---

## 1. Forma dei tool

**Un solo file, nessuna dipendenza, nessun passo di build.** Il tool deve
funzionare *prima* che il progetto sia costruito — è lui che lo costruisce. Se
richiede un `pom.xml`, un `npm install` o un virtualenv già pronto, non è
disponibile esattamente quando serve.

| Linguaggio | Invocazione | Requisito |
|---|---|---|
| Java | `java tools/postdeploy/PostDeploy.java <cmd>` | JDK 21+ (esecuzione diretta del sorgente) |
| PHP | `php tools/postdeploy.php <cmd>` | la stessa CLI PHP del progetto |
| Bash | `bash tools/postdeploy.sh <cmd>` | `set -euo pipefail` in testa |
| Python | `.venv/bin/python tools/postdeploy.py <cmd>` | dopo il venv creato dal deploy |

> Il **primo token** deve essere un eseguibile su `PATH`: `java …`, `php …`,
> `bash …`. `./tools/postdeploy.sh` fa abortire il pre-flight. L'unica eccezione
> è l'interprete di un venv richiamato per percorso (`.venv/bin/python`), che
> esiste già quando `POST_INSTALL` gira.

### Costanti in testa

Portare il tool su un altro progetto deve significare cambiare poche righe:

```java
static final String[] SERVICES     = { "progetto-backend", "progetto-frontend" };
static final String   SCHEMA_SQL   = "database/schema-v8.sql";
static final String   SEED_SQL     = "database/seed.sql";
static final String   BACKEND_HEALTH = "http://127.0.0.1:8084/actuator/health";
static final String   PROP_DIR     = System.getProperty("prop.dir", "backend/src/main/resources");
```

### Log attribuibile

Le righe finiscono mescolate nel log del deploy: devono dire da dove vengono.
Normale su stdout, errori su stderr.

```java
static void log(String s) { System.out.println("[postdeploy] " + s); }
static void err(String s) { System.err.println("[postdeploy] ERRORE: " + s); }
```

---

## 2. Helper da scrivere una volta

Tre funzioni che rendono difficile violare il contratto per distrazione.

### `run()` — esegue e propaga il fallimento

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

`inheritIO()` è deliberato: l'output di `npm`/`mvn` deve finire nel log del
deploy, altrimenti quando lo strumento aborta non sai perché. Bufferizzarlo e
stamparlo solo in caso di successo è l'esatto contrario di ciò che serve — e con
un `mvn` verboso rischia il deadlock sulla pipe non drenata.

### `capture()` — quando serve l'output, non lo streaming

Per interrogare lo stato (es. «lo schema esiste?») serve leggere l'output invece
di inoltrarlo. Tieni le due cose separate: `run()` per gli effetti, `capture()`
per le domande.

### `main()` — l'exit code è l'unica cosa che lo strumento guarda

```java
public static void main(String[] args) {
    try {
        // dispatch dei sottocomandi
    } catch (Exception e) {
        err(e.getMessage() == null ? e.toString() : e.getMessage());
        System.exit(1);          // senza questo, exit 0 = "tutto bene"
    }
}
```

In Java serve un `System.exit` **esplicito**: un'eccezione catturata e stampata
non cambia il codice d'uscita. In bash basta `set -euo pipefail`; in PHP,
`exit(1)` nei rami d'errore.

---

## 3. `postdeploy`: sottocomandi

Modello collaudato — adatta i nomi, mantieni la separazione:

| Comando | Fa | Distruttivo |
|---|---|---|
| `build` | build di frontend e backend | no |
| `restart` | riavvia i servizi, **tutti in una sola invocazione** | no |
| `db [--seed]` | applica la baseline **solo se lo schema è assente** | no |
| `seeder` | solo seeding; **rifiuta** di girare se lo schema manca | no |
| `migrate [--seed]` | applica sempre la baseline (DROP + CREATE) | **SÌ** |
| `config` | stampa la connessione risolta, non accede al DB | no |
| `verify` | health-check HTTP con retry | no |
| `help` | uso, e la nota che la CWD deve essere la root | no |

**Riavvia i servizi in un colpo solo** — `systemctl restart a b c`, non tre
chiamate: sequenziali lasciano finestre con metà stack su e metà giù.

**Il comando distruttivo non va nel flusso automatico.** `migrate` esiste per i
rebuild consapevoli, lanciati a mano. Nel flusso ci va `db`, che è guardato. Se
proprio lo metti in config, dagli un set con label così resta opt-in:

```bash
POST_INSTALL=(
  "db: java tools/postdeploy/PostDeploy.java db"            # set "default": sempre
  "db:rebuild java tools/postdeploy/PostDeploy.java migrate" # solo con --db:rebuild
)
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
mangia tutto il budget. Il budget dev'essere **finito**: un retry infinito
appende il deploy invece di abortirlo.

> `HTTP_CHECK` nella config e `verify` nel tool non si escludono: `verify` prova
> i servizi **interni** (`127.0.0.1:8084`), `HTTP_CHECK` prova la catena
> **pubblica** (vhost, TLS, routing). Servono entrambi.

---

## 4. `testenv`: cosa controllare

Gira come `TARGET_USER`, **dopo** i permessi: vede esattamente ciò che vedrà
l'applicazione viva. È il controllo che distingue «il deploy è finito» da «l'app
funziona».

- **Runtime** — versione dell'interprete e le **estensioni** che l'app usa
  davvero.
- **Scrivibilità** — per ogni cartella che l'app scrive, prova a **creare e
  cancellare un file**. Non fidarti di `is_writable()`: con ACL, `noexec` o mount
  read-only i due esiti divergono.
- **Database** — connessione con le credenziali reali, schema alla versione
  attesa.
- **Configurazione** — le variabili obbligatorie ci sono e non sono i placeholder
  del template.
- **Web server** — il socket PHP-FPM atteso esiste ed è attivo: è il controllo
  che intercetta il `502 Bad Gateway` prima dell'utente.
- **Effetti collaterali dietro un flag** — se il tool sa mandare una mail di
  prova, `--no-mail` deve poterla sopprimere. La config usa quel flag: un deploy
  automatico non deve spedire posta a ogni pubblicazione.

Esegui **tutti** i controlli e riporta il totale invece di fermarti al primo: un
solo deploy ti dice tutto quello che manca. Ma esci comunque non-zero.

```php
if ($fail > 0) {
    fwrite(STDERR, "\n$fail controllo/i falliti — l'utente dell'app non soddisfa i requisiti.\n");
    exit(1);                       // aborta il deploy (e innesca il rollback)
}
exit(0);
```

---

## 5. Specificità per stack

Cosa cambia, stack per stack. Il resto del contratto è identico.

### `php-laravel`

Il deploy esegue già `composer install` e crea i `RUNTIME_DIRS`
(`storage/framework/{cache,sessions,views}`, `storage/logs`, `bootstrap/cache`):
**non rifarlo** in `postdeploy`.

```bash
POST_INSTALL=(
  "npm ci && npm run build"
  "db: php artisan migrate --force"
  "php artisan config:cache"
  "php artisan route:cache"
  "php artisan view:cache"
  "php artisan storage:link || true"
)
VERIFY=( "php tools/testenv.php --no-mail" )
ROLLBACK_CMDS=(
  "php artisan migrate:rollback --force --step=1"
  "php artisan config:cache"
)
```

- `migrate --force` è obbligatorio: senza, artisan chiede conferma e il deploy si
  appende.
- Le `*:cache` vanno **dopo** le migrazioni: cachano anche la config del DB.
- `storage:link || true` perché il link può già esistere.
- `testenv` deve provare a scrivere in `storage/` e `bootstrap/cache` **come
  `www-data`**: è lì che si manifesta un permesso sbagliato.

### `php-nginx`

Come sopra, senza artisan. Scrivibili `storage` e `vendor`.

```bash
POST_INSTALL=( "db: php tools/postdeploy.php migrate" )
VERIFY=( "php tools/testenv.php --no-mail" )
```

In `testenv` controlla il **socket PHP-FPM**: il vhost deve puntare a quello
della versione installata.

```php
$sock = '/run/php/php8.4-fpm.sock';
file_exists($sock) ? ok("socket FPM $sock") : bad("socket FPM assente: $sock");
```

### `static-nginx`

Nessun build step nel deploy. Se c'è una build di asset, sta in `POST_INSTALL`:

```bash
POST_INSTALL=( "npm ci && npm run build" )
HTTP_CHECK=( "https://progetto.example.com/ 200" )
```

Spesso **non serve** `postdeploy`: `HTTP_CHECK` basta come verifica.

### `node-spring-nginx`

Lo stack multi-servizio: è qui che `postdeploy` dà il massimo, perché la logica
non sta nella config.

```bash
POST_INSTALL=(
  "java tools/postdeploy/PostDeploy.java build"     # npm ci + build, mvn package
  "java tools/postdeploy/PostDeploy.java restart"   # systemctl restart dei servizi
  "db: java tools/postdeploy/PostDeploy.java db --seed"
)
VERIFY=( "java tools/postdeploy/PostDeploy.java verify" )
HTTP_CHECK=( "http://127.0.0.1:8084/actuator/health" "http://127.0.0.1:3000/ 200" )
```

- **`build`**: `npm ci` (non `npm install`: deve rispettare il lockfile) e
  `mvn -B -DskipTests package`. Gli artefatti (`frontend/build`,
  `*/target/*.jar`) sono letti dall'utente delle unit systemd.
- **`restart`**: tutti i servizi in **una** invocazione.
- **`verify`**: retry sugli health-check interni, con budget asimmetrici — Spring
  Boot è lento, il frontend node no.
- Le unit systemd si predispongono **una volta** sul server: il deploy le
  riavvia, non le scrive.

### `python-nginx`

Dalla 3.2.0 il deploy crea il **virtualenv** e installa i requirements: non
rifarlo in `postdeploy`. L'interprete si richiama **per percorso** — il venv non
viene attivato, e un `activate` resterebbe appiccicato ai comandi seguenti.

```bash
POST_INSTALL=(
  "db: .venv/bin/python manage.py migrate --noinput"
  ".venv/bin/python manage.py collectstatic --noinput"
  "systemctl restart progetto"
)
VERIFY=( ".venv/bin/python tools/testenv.py" )
HTTP_CHECK=( "http://127.0.0.1:8000/health" )
```

> **La trappola di questo stack.** Non c'è nessuna cartella scrivibile per
> default, ed è voluto: il deploy fa `git reset --hard`, quindi lo stato tenuto
> dentro l'albero viene riportato indietro a ogni pubblicazione — e un file
> **tracciato** viene attivamente sovrascritto con la copia committata, senza
> errore. Tieni SQLite, upload e cache **fuori** dall'albero e collegali con un
> symlink, verificando che il link *sia* un link: `ln -sfn` su una directory
> esistente crea il link *dentro* di essa ed esce `0`.
>
> `testenv` è il posto giusto per accorgersene: controlla che il percorso dello
> stato sia un symlink e che punti fuori da `TARGET_PATH`.

### `none`

Nessuna assunzione: ogni passo viene dalla config, e nginx **non** viene
ricaricato. Usalo quando nessun profilo calza, e dichiara tutto esplicitamente —
compreso `DO_VENV="yes"` se il progetto ha un virtualenv.

### Modalità docker (`.ddep`)

`POST_UP` gira **dentro** il container via `docker compose exec -T <SERVICE> sh
-lc`, quindi:

- `STACK` è ignorato: non esiste il concetto di profilo;
- la CWD è la **workdir dell'immagine**, non `PROJECT_ROOT`;
- il tool dev'essere presente **nell'immagine**, non solo nel repo;
- non c'è `VERIFY` (gira come utente dell'host): l'equivalente è `HEALTHCHECK`,
  eseguito nel container.

```bash
POST_UP=(
  "db: php artisan migrate --force"
  "php artisan config:cache"
)
HEALTHCHECK=( "php artisan about" )
HTTP_CHECK=( "http://127.0.0.1:8080/up" )
```

---

## 6. Il file `.env` e il suo example

Se l'app legge la configurazione da un `.env`, il progetto deve versionare un
**`.env.example`** accanto — mai l'`.env` vero, che contiene segreti e va
git-ignored.

L'example non è solo documentazione: `deployer.sh --env-refresh` lo usa per
ricostruire gli `.env` degli ambienti, con la **struttura** dell'example e i
**valori** già in uso. Quindi:

- **tienilo allineato**: una chiave che l'app richiede ma che manca nell'example
  non verrà mai aggiunta agli ambienti;
- **una chiave tolta dall'example viene scartata** dagli `.env` al refresh
  successivo (resta nel backup datato): toglila solo quando l'app davvero non la
  usa più;
- **i commenti dell'example sopravvivono** al refresh, le righe dei vecchi `.env`
  no: è lì che va scritto a cosa serve ogni chiave;
- **i placeholder restano** per le chiavi nuove, quindi lascia un valore di
  default sensato o un segnaposto evidente.

```bash
# Database — l'utente deve avere i permessi di CREATE
DB_HOST=localhost
DB_PASS=                      # da compilare, mai committare un valore vero
NEW_FEATURE_FLAG=off          # default sicuro per un ambiente nuovo
```

`testenv` è il posto per verificare che le variabili obbligatorie ci siano **e
non siano rimaste i placeholder** dell'example: un `.env` appena rigenerato
passa i controlli di esistenza ma non quelli di contenuto.

---

## 7. Database: idempotenza

Il deploy rigira a ogni pubblicazione: tutto ciò che sta in `POST_INSTALL` deve
poter girare N volte senza danni.

### Lo schema: guardia interrogata, non presunta

Distingui «prima installazione» da «redeploy» **interrogando il database**, non
con un file marker:

```java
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

### `ON_ERROR_STOP=1`: l'omissione più costosa

`psql` esce **`0`** anche dopo che singoli statement sono falliti. Senza questo
flag, una migrazione rotta produce un **deploy verde** su uno schema incompleto.

```java
run(null, c.env(), psql(c, "-v", "ON_ERROR_STOP=1", "-f", file));
```

È una riga. È la più importante di questo documento.

### I dati: idempotenti nel SQL

Id espliciti e `ON CONFLICT DO NOTHING` **senza target**, così qualunque
collisione di PK o UNIQUE viene assorbita senza abortire la transazione. Dopo
aver inserito id espliciti, **riallinea le sequenze IDENTITY**, o il primo insert
applicativo esplode.

### Credenziali

Derivale dalla configurazione del progetto, non duplicarle: altrimenti dev,
stage e produzione divergono in silenzio. La password va **nell'ambiente** del
processo figlio, mai come argomento — finirebbe in `ps` e nel log del deploy — e
mascherata nelle diagnostiche.

```java
Map<String,String> env() { return pass == null || pass.isEmpty() ? Map.of() : Map.of("PGPASSWORD", pass); }
// in stampa:  "pass = " + (pass == null || pass.isEmpty() ? "<vuota>" : "***")
```

---

## 8. Checklist

Prima di considerare i tool finiti:

- [ ] Un solo file, nessuna dipendenza, nessun passo di build.
- [ ] Il primo token di ogni entry della config è un eseguibile su `PATH`.
- [ ] `main()` esce **non-zero** su ogni fallimento (`System.exit(1)` esplicito in Java).
- [ ] Ogni processo figlio passa da un helper che solleva su exit ≠ 0.
- [ ] L'output dei figli è ereditato (`inheritIO()`), non bufferizzato.
- [ ] Percorsi **relativi** alla root del progetto; la CWD è garantita.
- [ ] Nessuna credenziale hardcoded; password solo via ambiente.
- [ ] Esiste un sottocomando diagnostico che non tocca nulla (`config`).
- [ ] Se l'app usa un `.env`: esiste un `.env.example` allineato e versionato,
      e l'`.env` vero è git-ignored.
- [ ] `psql` invocato con `-v ON_ERROR_STOP=1`.
- [ ] Lo schema è interrogato, non presunto; il seeding è idempotente.
- [ ] Il comando distruttivo **non** è nel flusso automatico.
- [ ] I servizi si riavviano in una sola invocazione.
- [ ] `verify` ha un budget di retry **finito**, banda 2xx–3xx.
- [ ] `testenv` gira come `TARGET_USER` e prova a **scrivere davvero**.
- [ ] `testenv` ha un flag per sopprimere gli effetti collaterali (`--no-mail`).
- [ ] Nello stack `python-nginx`: lo stato è fuori dall'albero, il symlink è verificato.

Riscontro finale sul server:

```bash
cd /opt/www/<progetto>
java tools/postdeploy/PostDeploy.java config      # non tocca nulla
sudo -u www-data php tools/testenv.php --no-mail  # come l'utente web
/opt/deployer/deployer.sh <progetto> --dry-run
```

---

## Riferimenti

- **[DEPLOYER.md, Parte II](DEPLOYER.md#parte-ii--rendere-compatibile-un-progetto)** — il contratto e la struttura delle cartelle.
- **[DEPLOYER.md, Parte I](DEPLOYER.md#stack--profili-di-deploy-modalità-bare)** — i profili `STACK` e i loro prerequisiti.
- **[AI-facing.md](../AI-facing.md)** — lo stesso contratto per un agente AI.
- **`./deployer.sh --help`** — sempre allineato alla versione installata.

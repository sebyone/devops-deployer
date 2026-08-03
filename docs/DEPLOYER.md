# deployer.sh — riferimento

> **Sebyone S.r.l.** — <https://sebyone.it>
> Parametric deploy tool — bare-metal (nginx/systemd) e Docker Compose
> Version **2.0.0** · Author: Paolo Lo Giacco <p.logacco@sebyone.it>
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.

Un solo script pubblica quanti progetti vuoi, in due modalità. La configurazione
del progetto è un file bash `source`d, e la sua **estensione seleziona la
modalità**:

| Config | `MODE` | Cosa fa |
|---|---|---|
| `conf/<progetto>.dep` | `bare` | clona in `TARGET_PATH`, provisiona sul server, ricarica nginx |
| `conf/<progetto>.ddep` | `docker` | checkout in `PROJECT_ROOT`, build + up con Docker Compose |

> **Copia canonica.** Questo è il repository **devops-deployer**: la sorgente
> dello strumento. Le modifiche si fanno qui; sui server si allineano con
> `./deployer.sh --update`. Attenzione alla versione: una config che dichiara uno
> `STACK` recente richiede uno `deployer.sh` almeno di quella versione,
> altrimenti fallisce con «unknown STACK».

---

## Uso

```bash
./deployer.sh <progetto> [opzioni]
./deployer.sh --update            # aggiorna lo script dal repository Sebyone
./deployer.sh --list              # elenca i progetti configurati e la loro modalità
./deployer.sh --help              # riferimento completo: autore, versione, comandi
```

| Opzione | Modalità | Effetto |
|---|---|---|
| `--no-db` | entrambe | **aggiornamento di solo codice**: salta i comandi marcati `db:` in `POST_INSTALL`/`POST_UP` (migrazioni, seed), lasciando il database intatto |
| `--no-git` | entrambe | pubblica il codice già su disco, senza fetch |
| `--rollback` | entrambe | ripubblica il commit del **deploy precedente** (vedi `--history`) |
| `--no-rollback` | entrambe | in caso di errore lascia l'albero alla versione fallita invece di ripristinarlo |
| `--history` | entrambe | mostra i deploy registrati e il target di `--rollback` |
| `--dry-run` | entrambe | stampa i passi senza cambiare nulla |
| `--no-build` | docker | riavvia i container senza ricostruire l'immagine |
| `--update` | — | aggiorna lo script stesso (vedi sotto) |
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
strumento ripristina il commit che era in produzione e rimette in servizio quel
codice.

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
2026-08-03T14:31:35+0200 4eae066 main bare
2026-08-03T14:31:46+0200 5919fd6 main bare
```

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
(`raw.githubusercontent.com/sebyone/devops-deployer/main/deployer.sh`, con `curl`
o `wget`) e lo sostituisce **solo dopo** averlo validato su una copia temporanea:

1. il file non è vuoto;
2. inizia con uno shebang `bash` — una pagina HTML d'errore (tipica di un repo
   privato senza token) viene rifiutata;
3. `bash -n` non trova errori di sintassi;
4. lo script dichiara una versione;
5. se la versione è identica a quella locale, non fa nulla.

Solo allora fa un backup in `deployer.sh.bak` e sostituisce il file. Un download
troncato o corrotto non arriva mai sullo script in esecuzione. Per tornare
indietro: `mv deployer.sh.bak deployer.sh`.

> **Repo privato.** Se il `raw` non è raggiungibile senza credenziali, l'update
> viene rifiutato al punto 2 e lo strumento resta quello installato. In quel caso
> aggiorna con la deploy key: `git -C /opt/deployer pull`, oppure scarica a mano
> con `wget --header="Authorization: token <TOKEN>"`.

---

## File di configurazione

Ogni progetto ha la sua config in `conf/`, un file bash `source`d
(`KEY=value`, niente spazi attorno a `=`):

```bash
./deployer.sh shareforces      # -> conf/shareforces.dep   (bare)
./deployer.sh altroprogetto    # -> conf/altroprogetto.ddep (docker)
```

Se esistono sia `<nome>.dep` che `<nome>.ddep`, vince il `.dep` con un avviso;
passa il percorso completo per scegliere l'altro.

In questo repository (la copia canonica) `conf/` contiene solo i template
`example.dep` e `example.ddep`: le config dei progetti vivono nei rispettivi
repository, accanto alla loro copia dello strumento.

> **Nuovo progetto?** [ONBOARDING-PROGETTO.md](ONBOARDING-PROGETTO.md) spiega
> cosa deve fornire il progetto per essere pubblicabile: struttura delle cartelle,
> config, e i tool `postdeploy` / `testenv` con il contratto che devono rispettare.

### Parametri comuni

| Chiave | Default | Significato |
|---|---|---|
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
| `DO_COMPOSER` / `DO_PERMISSIONS` / `DO_NGINX` / `DO_EMAIL` | *(dallo stack)* | Interruttori dei passi |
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

`STACK` scegle la classe di progetto e i suoi passi + cartelle scrivibili di
default; i toggle `DO_*` lo sovrascrivono per-progetto.

| STACK | composer | permessi | nginx | `WRITABLE_DIRS` di default |
|---|:--:|:--:|:--:|---|
| `php-nginx` | yes | yes | yes | `storage vendor` |
| `php-laravel` | yes | yes | yes | `storage bootstrap/cache` |
| `static-nginx` | no | yes | yes | *(nessuna)* |
| `node-spring-nginx` | no | yes | yes | *(nessuna)* |
| `python-nginx` | no | yes | yes | *(nessuna)* |
| `none` | no | yes | no | *(nessuna)* |

Aggiungere uno stack è un ramo `case` in `apply_stack_defaults()` — nient'altro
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
**sua unit systemd** dietro nginx come reverse proxy. Niente PHP/composer: il
virtualenv, la unit e il riavvio stanno in `POST_INSTALL`; nginx fa solo reverse
proxy e viene ricaricato.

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

---

## Changelog

- **2.0.0** — **unificazione**: `bare/deploy.sh` (1.10.0) e `docker/ddeploy.sh`
  (1.0.0) diventano un solo `deployer.sh` in root, con **una sola versione**. La
  modalità è scelta dall'estensione della config (`.dep` → bare, `.ddep` →
  docker); config, checkout git, `--no-db`, rollback, storico, `HTTP_CHECK` e
  `--update` sono codice condiviso, e solo i passi specifici del runtime
  divergono. Le cartelle `bare/` e `docker/` sono rimosse; i template stanno in
  `conf/`.

  Nuovo: **rollback**. Il commit in produzione viene registrato prima di ogni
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

### Storico 1.x — bare (`deploy.sh`)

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

### Storico 1.x — docker (`ddeploy.sh`)

- **1.0.0** — prima release: deploy Docker parametrico per-progetto via
  `conf/*.ddep`, con la stessa architettura di `bare/deploy.sh`. Pre-flight
  (docker/compose/daemon/env/rete), git pull opzionale, build, up, `POST_UP` via
  `exec` (tag `db:` + `--no-db`), `HEALTHCHECK`, prune opzionale. Flag
  `--no-build` e `--no-git`.

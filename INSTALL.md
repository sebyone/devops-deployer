# Installazione — Linux

> **Sebyone S.r.l.** — <https://sebyone.it> · `deployer.sh` v3.6.2
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.
> Guida completa: **[docs/DEPLOYER.md](docs/DEPLOYER.md)** · versioni:
> **[CHANGELOG.md](CHANGELOG.md)**

> **⚠️ Solo ambienti di test, stage e locale.** Lo strumento pubblica dalla
> repository di sviluppo (`fetch` + `reset --hard`): porta sull'ambiente lo stato
> corrente del ramo, non un artefatto versionato. La produzione si installa dai
> **pacchetti di rilascio**.

---

## 1. Requisiti

```bash
sudo apt update && sudo apt install -y bash git curl ca-certificates
```

Poi **solo quello che il progetto usa davvero**:

```bash
# modalità bare, con nginx
sudo apt install -y nginx

# stack php-nginx / php-laravel (+ Composer, vedi la guida)
sudo apt install -y php-cli php-fpm php-mbstring php-curl php-xml

# stack node-spring-nginx
sudo apt install -y nodejs npm maven openjdk-21-jdk

# stack python-nginx (il deploy crea il virtualenv: serve python3-venv)
sudo apt install -y python3 python3-venv

# modalità docker
sudo apt install -y docker.io docker-compose-plugin
```

Prerequisiti dettagliati per stack, vhost nginx e unit systemd di riferimento:
[Parte I della guida](docs/DEPLOYER.md#stack--profili-di-deploy-modalità-bare).

---

## 2. Installare lo strumento

```bash
sudo mkdir -p /opt/deployer/.deps
cd /opt/deployer
sudo wget -O deployer.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
sudo chmod +x deployer.sh

./deployer.sh --version    # deployer.sh v3.6.2 — Sebyone S.r.l.
./deployer.sh --list       # nessun progetto configurato: è corretto
```

Lo script e la sua `.deps/` stanno **accanto**: è da lì che vengono risolte
configurazioni e storico (`.state/`). Entrambe iniziano con un punto, quindi
**non compaiono in un `ls` normale**: usa `ls -a`.

> **Repository privato.** Se il `wget` diretto non funziona, usa un token o una
> deploy key:
>
> ```bash
> sudo wget --header="Authorization: token <TOKEN>" -O deployer.sh <raw-url>
> # oppure
> sudo git clone git@github.com:sebyone/devops-deployer.git /opt/deployer
> ```

---

## 3. Configurare un progetto

La via rapida è `--new`, che chiede i dati e scrive uno scheletro commentato
(mode `600`), senza mai sovrascrivere una config esistente:

```bash
cd /opt/deployer
sudo ./deployer.sh --new
```

In alternativa, partendo dai template:

```bash
cd /opt/deployer/.deps

sudo wget -O example.dep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.dep
sudo wget -O example.ddep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.ddep

sudo cp example.dep progetto.dep      # bare    → .dep
# sudo cp example.ddep progetto.ddep  # docker  → .ddep

sudo nano progetto.dep
sudo chmod 600 progetto.dep           # è codice privilegiato: eseguito come root
```

Campi minimi:

- **bare** (`.dep`) — `REPO_SSH_URL`, `TARGET_PATH`, `STACK`
- **docker** (`.ddep`) — `PROJECT_ROOT` (assoluto), `SERVICE`, un `COMPOSE_FILE`
  esistente

---

## 4. Prima pubblicazione

Ogni passo verifica il precedente:

```bash
cd /opt/deployer

./deployer.sh --list                      # lo strumento vede la config?
sudo ./deployer.sh progetto --dry-run     # valida config e pre-flight
sudo ./deployer.sh progetto --init        # clona il codice e si ferma
```

`--init` porta giù il codice e **non esegue nulla**: niente composer, virtualenv,
`POST_INSTALL`, migrazioni o reload di nginx. All'uscita elenca cosa resta da
configurare — segnalando quali array della config sono ancora vuoti — e i comandi
da rilanciare.

È **idempotente**: se la cartella è già un checkout git lo segnala ed esce `0`,
quindi è sicuro in uno script di provisioning rieseguibile. Se invece esiste, non
è vuota e non è un repository git, fallisce (exit `1`) anziché clonarci dentro.
Non viene registrato nello storico: non è stato pubblicato nulla, quindi
`--rollback` non lo considera un bersaglio. Dettagli:
[`--init` nella guida](docs/DEPLOYER.md#--init--primo-checkout-locale).

Predisponi ora vhost nginx, unit systemd o `.env`, poi:

```bash
sudo ./deployer.sh progetto --no-db       # primo deploy, database intatto
sudo ./deployer.sh progetto               # deploy completo
sudo ./deployer.sh progetto --history     # da qui --rollback ha un bersaglio
```

Il `--no-db` separato distingue «il codice non si costruisce / i permessi sono
sbagliati» da «la migrazione fallisce».

I comandi marcati `db:` nella config possono stare in **set** distinti,
eseguibili singolarmente:

```bash
./deployer.sh progetto --list-db          # quali set dichiara la config
sudo ./deployer.sh progetto --db:seed     # esegue solo il set "seed"
sudo ./deployer.sh progetto --db:seed --db:fixtures   # due set
```

> Se esistono sia `progetto.dep` sia `progetto.ddep`, scegli la modalità:
> `sudo ./deployer.sh progetto --bare` oppure `--docker`.

### Manutenzione corrente

```bash
# aggiorna solo il codice, senza build né migrazioni
sudo ./deployer.sh progetto --checkout
sudo ./deployer.sh progetto --no-git      # poi pubblica quello che c'è su disco

# riallinea gli .env quando un .env.example guadagna una chiave
sudo ./deployer.sh progetto --env-refresh

# riporta in uso la config versionata nel progetto
sudo ./deployer.sh progetto --import

# una repo con più progetti: importa tutte le sue config in un colpo
sudo ./deployer.sh --import-all /opt/www/monorepo
```

`--checkout` e `--env-refresh` non pubblicano nulla e non vengono registrati
nello storico. `--import` / `--import-all` conservano i valori che descrivono
questa macchina e salvano un backup datato prima di sovrascrivere.

Cosa deve fornire il progetto (tool `postdeploy` / `testenv`, contratto, esempi):
[Parte II della guida](docs/DEPLOYER.md#parte-ii--rendere-compatibile-un-progetto).
Se il lavoro lo fa un agente AI, passagli **[AI-facing.md](AI-facing.md)**: lo
stesso contratto in forma operativa, con una checklist verificabile.

---

## 5. Aggiornare

```bash
cd /opt/deployer && sudo ./deployer.sh --update
```

Valida il download (non vuoto, shebang bash, `bash -n`, versione dichiarata)
prima di sostituire il file, tenendo un `.bak`. Al termine **verifica che le
config in `.deps` siano compatibili** con la versione appena installata, e le
elenca se non lo sono (l'update resta comunque riuscito, exit `0`).

La stessa verifica, da sola — prima di aggiornare, o in un cron:

```bash
./deployer.sh --check        # exit 1 se almeno una config non è compatibile
```

Una config può dichiarare la versione minima che le serve; se non la dichiara è
considerata compatibile:

```bash
MIN_DEPLOYER_VERSION="2.2.0"
```

Per tornare indietro:

```bash
sudo mv deployer.sh.bak deployer.sh
```

Se dice «già aggiornato» ma la versione non cambia, è quasi sempre la **cache
CDN** di `raw.githubusercontent.com` (5 minuti): dalla 3.0.2 il download la
aggira da solo, prima bastava riprovare dopo qualche minuto.

Con repository privato non raggiungibile:

```bash
sudo DEPLOYER_UPDATE_URL="<raw-url-con-token>" ./deployer.sh --update
```

> **⚠️ Aggiornando da una 2.0.0 installata** servono due passaggi manuali, una
> volta sola per server: la 2.0.0 non sa né dove sta lo script nuovo né dove
> cercare le configurazioni.
>
> ```bash
> cd /opt/deployer
> sudo wget -O deployer.sh \
>   https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
> sudo chmod +x deployer.sh && ./deployer.sh --version   # v3.6.2
> sudo mv conf .deps
> ./deployer.sh --list                                   # rielenca i progetti
> ```
>
> Da qui `--update` funziona di nuovo da solo. In alternativa lascia la cartella
> dov'è e valorizza `DEPLOYER_CONF_DIR=/opt/deployer/conf`.

---

## 6. Disinstallare

```bash
sudo rm -rf /opt/deployer
```

Rimuove script, configurazioni e storico. **Non tocca le applicazioni
pubblicate**: restano nei loro `TARGET_PATH` / `PROJECT_ROOT`.

---

## Percorsi e variabili

| Cosa | Dove | Override |
|---|---|---|
| Script | `/opt/deployer/deployer.sh` | — |
| Configurazioni | `<script-dir>/.deps/` | `DEPLOYER_CONF_DIR` |
| Storico deploy | `<script-dir>/.state/` | `DEPLOYER_STATE_DIR` |
| Sorgente di `--update` | repo Sebyone, `linux/debian/deployer.sh` | `DEPLOYER_UPDATE_URL` |

Lo **storico** (`.state/`) è ciò che dà un bersaglio a `--rollback`: se sposti
l'installazione, portalo con te.

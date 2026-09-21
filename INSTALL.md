# Installazione — Linux

> **Sebyone S.r.l.** — <https://sebyone.it> · `deployer.sh` v2.1.0
> © 2026 Sebyone S.r.l. — proprietary, all rights reserved.

Come mettere lo strumento su un server Linux di **test, stage o locale**.
Riferimento completo: **[docs/DEPLOYER.md](docs/DEPLOYER.md)** · storico
versioni: **[CHANGELOG.md](CHANGELOG.md)**.

> **⚠️ Non installarlo su una macchina di produzione.** `deployer.sh` pubblica
> direttamente dalla repository GitHub di sviluppo (`fetch` + `reset --hard` su
> un ramo): porta sull'ambiente lo stato corrente del ramo, non un artefatto
> versionato. La produzione si installa **dai pacchetti di rilascio** — si
> costruisce un artefatto versionato, si testa e approva quello, e si installano
> gli stessi byte su ogni macchina.

---

## Requisiti

Debian/Ubuntu (o derivate). Lo strumento è bash puro — niente da compilare.

```bash
sudo apt update && sudo apt install -y bash git curl ca-certificates
```

Poi, **solo quello che il tuo progetto usa davvero**:

| Serve se… | Pacchetti |
|---|---|
| modalità **bare** con nginx | `nginx` |
| stack `php-nginx` / `php-laravel` | `php-cli php-fpm` + le estensioni dell'app, e Composer |
| stack `node-spring-nginx` | `nodejs npm maven openjdk-21-jdk` |
| stack `python-nginx` | `python3 python3-venv` |
| modalità **docker** | `docker.io docker-compose-plugin` (o Docker Engine + plugin compose) |
| `HTTP_CHECK` configurati | `curl` |

I prerequisiti per stack, con i comandi esatti e i vhost nginx di riferimento,
sono nella [Parte I della guida](docs/DEPLOYER.md#stack--profili-di-deploy-modalità-bare).

---

## Installazione

Lo script e la sua cartella `.deps/` stanno **accanto**: è da lì che vengono
risolte le configurazioni (`.deps/`) e lo storico dei deploy (`.state/`).

> Entrambe iniziano con un punto, quindi sono **nascoste**: `ls` non le mostra,
> serve `ls -a`.

```bash
sudo mkdir -p /opt/deployer/.deps
cd /opt/deployer
sudo wget -O deployer.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
sudo chmod +x deployer.sh
```

> **Repository privato.** `sebyone/devops-deployer` è privato: il `wget` diretto
> funziona solo se il file è raggiungibile. Con un token:
> `wget --header="Authorization: token <TOKEN>" -O deployer.sh <raw-url>`.
> In alternativa clona con una deploy key:
> `git clone git@github.com:sebyone/devops-deployer.git /opt/deployer`.

> Nel repository lo script sta in `linux/debian/` — il percorso dichiara la
> piattaforma per cui è costruito e provato. **Sul server quel percorso non si
> replica**: `deployer.sh` va in `/opt/deployer`, con `.deps/` accanto.

Verifica:

```bash
./deployer.sh --version    # deployer.sh v2.1.0 — Sebyone S.r.l.
./deployer.sh --list       # (nessun progetto configurato: è corretto)
./deployer.sh --help       # riferimento completo
```

---

## Primo progetto

Scarica i template una volta, poi copiane uno per ogni progetto:

```bash
cd /opt/deployer/.deps
sudo wget -O example.dep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.dep
sudo wget -O example.ddep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.ddep

sudo cp example.dep progetto.dep          # bare  (.dep)
# sudo cp example.ddep progetto.ddep      # docker (.ddep)
sudo nano progetto.dep
sudo chmod 600 progetto.dep               # è codice privilegiato: eseguito come root
```

Campi minimi:

- **bare** (`.dep`) — `REPO_SSH_URL`, `TARGET_PATH`, `STACK`.
- **docker** (`.ddep`) — `PROJECT_ROOT` (assoluto), `SERVICE`, un `COMPOSE_FILE`
  esistente.

Poi, sempre in quest'ordine — ogni passo verifica il precedente:

```bash
cd /opt/deployer
./deployer.sh --list                      # lo strumento vede la config?
sudo ./deployer.sh progetto --dry-run     # valida config e pre-flight, non cambia nulla
sudo ./deployer.sh progetto --no-db       # primo deploy senza toccare il DB
sudo ./deployer.sh progetto               # deploy completo
sudo ./deployer.sh progetto --history     # da qui --rollback ha un bersaglio
```

Il deploy `--no-db` separato conviene sempre: distingue «il codice non si
costruisce / i permessi sono sbagliati» da «la migrazione fallisce».

Cosa deve fornire il progetto (config, vhost, tool `postdeploy` / `testenv`):
[Parte II della guida](docs/DEPLOYER.md#parte-ii--rendere-compatibile-un-progetto).

---

## Aggiornare

```bash
cd /opt/deployer && sudo ./deployer.sh --update
```

Scarica la versione nuova, la valida (non vuota, shebang bash, `bash -n`,
versione dichiarata) e solo allora sostituisce il file, tenendo un
`deployer.sh.bak`. Un download troncato o una pagina d'errore HTML vengono
rifiutati senza toccare lo script in esecuzione. Per tornare indietro:

```bash
sudo mv deployer.sh.bak deployer.sh
```

Se il repository privato non è raggiungibile in `wget`/`curl` semplice, passa un
URL che porta il token:

```bash
sudo DEPLOYER_UPDATE_URL="<raw-url-con-token>" ./deployer.sh --update
```

> **⚠️ Aggiornando da una 2.0.0 installata.** Servono due passaggi manuali, una
> volta sola per server, perché la 2.0.0 non sa né dove sta lo script nuovo né
> dove cercare le configurazioni:
>
> ```bash
> cd /opt/deployer
>
> # 1. --update della 2.0.0 punta al vecchio percorso e fallisce: scarica a mano
> sudo wget -O deployer.sh \
>   https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
> sudo chmod +x deployer.sh && ./deployer.sh --version   # deve dire v2.1.0
>
> # 2. le configurazioni ora si cercano in .deps, non più in conf
> sudo mv conf .deps
> ./deployer.sh --list                                   # deve rielencare i progetti
> ```
>
> Dalla 2.1.0 in poi `--update` funziona di nuovo da solo. Se preferisci non
> spostare la cartella, tienila dov'è e valorizza
> `DEPLOYER_CONF_DIR=/opt/deployer/conf`.

---

## Disinstallare

```bash
sudo rm -rf /opt/deployer
```

Rimuove script, configurazioni e storico dei deploy. **Non tocca le applicazioni
pubblicate**: restano nei loro `TARGET_PATH` / `PROJECT_ROOT`, servite da nginx o
dai container come prima.

---

## Percorsi e variabili

| Cosa | Dove | Override |
|---|---|---|
| Script | `/opt/deployer/deployer.sh` | — |
| Configurazioni | `<script-dir>/.deps/` | `DEPLOYER_CONF_DIR` |
| Storico deploy | `<script-dir>/.state/` | `DEPLOYER_STATE_DIR` |
| Sorgente di `--update` | repository Sebyone, `linux/debian/deployer.sh` | `DEPLOYER_UPDATE_URL` |

Lo **storico** (`.state/`) è ciò che dà un bersaglio a `--rollback`: se sposti
l'installazione, portalo con te.

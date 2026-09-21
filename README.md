# devops-deployer

> **Sebyone S.r.l.** — <https://sebyone.it> · proprietary, © 2026 Sebyone S.r.l.
> Version **2.2.0** · Author: Paolo Lo Giacco <p.logiacco@sebyone.it>

Strumento di deploy parametrico per gli ambienti di **test, stage e locale**: un
solo script bash pubblica molti progetti, prendendo il codice dalla loro
**repository GitHub di sviluppo**. Ogni progetto è un file di configurazione, e
l'estensione decide il runtime:

| Config | Modalità | Runtime |
|---|---|---|
| `.deps/<progetto>.dep` | **bare** | app sul server (nginx + PHP-FPM / systemd) |
| `.deps/<progetto>.ddep` | **docker** | app in container (Docker Compose) |

> ### ⚠️ Non per la produzione
>
> Pubblica con `fetch` + `reset --hard` su un ramo: porta sull'ambiente **lo
> stato corrente del ramo**, non un artefatto versionato e riproducibile. È
> quello che serve per provare in fretta un branch su un ambiente di prova.
>
> **La produzione si installa dai pacchetti di rilascio**: una build produce un
> artefatto versionato, è quello a essere testato e approvato, e sono gli stessi
> byte a finire su ogni macchina.

---

## Installare

```bash
sudo mkdir -p /opt/deployer/.deps
cd /opt/deployer
sudo wget -O deployer.sh \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/deployer.sh
sudo chmod +x deployer.sh
./deployer.sh --version
```

> Nel repository lo script sta in `linux/debian/`: il percorso dichiara la
> piattaforma. **Sul server non si replica** — `deployer.sh` va in
> `/opt/deployer` con `.deps/` accanto. Dettagli, prerequisiti per stack e
> aggiornamento: **[INSTALL.md](INSTALL.md)**.

## Configurare un progetto

```bash
cd /opt/deployer/.deps

# scarica i template una volta sola
sudo wget -O example.dep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.dep
sudo wget -O example.ddep \
  https://raw.githubusercontent.com/sebyone/devops-deployer/main/linux/debian/.deps/example.ddep

sudo cp example.dep progetto.dep      # bare    → .dep
# sudo cp example.ddep progetto.ddep  # docker  → .ddep

sudo nano progetto.dep                # REPO_SSH_URL, TARGET_PATH, STACK, POST_INSTALL…
sudo chmod 600 progetto.dep           # è codice privilegiato: eseguito come root
```

Campi minimi — **bare**: `REPO_SSH_URL`, `TARGET_PATH`, `STACK`. **docker**:
`PROJECT_ROOT` (assoluto), `SERVICE`, un `COMPOSE_FILE` esistente.

> `.deps` inizia con un punto: `ls` non la mostra, serve `ls -a`.

## Pubblicare

```bash
cd /opt/deployer

./deployer.sh --list                      # i progetti configurati
sudo ./deployer.sh progetto --dry-run     # valida config e pre-flight, non cambia nulla
sudo ./deployer.sh progetto --init        # primo checkout: clona e si ferma
# → predisponi vhost nginx / unit systemd / .env
sudo ./deployer.sh progetto --no-db       # primo deploy, database intatto
sudo ./deployer.sh progetto               # deploy completo
```

Se qualcosa va storto:

```bash
sudo ./deployer.sh progetto --history     # i deploy registrati
sudo ./deployer.sh progetto --rollback    # torna al precedente
```

Aggiornare lo strumento — al termine verifica che le config siano ancora
compatibili con la versione appena installata:

```bash
cd /opt/deployer && sudo ./deployer.sh --update
./deployer.sh --check                     # la stessa verifica, da sola
```

Una config può dichiarare due campi facoltativi — la versione minima di
`deployer.sh` che le serve (se manca è considerata compatibile) e la propria
revisione, registrata nello storico:

```bash
MIN_DEPLOYER_VERSION="2.2.0"   # compatibilità con lo script
CONF_REVISION="3"              # revisione di questo file
```

---

## Comandi

| Comando | Effetto |
|---|---|
| `./deployer.sh <progetto>` | Pubblica il progetto |
| `./deployer.sh <progetto> --init` | **Primo checkout**: clona la repo e si ferma |
| `./deployer.sh <progetto> --rollback` | Ripubblica il commit del **deploy precedente** |
| `./deployer.sh <progetto> --history` | Deploy registrati e target di `--rollback` |
| `./deployer.sh --list` | Progetti configurati, con la loro modalità |
| `./deployer.sh --update` | Aggiorna lo script, poi verifica le config |
| `./deployer.sh --check` | Verifica le config contro la versione installata |
| `./deployer.sh --help`, `-h` | Riferimento completo |
| `./deployer.sh --version`, `-v` | Stampa la versione |

## Opzioni

| Opzione | Modalità | Effetto |
|---|---|---|
| `--init` | entrambe | Clona e si ferma, prima che qualcosa venga eseguito. Idempotente. |
| `--bare` / `--docker` | entrambe | Forza `.dep` / `.ddep`: serve se esistono **entrambi** per lo stesso nome |
| `--no-db` | entrambe | Solo codice: salta i comandi marcati `db:` (migrazioni, seed) |
| `--no-git` | entrambe | Pubblica il codice già su disco, senza fetch |
| `--no-rollback` | entrambe | In caso di errore lascia l'albero alla versione fallita |
| `--dry-run` | entrambe | Stampa i passi senza cambiare nulla |
| `--no-build` | docker | Riavvia i container senza ricostruire l'immagine |

Le opzioni si combinano e stanno in qualunque posizione:
`./deployer.sh progetto --no-db --dry-run`.

> Se un progetto ha **sia** `<nome>.dep` **sia** `<nome>.ddep` la modalità è
> ambigua: lo strumento si ferma finché non scegli con `--bare` o `--docker`.

> `--rollback` ripristina **solo il codice**: le migrazioni non si annullano
> rieseguendole, vanno dichiarate in `ROLLBACK_CMDS`. Un secondo `--rollback` va
> un passo più indietro, non torna al commit difettoso.

## Uscita e ambiente

| Codice | Significato |
|---|---|
| `0` | Operazione riuscita |
| `1` | Errore: passo fallito, opzione sconosciuta, config non trovata o ambigua |
| `2` | Invocazione senza progetto (stampa l'uso breve) |

| Variabile | Default | Significato |
|---|---|---|
| `DEPLOYER_CONF_DIR` | `<script-dir>/.deps` | Cartella delle configurazioni |
| `DEPLOYER_STATE_DIR` | `<script-dir>/.state` | Storico dei deploy (serve a `--rollback`) |
| `DEPLOYER_UPDATE_URL` | `…/main/linux/debian/deployer.sh` | Sorgente di `--update`, es. un URL con token |

---

## Strumento vs progetto

Lo strumento è **generico**: non contiene logica di un progetto specifico.

```
devops-deployer/
├── linux/debian/          lo strumento per Debian (la piattaforma è nel percorso)
│   ├── deployer.sh        lo script (unica versione, entrambe le modalità)
│   └── .deps/             le configurazioni (nascosta: serve `ls -a`)
│       ├── example.dep    template bare
│       └── example.ddep   template docker
├── docs/DEPLOYER.md       la guida: lo strumento + onboarding di un progetto
├── INSTALL.md             installazione su Linux
├── CHANGELOG.md           storico delle versioni
└── README.md
```

Ogni **progetto** fornisce, nel proprio repository: la configurazione
(`<progetto>.dep`/`.ddep`), i tool richiamati dalla config (tipicamente
`tools/postdeploy.sh` e `tools/testenv.php`), e i vhost nginx (bare) o
`Dockerfile`/`docker-compose.yml` (docker).

> **Regola pratica**: se un file sa *cos'è* il progetto → sta nel repo del
> progetto. Se è la meccanica del deploy uguale per tutti → sta qui.

---

## Documentazione

- **[INSTALL.md](INSTALL.md)** — installare, configurare, aggiornare, disinstallare.
- **[docs/DEPLOYER.md](docs/DEPLOYER.md)** — la guida in due parti: *lo strumento*
  (parametri, `STACK`, prerequisiti, troubleshooting) e *rendere compatibile un
  progetto* (struttura, tool `postdeploy`/`testenv`, il contratto che devono
  rispettare).
- **[CHANGELOG.md](CHANGELOG.md)** — storico delle versioni e note di migrazione.
- **`./deployer.sh --help`** — sempre allineato alla versione installata.

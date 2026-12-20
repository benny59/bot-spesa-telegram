# Rimettere in piedi l'A51 (o un telefono nuovo)

Cosa c'è sul NAS (`rsync://rsync@100.72.123.32/rsync/spesa/`, rotazione 14 giornaliere + 12 mensili):

| Cartella | Contenuto | Fatta da |
|---|---|---|
| `a51/` | `spesa.db` (copia consistente) e `data/carte` | `scripts/altervista.rb backup`, ogni giorno alle 03:40 |
| `altervista/` | esportazione dei dati di Altervista | `scripts/altervista.rb backup` |
| `a51_config/` | configurazione, script di avvio, certificati, chiavi SSH, crontab, elenco pacchetti, script Magisk, Wi-Fi salvati | `scripts/backup_config.rb`, ogni giorno alle 03:50 |
| `a51_altri_db/` | database di architetti, daze e necrologi (copie consistenti) | `scripts/backup_config.rb` |
| `a51_android/` | fotografia delle impostazioni di Android (risparmio energetico, Doze, VPN sempre attiva, Magisk, app installate) | a mano: `scripts/snapshot_android.sh` (prima: 19/12/2026) |

Il pacchetto `a51_config` **non è cifrato** (scelta del 19/12/2026: il NAS è in LAN). Contiene segreti: `.git-credentials`, `.nas_password`,
chiavi di Let's Encrypt e Cloudflare, chiavi del server SSH, Wi-Fi salvati. Non copiarlo fuori dalla LAN.

## Con lo script (consigliato)
Sul NAS, in `spesa/ripristino/`, ci sono questo file (`LEGGIMI.md`) e `ripristina.sh` (copia di `scripts/ripristina.sh`). Da Termux, dopo aver installato `rsync`:
```
rsync rsync://rsync@100.72.123.32/rsync/spesa/ripristino/ripristina.sh ~/      # chiede la password del NAS
sh ~/ripristina.sh                 # mostra il piano e le copie che userebbe, senza toccare niente
sh ~/ripristina.sh --esegui        # pacchetti, configurazione, repository, database
```
Non sovrascrive i file che esistono già (opzione `--sovrascrivi` per forzare; i database vecchi restano come `*.prima_ripristino_*`).
Restano a mano: rete e router, Tailscale, impostazioni di Android. I passi qui sotto sono quelli che lo script esegue, utili se qualcosa si ferma.

## Cosa NON è nel backup
I repository (`spesa`, `daze`, `architetti`, ...: si riprendono da GitHub), la cache RSS, le foto in cache, i log, le copie `pre_*.db`.

## Passi
1. **Termux e Termux:API, Termux:Boot** dai loro APK (F-Droid/GitHub), poi `pkg update`. Android con Magisk (root).
2. **Pacchetti**: dal file `sistema/pkg.txt` del pacchetto `a51_config` (`pkg install` dei nomi elencati, soprattutto `ruby`, `rsync`, `openssh`,
   `sqlite`, `dnsmasq`, `cronie`, `termux-api`, `git`, `python`). I gem con `bundle install` nella cartella `spesa` (vedi `sistema/gem.txt`).
3. **Scaricare il pacchetto** più recente da `a51_config/` sul NAS con `rsync` (la password del NAS è nel pacchetto stesso, in `.nas_password`;
   la prima volta va ricordata o presa dal gestore di password).
4. **Estrarre nella home**: `tar -xzf a51_config_AAAAMMGG_HHMM.tar.gz -C ~ --exclude=sistema --exclude='ssh_host_*'`.
   Poi `chmod 600 ~/.git-credentials ~/.nas_password ~/.cloudflared/* ~/.ssh/authorized_keys`.
5. **Chiavi del server SSH**: copiare `ssh_host_*` in `$PREFIX/etc/ssh/` (così i computer non vedono un telefono "nuovo"), poi `sshd`.
6. **Repository**: `git clone` di `bot-spesa-telegram` in `~/spesa`, e degli altri progetti (`daze`, `architetti`, ...) nelle loro cartelle.
   Il collegamento simbolico `~/.termux/boot/10-daze-start` non è nel pacchetto: il suo indirizzo è in `sistema/collegamenti.txt`, si ricrea con `ln -s`.
7. **Database**: da `a51/` il file `spesa.db` va in `~/spesa/spesa.db` e `data/carte` in `~/spesa/data/`; da `a51_altri_db/` i database
   `architetti__records.db` → `~/architetti/records.db`, `daze__daze_history.db` → `~/daze/daze_history.db`, `necrologi.db` → `~/necrologi.db`.
   (Il nome ha `__` al posto della cartella.) Fermare prima bot e API.
8. **Crontab**: `crontab sistema/crontab.txt`. Avvio al boot: gli script in `~/.termux/boot/` e, con `su`, quelli di `sistema/magisk_service.d/service.d/`
   in `/data/adb/service.d/` (`chmod 755`, proprietario root).
   **Attenzione:** Magisk esegue *ogni* file eseguibile di `service.d`, anche se rinominato `.disabled` (il 18/12 il `99-adb-tcp.sh.disabled`
   riapriva la porta adb 5555 a ogni riavvio). Per disattivare uno script va spostato fuori dalla cartella (qui: `/data/adb/disattivati/`),
   non rinominato. Dopo un ripristino controllare che `ss -ltn | grep 5555` non trovi nulla.
9. **Rete**: Ethernet con 192.168.8.15 (associare il MAC nuovo sul router), Wi-Fi di emergenza dalle impostazioni di Android
   (il file `sistema/wifi/WifiConfigStore.xml` serve di riferimento: non va rimesso a mano nel sistema). Tailscale con `tailscale up`.
10. **Controlli**: `sh scripts/dns_locale.sh status`, `ruby scripts/altervista.rb stato`, `ruby scripts/batteria.rb stato`,
    la PWA dal telefono (nome pubblico `bennyspesapub`) e dalla rete mobile.

## Impostazioni di Android
Non si ripristinano da file: `a51_android_*.tar.gz` serve da riferimento per rifarle a mano. Le più importanti (stato del 19/12/2026):
- **Risparmio energetico**: `com.termux`, `com.termux.boot`, `com.termux.api` e `com.tailscale.ipn` sono nell'elenco di esclusione di Doze
  (Impostazioni → App → Batteria → Senza restrizioni). Bucket di standby 10 (attivo). Batteria adattiva spenta.
- **Schermo**: timeout 30 s, "schermo sempre acceso in carica" spento. Opzioni sviluppatore e debug USB attivi, debug via rete chiuso.
- **VPN sempre attiva**: Tailscale (`always_on_vpn_app`).
- **Magisk**: nessun modulo (solo `sepolicy.rule`); root concesso a tre uid (shell e due app).
- **Protezione batteria** all'85% (impostata dall'utente il 19/12/2026): non si legge da `settings`; sta nelle impostazioni della batteria di Samsung.
- **App installate** (non di sistema): Termux, Termux:Boot, Termux:API, Tailscale, Magisk, UserLAnd (`tech.ula`) e poco altro; le versioni sono in `pacchetti_permessi.txt`.
Se cambia qualcosa di importante: `su -c "sh ~/spesa/scripts/snapshot_android.sh <cartella>"`, `tar`, e carica con `BackupNas#carica(file, "a51_android")`.

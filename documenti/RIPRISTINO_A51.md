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
Anche `~/alexa_poll/` (sessione Amazon, ambiente Python, stato) e `~/spesa/.alexa_token_ax`: vedi la sezione "Lista della spesa di Alexa".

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
   Dal 21/12/2026 `~/.termux/boot/` contiene solo `05-open-termux-ui`: il collegamento `10-daze-start` e `start_spesa.sh` sono stati tolti
   (vedi "Avvio dei servizi: policy" qui sotto). Se un pacchetto vecchio li contiene, non rimetterli.
7. **Database**: da `a51/` il file `spesa.db` va in `~/spesa/spesa.db` e `data/carte` in `~/spesa/data/`; da `a51_altri_db/` i database
   `architetti__records.db` → `~/architetti/records.db`, `daze__daze_history.db` → `~/daze/daze_history.db`, `necrologi.db` → `~/necrologi.db`.
   (Il nome ha `__` al posto della cartella.) Fermare prima bot e API.
8. **Crontab**: `crontab sistema/crontab.txt`, **e subito dopo** la riga `rm -f` su `cron.reboot` in `$PREFIX/var/service/crond/run`
   (sezione "Avvio dei servizi: policy": senza quella riga le `@reboot` non partono mai). Avvio al boot: la crontab e, con `su`, gli script di `sistema/magisk_service.d/service.d/`
   in `/data/adb/service.d/` (`chmod 755`, proprietario root).
   **Attenzione:** Magisk esegue *ogni* file eseguibile di `service.d`, anche se rinominato `.disabled` (il 18/12 il `99-adb-tcp.sh.disabled`
   riapriva la porta adb 5555 a ogni riavvio). Per disattivare uno script va spostato fuori dalla cartella (qui: `/data/adb/disattivati/`),
   non rinominato. Dopo un ripristino controllare che `ss -ltn | grep 5555` non trovi nulla.
9. **Rete**: Ethernet con 192.168.8.15 (associare il MAC nuovo sul router), Wi-Fi di emergenza dalle impostazioni di Android
   (il file `sistema/wifi/WifiConfigStore.xml` serve di riferimento: non va rimesso a mano nel sistema). Tailscale con `tailscale up`.
10. **Controlli**: `sh scripts/dns_locale.sh status`, `ruby scripts/altervista.rb stato`, `ruby scripts/batteria.rb stato`,
    la PWA dal telefono (nome pubblico `bennyspesapub`) e dalla rete mobile.

## Avvio dei servizi: policy (dal 21/12/2026)
**La crontab è l'unico punto di controllo degli avvii**: ogni servizio parte da una riga `@reboot sleep N && ...` e, come rete di sicurezza,
dal controllo ogni 10 minuti (`check_spesa.sh`, `check_daze.sh`, `check_updater.sh`: sono idempotenti). Non vanno messi script di avvio in `~/.termux/boot/`
(resta solo `05-open-termux-ui`, che apre Termux) né, per i nostri servizi, in `service.d` di Magisk. La crontab ha in testa un commento che lo dichiara.

**Causa del buco di 10 minuti dopo ogni riavvio (trovata il 21/12/2026).** `cronie` esegue le `@reboot` solo se `$PREFIX/var/run/cron.reboot` non esiste, e lo
crea al primo giro; di norma `/var/run` si svuota al boot. In Termux `var/run` è una cartella normale: `cron.reboot` datava 10/09/2025 e non veniva mai
cancellato, quindi **nessuna `@reboot` è partita per mesi** e i servizi tornavano solo col controllo da 10 minuti (dopo il riavvio delle 05:00
l'API restava ferma fino alle 05:10; `health_check` registrava `FAIL http=000`). Il server RSS sulla 8000, avviato solo da `@reboot`, non tornava mai.

**Correzione.** `$PREFIX/var/service/crond/run` cancella il file prima di avviare `crond`:
```sh
#!/data/data/com.termux/files/usr/bin/sh
rm -f /data/data/com.termux/files/usr/var/run/cron.reboot
exec crond -n -P -x sch,proc,pars,load,misc
```
Va rifatta su un telefono nuovo (passo 8). Se `runit` riavvia `crond` a metà giornata, le `@reboot` girano di nuovo: `check_*` non duplicano i processi
e `httpd` sulla 8000 fallisce con "porta occupata" senza danni.

**Verifica.** Riavvio di prova del 21/12/2026 10:16 (con le `@reboot` di daze, energia e necrologi ancora commentate): API (4568/4443) tornata dopo ~2 minuti,
RSS (8000) dopo ~2 minuti, Daze/energia solo col controllo delle 10:20 (prima: 9–10 minuti, la 8000 mai). Subito dopo le tre `@reboot` in pausa
sono state riattivate (togliendo il `#`). Riavvio finale delle 10:56: Daze tornato dopo ~106 s, API dopo ~123 s, RSS dopo ~131 s, tutte dal proprio `@reboot`;
bot, energia, necrologi, DNS di casa e PWA pubblica attivi, porta adb 5555 chiusa. `~/.termux/boot` era invece inaffidabile: parte solo dopo lo sblocco, `10-daze-start`
falliva a ogni boot (`./daze_manager.sh: No such file or directory`, dal 20/12) e `start_spesa.sh` non ha mai avviato il bot.

**Rollback.** Sull'A51: `~/spesa/backup_boot_2026-12-21/` (crontab originale, `crond/run` originale, i due script di boot, `ripristina.sh`).
Copia sul NAS (fuori dalla rotazione automatica, resta finché non si cancella): `rsync://rsync@100.72.123.32/rsync/spesa/rollback_boot/backup_boot_2026-12-21/`.
Per usarla: `rsync -a rsync://rsync@100.72.123.32/rsync/spesa/rollback_boot/backup_boot_2026-12-21 ~/spesa/` (password del NAS), poi `sh ~/spesa/backup_boot_2026-12-21/ripristina.sh`.
Gli script tolti da `~/.termux/boot/` stanno in `~/.termux/boot.disattivati/`: **non rinominarli, spostarli** (Termux:Boot e Magisk eseguono ogni file della cartella).
Il collegamento `10-daze-start` si sposta solo con `su` (contesto SELinux diverso).

## Lista della spesa di Alexa (dal 23/12/2026)
**Cosa fa.** Un poller sull'A51 (`~/alexa_poll/`, codice in `scripts/alexa_lista/`) legge ogni 2 minuti la lista della spesa predefinita di Alexa
(tipo `SHOP`) e importa le voci nuove nel gruppo SPESA (id 17), topic 0 (quello chiamato "Omegna"), con la categoria `Alexa`, a nome dell'ospite **AX**
(id 2100000000). Poi riporta su Alexa quello che cambia da noi, **solo quando lo stato dell'articolo cambia**: comprato → voce completata; cancellato o
passata la scopetta → voce cancellata; comprato tolto → voce riattivata. Quello che si fa a mano su Alexa non viene mai riscritto. Il gruppo SPESA ha le
notifiche delle operazioni spente (`notifiche_operazioni = 0`, scelta del 23/12): le voci di Alexa entrano **senza messaggio** in Telegram.
La destinazione della spesa (gruppo e topic) la sceglie il creatore dalla PWA, menu → "Alexa: lista di destinazione"; sta nella tabella `config` (chiave
`alexa_destinazione`, quindi torna con il backup del database) e il poller la rilegge a ogni giro. Se manca, usa SPESA/Omegna (17/0). Scegliendo un gruppo il
server aggiunge AX anche a quel gruppo.
Stesso meccanismo per la lista Alexa chiamata **"personale"** (creata a voce: "aggiungi ... a lista personale"): le voci entrano nella lista
personale di Marco (gruppo 0, topic 0, categoria Alexa, a suo nome, senza messaggi) con un secondo token, `~/spesa/.alexa_token_marco`.
Lo avvia e lo tiene su `check_spesa.sh` (al boot e ogni 10 minuti). `sh ~/spesa/check_spesa.sh restart-alexa` copia il codice dal repository e riavvia solo il poller (lo fa anche `restart`). Il log è `~/alexa_poll/poll.log`: scrive solo quando c'è
qualcosa di nuovo, più una riga all'ora; dopo 5 errori di fila il poller esce e il controllo di cron lo riavvia.

**Cosa NON è nel backup** (`a51_config` non copia `~/alexa_poll`): l'ambiente Python (`v313`), la **sessione Amazon** (`login_it.json`), lo stato
(`stato.json`, l'abbinamento voce Alexa ↔ articolo) e i file dei token (`~/spesa/.alexa_token_ax`, `.alexa_token_marco`). Il database invece sì: l'ospite AX e l'impronta del
suo token tornano con `spesa.db`, ma il token in chiaro no, quindi se ne emette uno nuovo. Se `stato.json` va perso, le voci Alexa ancora attive
verrebbero reimportate (doppioni): prima di riavviare il poller conviene completarle su Alexa o ripristinare il file.

**Rifarla su un telefono nuovo**, dopo aver ripristinato crontab e repository (`~/spesa`), nell'ordine:
1. `pkg install tur-repo` se manca, poi `pkg install python3.13` (26 MB). Il Python di sistema resta il 3.12: la libreria vuole il 3.13 o superiore.
2. `mkdir -p ~/alexa_poll && cp ~/spesa/scripts/alexa_lista/{poll.py,sync_completa.py,check_alexa.sh,installa.sh} ~/alexa_poll/ && sh ~/alexa_poll/installa.sh`
   crea l'ambiente `v313` con `aioamazondevices==18.4.1` e le dipendenze in Python puro. Due stampelle, entrambe volute: un sostituto di `meteorjson`
   in `site-packages` (altrimenti servirebbe Rust, 590 MB) e un finto `pyexpat` usato solo mentre gira `pip`, perché il `pyexpat` di TUR non carica con
   la libexpat del telefono (per questo `ensurepip` fallisce e il venv nasce senza pip). Non aggiornare `libexpat` da solo: è usata da `git`, `python3.12`
   e `dbus` e farebbe un aggiornamento parziale. Fine dello script: `IMPORT OK senza stub`.
3. **Sessione Amazon**, su un computer con Python 3.13+ e `pip install aioamazondevices==18.4.1`: `python scripts/alexa_lista/login.py login` (email,
   password e codice a 6 cifre dell'app di autenticazione; SMS e passkey non bastano, quindi la verifica in due passaggi dell'account deve avere l'app).
   Poi `scp login_it.json <A51>:alexa_poll/` e `chmod 600`. Controllo: `python login.py leggi` elenca le liste e segna quella che importa.
4. **Token di AX**: `ruby ~/spesa/scripts/alexa_lista/crea_ax.rb` (crea l'ospite AX se manca e scrive `~/spesa/.alexa_token_ax`, chmod 600; si ferma se il file esiste).
   Poi `ruby ~/spesa/scripts/alexa_lista/crea_token_marco.rb` per il token della lista personale (`~/spesa/.alexa_token_marco`); senza, quella lista viene saltata e nel log compare "manca il token".
5. `sh ~/alexa_poll/check_alexa.sh`, poi `tail ~/alexa_poll/poll.log`: deve comparire `avviato: ... voci importate: N`. Prova a voce: "Alexa, aggiungi pane" →
   entro 2 minuti l'articolo `pane` con categoria Alexa e autore AX; cancellarlo in PWA → sparisce dalla lista Alexa entro 2 minuti.

**Se smette di funzionare.** Guardare `poll.log`: `errore ... HTTP 401/403` o `CannotAuthenticate` = sessione Amazon scaduta o invalidata (password cambiata, nuova
verifica di sicurezza): rifare il passo 3 (**una volta sola**: tentativi ripetuti fanno scattare captcha e controlli sull'account). `lista SHOP non trovata`:
cambiata la lista predefinita di Alexa. Nessun avviso Telegram in questi casi (non ancora implementato).

**Cose imparate il 23/12/2026** (servono se la libreria si aggiorna o Amazon cambia qualcosa):
- La pagina di accesso di **amazon.it dà 404** ai parametri di amazon.com: servono `openid.return_to` su amazon.it e `assoc_handle`/`pageId` con suffisso `_it`
  (impostati a mano in `login.py`). Con la sola `pyalexatodo setup` l'accesso si ferma su `/ax/claim` o 404.
- La lista Alexa **non dice chi ha parlato** (`source`/`itemOrigin` vuoti). Il riconoscimento della voce si vede solo nella cronologia vocale
  (Alexa app → Privacy → Rivedi cronologia vocale), non leggibile con questa sessione (403).
- Il tipo `SHOP` è la lista predefinita (la libreria la chiama "Shop"); le altre sono `TODO` e `CUSTOM`. Oltre 100 voci richiederebbero la paginazione (`nextToken`).
- Home Assistant sul Raspberry (32 bit, fermo a 2025.10.3) non può usare l'integrazione Alexa: non c'entra col poller.
- `~/spesa/.alexa_token_ax` e `.alexa_token_marco` stanno nella cartella del repo: è escluso da git solo localmente (`.git/info/exclude`), da rifare dopo un nuovo `git clone`.
- Rollback dell'installazione: fermare il poller, `rm -rf ~/alexa_poll`, `pkg uninstall python3.13`, revocare il token di AX.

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

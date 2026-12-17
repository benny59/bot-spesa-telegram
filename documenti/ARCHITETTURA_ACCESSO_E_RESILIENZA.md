# Bot Spesa — Architettura, accesso da Internet e resilienza

Stato al **17 dicembre 2026**. Riassume come è fatto il sistema oggi, come ci si arriva da fuori casa senza Tailscale,
cosa può guastarsi e come si rimette in piedi. Complementa `FUNZIONI_E_PIATTAFORME.md` (che elenca le funzioni).

Convenzioni: **✔ verificato** il 17/12 con una prova; **(non verificato)** dedotto dal codice o dalle note.
Nessun segreto in questo file: token e password stanno dove indicato, mai qui.

---

## 1. Mappa

```
                         Internet
        ┌────────────────────┼─────────────────────────┐
   Telegram (cloud)    DuckDNS (DNS)           Altervista (PHP, piano gratuito)
        ▲                    │                          ▲
        │ long polling       │ bennyspesapub → IP pubblico        │ HTTPS (ponte e PWA verde)
        │                    ▼                          │
 ┌──────┴──────────────────────────────────────────────┴───────┐
 │ Router 5G Huawei H153-381   LAN 192.168.8.1                  │
 │  SIM Alpsim, APN myinternet.wind → IPv4 pubblico dinamico    │
 │  inoltro TCP 4443 → 192.168.8.15:4443                        │
 │  DNS del profilo: primario 192.168.8.15, secondario 1.1.1.1  │
 └───────────────────────────────┬──────────────────────────────┘
                                 │ Wi-Fi 5 GHz
                    ┌────────────┴─────────────┐
                    │ A51  192.168.8.15 (Termux, root)           │
                    │  bot_spesa.rb   (Telegram)                 │
                    │  api_server.rb  HTTP 4568 · HTTPS 4443     │
                    │  dnsmasq        UDP/TCP 53 (solo LAN)      │
                    │  SQLite spesa.db · cron · acme.sh          │
                    └────────────────────────────────────────────┘
 Tailscale: A51 100.89.134.107 — resta come via alternativa (nome bennyspesa)
 NAS (Tailscale 100.72.123.32): destinazione dei backup rsync
```

## 2. Componenti e indirizzi

| Cosa | Valore |
|---|---|
| Server A51 | Samsung A51 con root, Termux, progetto in `~/spesa`, ramo `development` |
| IP LAN A51 | `192.168.8.15` (associazione IP-MAC nel router) |
| Router | Huawei H153-381, firmware 4.0.0.5, LAN `192.168.8.1`, DHCP `.2–.254`, lease 1 giorno |
| Profilo dati | **PUBBLICO**: APN `myinternet.wind`, IPv4, DNS manuale (primario `192.168.8.15`, secondario `1.1.1.1`). Il vecchio profilo **INTERNET** (`internet.it`) è salvato |
| Inoltro porta | "Server virtuale" `spesa`: TCP 4443 → `192.168.8.15:4443`. Nessun'altra porta |
| Nome Tailscale | `bennyspesa.duckdns.org` → `100.89.134.107` |
| Nome pubblico | `bennyspesapub.duckdns.org` → IP pubblico di casa (aggiornato dal cron) |
| Certificato | Let's Encrypt ECC, copre i due nomi, scade il **2027-03-17**; acme.sh lo rinnova da solo (~metà febbraio) e riavvia l'API. File in `~/spesa/certs/` |
| DuckDNS | 3 nomi su 5; il token è in `~/.acme.sh/account.conf` |
| PWA | `https://bennyspesapub.duckdns.org:4443/app/` (rossa, dall'A51) |
| API HTTP/HTTPS | 4568 (solo LAN/Tailscale, app Android) / 4443 (anche pubblica) |

### Cron e servizi sull'A51
| Cosa | Quando | Dove guardare |
|---|---|---|
| `check_spesa.sh` | periodico (vedi crontab) | `bot_spesa.log`, `api_server.log`, `health_check.log` |
| ↳ riavvia il DNS di casa se fermo | a ogni controllo, solo se esiste `dnsmasq_spesa.conf` | `dnsmasq_spesa.log` |
| `setup_https_duckdns.sh --aggiorna-ip bennyspesapub` | ogni 5 minuti | `duckdns.log` (scrive solo quando l'IP cambia o c'è un errore) |
| acme.sh (rinnovo certificato) | automatico | `~/.acme.sh/acme.sh --list` |
| `wifi_watchdog.sh` | ogni 5 minuti | `wifi_watchdog.log` |
| `rotate_logs.sh` | domenica 03:30 | `rotate_logs.log` |
| Backup A51 e Altervista sul NAS | controllo orario, backup alle 03:40 | `altervista.log` |

## 3. Client e copertura

Colori: **blu** = app Android · **rossa** = PWA servita dall'A51 · **verde** = PWA servita da Altervista.

| Client | Senza Tailscale | Con Tailscale | Note |
|---|---|---|---|
| Telegram | ✔ | ✔ | Indipendente dalla rete di casa: serve solo l'A51 acceso con Internet |
| Blu | ✔ con URL `https://bennyspesapub.duckdns.org:4443` (provato ✔ da Wi-Fi di casa e da 4G) | ✔ | Un solo indirizzo configurabile, nessun ripiego automatico. **Migrazione automatica** (`3117f60`): chi ha l'IP Tailscale o `bennyspesa` passa da solo al nome pubblico se questo risponde con lo stesso token. Parla solo con l'A51; i gruppi su Altervista passano dal ponte, con funzioni ridotte |
| Rossa | ✔ | ✔ | Ogni indirizzo è un'app diversa: `bennyspesa` e `bennyspesapub` si installano e si collegano separatamente (nessuna migrazione automatica possibile: dati per origine). Sul nome vecchio un **banner** invita a passare al nuovo (`227fc0d`) |
| Verde | ✔, solo gruppi Altervista | idem | L'API dell'A51 non invia intestazioni CORS (non verificato a fondo): dalla verde non si leggono i gruppi A51 |

**Collegamento di un nuovo dispositivo:** `/pwa` al bot in privato manda il link al nome pubblico con un PIN di 10 minuti
(`/collegaapp` dà solo il PIN). Il PIN lo genera il bot, quindi serve Telegram.

## 4. Come funziona l'accesso da fuori

1. **Il router era dietro CGNAT** (IP WAN `10.x`): nessuna porta apribile. Con l'APN `myinternet.wind` l'offerta
   Alpsim assegna un **IPv4 pubblico dinamico** ✔. Cambia a ogni riconnessione dei dati e, in ogni caso, ogni 24 ore:
   oggi è cambiato quattro volte.
2. **Inoltro della 4443** verso l'A51 ✔ (prova da rete mobile con certificato valido).
3. **DuckDNS** segue l'IP: il cron lo aggiorna ogni 5 minuti ✔ (il record ha seguito un cambio in meno di 5 minuti).
   Nella finestra tra il cambio e l'aggiornamento il nome pubblico non risponde.
4. **Due nomi per un solo certificato**: `bennyspesa` (IP Tailscale, per chi ha Tailscale) e `bennyspesapub`
   (IP pubblico). `PwaLink.base` sceglie il secondo nome del certificato.
5. **Dal Wi-Fi di casa il nome pubblico non si apriva**: il router non rimanda il traffico verso il proprio IP pubblico
   (nessun NAT loopback) ✔. Soluzione: **DNS di casa sull'A51** (`dnsmasq`) che risponde `192.168.8.15` al nome pubblico
   e gira tutto il resto a `1.1.1.1`/`8.8.8.8`. Il router lo usa come primario del profilo, con `1.1.1.1` di ripiego.
   Provato dal PC di casa: nome pubblico → `192.168.8.15`, certificato valido, PWA 200 ✔.
   **Attenzione:** il router *non* interroga sempre il primario: resta sull'ultimo DNS che ha risposto. Se l'A51 manca
   anche una sola risposta, passa a `1.1.1.1` e ci resta (osservato il 17/12 nel pomeriggio: il nome pubblico tornò
   all'IP pubblico dal Wi-Fi). Una volta che l'A51 è di nuovo stabile il router torna da solo al primario in circa 3-4 minuti ✔.
   Il DNS di casa è quindi affidabile solo quanto il collegamento Wi-Fi dell'A51.

### Il router Huawei H153-381: cosa si può e non si può fare ✔
| Tentativo | Esito |
|---|---|
| Accesso da terminale | Nessuno: aperte solo 53, 80, 443 (no SSH/Telnet) |
| NAT loopback | Non esiste né nel firewall né in DHCP |
| DNS distribuito dal DHCP | La pagina DHCP lo nasconde (`dhcpsdns_display = 0`); sbloccando i campi dal browser il router risponde OK ma **non salva**: il firmware lo ignora |
| DNS manuale nella pagina Ethernet | Vale solo per l'ingresso Ethernet, **ignorato con la SIM** |
| **DNS manuale nel profilo APN** | **Funziona**: è l'unico modo, e quello usato |

La pagina DHCP usa Vue; le variabili sono in `data`, non in `setupState`. Il pannello va chiuso con **Esci** dopo l'uso.

## 5. Altervista

Ruolo: server per chi non ha Tailscale e, via **ponte**, per i gruppi "esterni" (oggi "Ferragosto 2026"): l'A51 instrada là le
richieste di bot, app blu e PWA rossa. Limiti: nessun bot, nessun cron (scopetta "pigra"), uscite PHP bloccate (niente import
da link lato server), piano gratuito con limiti di traffico, funzioni ridotte (foto, PDF, catalogo, storico).

**Si può mettere in pausa?** Non del tutto, finché:
- il gruppo "Ferragosto 2026" vive lì (serve riportarlo sull'A51: percorso di ritorno dei dati non verificato);
- c'è chi non usa Telegram (il PIN per l'A51 lo dà il bot);
- Altervista è il piano B quando l'A51 è giù (solo i suoi gruppi, senza bot).

Proposta: **congelare** (niente nuovi gruppi), tenerla come copia e ripiego, riesaminare dopo due settimane di dati stabili.
Da fare per usare la PWA rossa con Altervista: aggiungere `https://bennyspesapub.duckdns.org:4443` agli `ORIGINI_AMMESSE`
di Altervista (oggi, secondo le note, c'è solo il nome Tailscale).

## 6. Colli di bottiglia e punti unici di guasto

| Punto | Rischio | Mitigazione | Residuo |
|---|---|---|---|
| Corrente / router 5G | Ferma tutto | — | Alto: solo il telefono ha batteria |
| SIM e IP pubblico | Finestra fino a ~5 min a ogni cambio | Cron DuckDNS; nome Tailscale | Medio |
| A51 | Android, Wi-Fi dopo il reboot delle 05:00 (segnale debole), memoria | `wifi_watchdog`, `check_spesa`, log ruotati | Medio |
| SQLite condiviso (bot + API) | Scritture contemporanee | Finora nessun problema | Basso |
| DuckDNS | Servizio gratuito di terzi; serve anche al rinnovo del certificato | — | Medio |
| **Wi-Fi dell'A51** | Il 17/12 sulla rete a **2,4 GHz** (`H153-381_A3EC`, canale 8, RSSI -57) perdeva il 50–80% dei pacchetti verso la LAN (il router 0%) ✔. Sulla rete **`H153-381_A3EC_5GHz`**: 0 su 60 ✔. Causa del passaggio del router a `1.1.1.1` | A51 sulla rete `_5GHz`; dimenticare `H153-381_A3EC` sul telefono; ogni rete ha un MAC diverso, quindi l'associazione IP-MAC del router va tenuta sul MAC della rete in uso (5 GHz: `86:F4:A1:CE:6C:22`). Se il 5 GHz non regge: cavo Ethernet con adattatore USB-C PD | Medio |
| DNS di casa (dnsmasq) | Se cade o l'A51 perde una risposta, il router passa a `1.1.1.1` e ci resta: il nome pubblico non si apre dal Wi-Fi | `ensure` a ogni controllo | Medio (dipende dal Wi-Fi) |
| Telegram | 502/429, errori SSL di rete | `TelegramAscolto`: riprova con attesa da 5 a 60 s, rispetta `retry_after`, riparte dall'ultimo aggiornamento | Basso |
| Certificato | Scadenza 2027-03-17 | Rinnovo automatico | Basso |

## 7. Sicurezza
- Esposta una sola porta (4443). L'HTTP 4568 e l'amministrazione del router non sono raggiungibili da fuori
  (da verificare da rete mobile: che il router non risponda ai DNS sull'IP pubblico).
- `/collega` (senza token) ha un limite ai PIN sbagliati: 5 per indirizzo e 30 in totale ogni 10 minuti, in memoria
  (`models/collega_limite.rb`).
- **Rischio principale**: un solo `api_token` per tutti. Chi lo ottiene può agire come qualunque utente, compreso il creatore,
  perché lo `user_id` lo manda il client. `/me` risponde senza autenticazione con nome e iniziali di qualunque `user_id`.
  Rimedio: token per utente, o almeno una rotazione periodica.
- Il `SessionID` del pannello del router è comparso in chiaro durante i test: chiudere la sessione con **Esci**.

## 8. Backup e disaster recovery
- Copie di A51 e Altervista sul NAS (rsync): controllo orario e backup alle 03:40, confermato il 14/12.
- **Ripristino completo mai provato (non verificato).** Servono: repo, DB dal NAS, token del bot (nel DB), `.secrets`,
  configurazione acme (token DuckDNS), crontab (backup in `~/.cache/crontab/`), `~/.nas_password`.
- Ridondanza realistica: **copia a freddo** sul Raspberry (`192.168.8.3`) con ripristino documentato e prova periodica;
  poi si riporta il record DuckDNS. Una copia "calda" non è fattibile: Telegram accetta un solo lettore alla volta (409).
- Se l'A51 è giù: Telegram e gruppi A51 fermi; restano i gruppi Altervista dalla PWA verde.

## 9. Procedure (sull'A51, un comando per volta)

| Sintomo | Controllo | Rimedio |
|---|---|---|
| Nome pubblico non risponde | `dig +short bennyspesapub.duckdns.org` contro l'IP pubblico visto da `curl https://api.ipify.org` | Se diversi: aspettare il cron (≤5 min) o `tail ~/spesa/duckdns.log`; token in `account.conf` |
| Nome pubblico non si apre da casa | `sh scripts/dns_locale.sh status` | `sh scripts/dns_locale.sh ensure`; se il DNS è giù il router usa `1.1.1.1` |
| Il router risponde ma l'A51 no | Il telefono è sul Wi-Fi? | Accendere lo schermo, spegnere e riaccendere il Wi-Fi |
| Bot muto | `tail ~/spesa/bot_spesa.log` | `sh ~/spesa/check_spesa.sh restart` |
| Solo l'API non risponde | `api_server.log` | `sh ~/spesa/check_spesa.sh restart-api` |
| Certificato | `~/.acme.sh/acme.sh --list` | Reinstallazione: `acme.sh --install-cert --ecc -d bennyspesa.duckdns.org --key-file ~/spesa/certs/key.pem --fullchain-file ~/spesa/certs/fullchain.pem --reloadcmd "sh ~/spesa/check_spesa.sh restart-api"` |
| PWA: «Altervista non raggiungibile (Invalid base URL). Indirizzo: /» | Menu → Server: il campo dell'indirizzo di Altervista contiene `/` (svuotato per incollare l'invito) | Dalla versione `ceba30a` si ripara da solo; prima: scrivere `https://benny59.altervista.org/spesa/` nel campo |
| Altervista: «Non raggiungibile (Failed to fetch)» dalla PWA rossa | Preflight: `curl -i -X OPTIONS 'https://benny59.altervista.org/spesa/rest.php?_r=/ping' -H 'Origin: <indirizzo della PWA>' -H 'Access-Control-Request-Method: GET'` deve rispondere con `access-control-allow-origin` | Nome nuovo = aggiungerlo a `ORIGINI_AMMESSE` in `config.local.php` e ricaricare solo quel file in `includes/` (`curl --netrc -T … ftp://ftp.benny59.altervista.org/spesa/includes/config.local.php`) |
| Dopo un reboot dell'A51 nessun servizio parte (porte 53, 4443, 4568 chiuse, ma il ping risponde) | `ps aux \| grep -E "ruby\|puma\|dnsmasq"` | Aprire l'app Termux (e sbloccare lo schermo): i servizi partono e il router torna sul DNS dell'A51 in ~30 s. Da capire perché `termux_boot` non parte da solo |
| Da casa il banner "Server non raggiungibile" con Tailscale acceso | `dig +short bennyspesapub.duckdns.org`: se dà l'IP pubblico il router è passato a `1.1.1.1` | Il nome pubblico non passa da Tailscale. Causa osservata il 17/12: Wi-Fi dell'A51 degradato (-75 dBm, latenza 4–290 ms, Rx 6 Mbps). Si risolve da sé quando il Wi-Fi è stabile; il rimedio vero è il cavo Ethernet |
| Dopo un reboot del router | Il Wi-Fi può non riagganciarsi (Android chiede conferma): impostare riconnessione automatica | Lo IP pubblico cambia: attendere il cron |

**Tornare indietro** (ognuno è indipendente): DNS di casa → profilo PUBBLICO del router, togliere "DNS manuale" (o
riselezionare INTERNET come predefinito) ·  `sh scripts/dns_locale.sh stop` · inoltro 4443 → disattivarlo nel "Server virtuale".

Ricordare: il DNS di casa non deve essere l'unico DNS (il secondario `1.1.1.1` resta); non toccare la 4568.

## 10. Decisioni e alternative scartate

| Idea | Esito |
|---|---|
| Lambda su AWS | Possibile, ma il progetto condivide un SQLite su disco: servirebbe S3 o DynamoDB. Scartata |
| VM su AWS/Lightsail | Funzionerebbe senza riscrivere, ma l'A51 è gratis. Scartata (resta come piano B a pagamento) |
| Porta aperta senza IP pubblico | Impossibile (CGNAT) → risolto con l'APN |
| Cloudflare Tunnel, ngrok | Non servono con l'IP pubblico |
| Surfshark | È una VPN in uscita, niente port forwarding; e Android ammette una sola VPN |
| Altro DNS sul Raspberry | Un elemento in più: scelto l'A51, che serve comunque |
| DHCP sull'A51 | Se cade, la casa perde la rete: escluso |

## 11. Aperto / da fare
1. Sull'A51: `git pull` del commit `f8f4b6f` (il controllo riavvia il DNS da solo).
2. Provare dal **telefono** sul Wi-Fi di casa, con "DNS privato" su Automatico.
3. Aggiornare `README_RUN.md`: dice ancora di usare Tailscale o i dati mobili da casa.
4. ~~CORS/`ORIGINI_AMMESSE` di Altervista per il nome pubblico~~ — fatto il 17/12: aggiunto `https://bennyspesapub.duckdns.org:4443` in `config.local.php` (repo `spesa-light`, fuori da git) e caricato il solo file via FTP; provato dalla PWA rossa con l'accesso del creatore.
5. Token per utente (deciso: per ora resta unico), e prova di ripristino su un'altra macchina.
6. Valutare cosa fare di Altervista dopo due settimane.
7. ~~Rilascio dell'APK con la migrazione~~ — fatto il 18/12: **1.1.45 (codice 52)**, release firmata, `apk/releases/BotSpesa-v1.1.45.apk` (fuori da git). Installata con `-r` su un telefono con firma di produzione (SM-S911B): dati intatti, migrazione e widget verificati. Resta da **distribuire a mano** l'APK agli altri utenti; chi ha una versione vecchia deve cambiare l'indirizzo a mano (Configurazione rete) oppure aggiornare.
8. Rendere affidabile l'avvio dei servizi dopo un reboot dell'A51 (oggi serve aprire Termux) e monitorare il segnale Wi-Fi (-75 dBm il 17/12 sera); se si ripete, cavo Ethernet con ricarica passante.
9. La "Chiave del creatore" del login della PWA è quella di Altervista (non dell'A51): per l'A51 basta `/pwa` o `/collegaapp` dal Telegram del Creatore.

## 12. Cronologia del 17/12/2026 (ramo `development`)
`0ea8493` limite PIN su `/collega` · `cd3fdd2` nome pubblico in `setup_https_duckdns.sh` · `18a727f` ascolto Telegram che
riprova · `0c397c9` `/pwa` sul nome pubblico · `521589d` `scripts/dns_locale.sh` · `f8f4b6f` riavvio automatico del DNS · `3117f60` app blu: migrazione automatica al nome pubblico (release 1.1.45 in `7d7405d`) · `227fc0d` banner nella PWA rossa vecchia.

**18/12/2026:** `ceba30a` PWA: l'indirizzo di Altervista vuoto o non valido (`/`) si ripara da solo e non si salva più (service worker v21) · `666b7df` `README_RUN.md` con il DNS di casa.

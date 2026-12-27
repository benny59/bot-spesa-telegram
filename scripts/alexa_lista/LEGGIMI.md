# Lista della spesa di Alexa -> topic Omegna (categoria Alexa)

Sull'A51 in `~/alexa_poll/` (non in `~/spesa`): `poll.py` ogni 120 s legge la lista della spesa di Alexa e importa le voci nuove con `POST /lista`, a nome dell'ospite **AX** (id 2100000000),
con `avviso: "Alexa ha inserito <nome>"` (testo al posto del messaggio standard; l'API deve avere il campo `avviso`).
Poi riporta su Alexa i cambiamenti fatti da noi, solo quando lo stato dell'articolo cambia: comprato -> voce completata; cancellato
(o passata la scopetta) -> voce cancellata; comprato tolto -> voce riattivata. Quello che si fa a mano su Alexa non viene riscritto. `check_alexa.sh` lo avvia se non gira: è chiamato da `check_spesa.sh` (`check_spesa.sh restart-alexa` aggiorna il codice e riavvia il poller)
(`@reboot sleep 45` e ogni 10 minuti). Gruppo, topic, utente e categoria sono costanti in `poll.py`.

- **Python 3.13** (pacchetto TUR `python3.13`) in `~/alexa_poll/v313`, con `aioamazondevices==18.4.1` e dipendenze in Python puro.
  Servono due stampelle: un `meteorjson.py` di 10 righe in `site-packages` (sostituto di `meteorjson`, che richiederebbe Rust) e, solo
  per far girare `pip`, un finto `pyexpat` in `~/alexa_poll/stub` (il `pyexpat` di TUR non carica con la libexpat del telefono).
- **Sessione Amazon** in `~/alexa_poll/login_it.json` (chmod 600): si ottiene una volta con l'accesso interattivo (password + codice
  dell'app di autenticazione; la verifica in due passaggi dell'account Amazon deve essere attiva). Per amazon.it la pagina di accesso
  vuole `return_to` su amazon.it e `assoc_handle` con suffisso `_it`. Il poller rinnova i token da solo e riscrive il file.
- **Token** dell'API: `~/spesa/.alexa_token_ax` (token personale id 10 dell'ospite AX; il vecchio id 9, a nome di Marco, si può revocare).
- **Stato**: `~/alexa_poll/stato.json`, per ogni voce Alexa importata l'id dell'articolo nostro e l'ultimo stato riportato (`sync`).
- **Rollback**: `~/alexa_poll/rollback/` (pacchetti di prima, crontab di prima). Disinstallare: fermare il poller,
  `rm -rf ~/alexa_poll`, `pkg uninstall python3.13`, revocare il token 9.

## File di questa cartella
`poll.py` e `check_alexa.sh` (stanno in `~/alexa_poll/` sull'A51), `installa.sh` (ambiente Python 3.13), `login.py` (sessione Amazon, da lanciare
su un computer), `crea_ax.rb` (ospite AX e token). Procedura completa di ripristino e note: `documenti/RIPRISTINO_A51.md`, sezione "Lista della spesa di Alexa".

`crea_token_marco.rb`: token a nome di Marco per la lista Alexa "personale" -> sua lista personale (poll.py, voce `personale` in `LISTE`).

## Sincronizzazione completa (prova)
`sync_completa.py` porta su Alexa tutte le voci attive della lista scelta dal creatore (menu della PWA), non solo quelle nate da Alexa.
Comprate, cancellate o spostate da noi vengono tolte da Alexa; se tornano attive vengono rimesse. Da Alexa a noi: voce tolta
(assente in due letture) -> articolo cancellato, annullabile; voce spuntata -> articolo comprato (autore AX). La lista "personale"
resta come prima. Va copiato in `~/alexa_poll/` insieme a `poll.py`.

- Accendere: `echo on > ~/alexa_poll/sync_completa` (vale dal giro dopo).
- Rollback dei dati: `echo rollback > ~/alexa_poll/sync_completa` (toglie da Alexa le voci esportate, poi spegne).
- Anteprima senza scrivere su Alexa: `DRY=1 COMPLETA=1 v313/bin/python -u poll.py`.
- Test: `python3 test/alexa_sync_completa_test.py`.

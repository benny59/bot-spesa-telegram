"""Poller sull'A51: liste di Alexa <-> nostre liste, categoria Alexa.
  - lista della spesa (SHOP) <-> gruppo SPESA, topic 0 (Omegna), autore AX, con messaggio al gruppo
  - lista "personale" <-> lista personale di Marco (gruppo 0), a suo nome, senza messaggi
  (altre liste: aggiungere una voce a LISTE)

Python 3.13 nel venv ~/alexa_poll/v313 (aioamazondevices; niente pyalexatodo né pydantic).

Alexa -> noi: ogni voce ATTIVA nuova diventa un articolo ("nome & Alexa") con POST /lista su 127.0.0.1:4568,
  a nome dell'ospite AX, con il messaggio al gruppo "Alexa ha inserito <nome>".
Noi -> Alexa: per le voci importate guarda l'articolo nostro (database in sola lettura) e, SOLO quando il suo stato
  cambia, lo riporta su Alexa: comprato -> voce completata; cancellato (o passata la scopetta) -> voce cancellata;
  comprato tolto -> voce di nuovo attiva. Quello che fai a mano su Alexa non viene mai riscritto.

Stato in ~/alexa_poll/stato.json: {"<id voce Alexa>": {"nostro": id articolo, "nome", "quando", "lista": sigla (assente = SHOP), "sync": ACTIVE|COMPLETE|DELETED}}

Variabili: INTERVALLO (s, default 120), MAX_MIN (durata massima, default 0 = senza limite), DRY=1 (nessuna scrittura).
Avvio: da crontab, tramite check_alexa.sh (@reboot e ogni 10 minuti).
"""
import asyncio, json, os, sqlite3, tempfile, time, urllib.request
from datetime import datetime
from pathlib import Path

from aiohttp import ClientSession
from yarl import URL
from aioamazondevices.api import AmazonEchoApi
from aioamazondevices.structures import AmazonSaveDataConfig

import sync_completa

CASA = Path.home() / "alexa_poll"
LOGIN = CASA / "login_it.json"
STATO = CASA / "stato.json"
DB = Path.home() / "spesa" / "spesa.db"
CATEGORIA = "Alexa"
INTERRUTTORE = CASA / "sync_completa"  # "on" = sincronizzazione completa della lista scelta; "rollback" = annulla
# Le liste Alexa che importiamo. "sigla" finisce nello stato (le voci senza sigla sono della spesa).
LISTE = [
    {"sigla": "SHOP", "descrizione": "spesa -> gruppo e topic scelti dal creatore (di partenza SPESA/Omegna), autore AX",
     "cerca": lambda l: l.get("listType") == "SHOP",  # lista della spesa predefinita (la libreria la chiama "Shop")
     "gruppo": 17, "topic": 0, "user": 2100000000, "token": Path.home() / "spesa" / ".alexa_token_ax",
     "avviso": True, "autori": (2100000000, 238095683)},  # AX, e Marco (le prime due voci della prova)
    {"sigla": "personale", "descrizione": "personale -> lista personale di Marco",
     "cerca": lambda l: (l.get("listName") or "").strip().lower() == "personale",
     "gruppo": 0, "topic": 0, "user": 238095683, "token": Path.home() / "spesa" / ".alexa_token_marco",
     "avviso": False, "autori": (238095683,)},
]
API = "http://127.0.0.1:4568/lista"
BASE = "https://www.amazon.it/alexashoppinglists/api/v2"
INTERVALLO = int(os.environ.get("INTERVALLO", "120"))
MAX_MIN = int(os.environ.get("MAX_MIN", "0"))
DRY = os.environ.get("DRY") == "1"
BATTITO = 3600  # secondi: una riga di "sto girando" all'ora, per non riempire il log


def log(msg):
    print(f"{datetime.now():%H:%M:%S} {msg}", flush=True)


def carica_stato():
    if not STATO.exists():
        return {}
    dati = json.loads(STATO.read_text())
    if isinstance(dati, list):  # formato di prima: solo gli id
        return {i: {"nostro": None, "nome": "", "quando": ""} for i in dati}
    return dati


def salva_stato(stato):
    if DRY:
        return
    STATO.write_text(json.dumps(stato, ensure_ascii=False, indent=1))
    STATO.chmod(0o600)


def destinazione_spesa():
    """(gruppo, topic) scelti dal creatore nel menu della PWA (config 'alexa_destinazione'); se manca, quelli di cfg."""
    try:
        con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=5)
        try:
            riga = con.execute("SELECT value FROM config WHERE key = 'alexa_destinazione'").fetchone()
        finally:
            con.close()
        scelta = json.loads(riga[0]) if riga else {}
        return int(scelta["gruppo_id"]), int(scelta["topic_id"])
    except Exception:  # noqa: BLE001 - nessuna scelta o database momentaneamente occupato: resta com'è
        return None


def modo_completa():
    """'on', 'rollback' o '' (spenta). COMPLETA=1 la accende per una prova (tipicamente con DRY=1)."""
    if os.environ.get("COMPLETA") == "1":
        return "on"
    return INTERRUTTORE.read_text().strip() if INTERRUTTORE.exists() else ""


def inserisci(cfg, nome):
    dati = {"gruppo_id": cfg["gruppo"], "topic_id": cfg["topic"], "user_id": cfg["user"],
            "nome": f"{nome} & {CATEGORIA}", "split_items": False}
    if cfg["avviso"]:
        dati["avviso"] = f"Alexa ha inserito {nome}"
    req = urllib.request.Request(API, data=json.dumps(dati).encode(), method="POST", headers={
        "Authorization": f"Bearer {cfg['token'].read_text().strip()}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def modifica(cfg, azione, id_articolo):
    """Riporta da noi quello che è stato fatto su Alexa: "cancella" (annullabile) o "comprato"."""
    intestazioni = {"Authorization": f"Bearer {cfg['token'].read_text().strip()}", "Content-Type": "application/json"}
    if azione == "cancella":
        req = urllib.request.Request(f"{API}/{id_articolo}?gruppo_id={cfg['gruppo']}&user_id={cfg['user']}",
                                     method="DELETE", headers=intestazioni)
    else:
        dati = {"gruppo_id": cfg["gruppo"], "user_id": cfg["user"], "comprato": True}
        req = urllib.request.Request(f"{API}/{id_articolo}/toggle", data=json.dumps(dati).encode(),
                                     method="PATCH", headers=intestazioni)
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status == 200
    except urllib.error.HTTPError as e:
        log(f"  {azione} articolo {id_articolo} non riuscito: [{e.code}] {e.read().decode()[:120]}")
        return False


def stato_nostro(id_articolo):
    """ACTIVE / COMPLETE / DELETED secondo il nostro database (aperto in sola lettura)."""
    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=5)
    try:
        riga = con.execute("SELECT comprato, deleted FROM items WHERE id = ?", (id_articolo,)).fetchone()
    finally:
        con.close()
    if riga is None or riga[1]:
        return "DELETED"
    return "COMPLETE" if (riga[0] or "").strip() else "ACTIVE"


def trova_nostro(cfg, nome):
    """Articolo già importato in una prova precedente (stato senza id articolo): per nome."""
    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=5)
    try:
        segnaposto = ",".join("?" * len(cfg["autori"]))
        riga = con.execute(
            f"SELECT id FROM items WHERE gruppo_id = ? AND topic_id = ? AND creato_da IN ({segnaposto}) "
            "AND lower(nome) = lower(?) ORDER BY id DESC LIMIT 1",
            (cfg["gruppo"], cfg["topic"], *cfg["autori"], f"{nome} & {CATEGORIA}")).fetchone()
    finally:
        con.close()
    return riga[0] if riga else None


async def alexa(api, metodo, percorso, corpo=None):
    _, resp = await api._http_wrapper.session_request(
        method=metodo, url=URL(f"{BASE}{percorso}"), input_data=corpo if corpo is not None else {}, json_data=True)
    if resp.status != 200:
        raise RuntimeError(f"HTTP {resp.status} su {metodo} {percorso.split('?')[0].split('/')[-1] or 'lista'}")
    try:
        return await resp.json()
    except Exception:  # noqa: BLE001 - alcune risposte di modifica non hanno corpo JSON
        return {}


async def sincronizza(api, cfg, id_lista, tutte, stato):
    """Noi -> Alexa. 'tutte' sono le voci Alexa di ogni stato, con la versione corrente."""
    per_id = {v["itemId"]: v for v in tutte}
    cambiato = False
    for id_alexa, voce in stato.items():
        if voce.get("lista", "SHOP") != cfg["sigla"]:
            continue
        if voce.get("sync") == "DELETED":
            continue
        if voce.get("nostro") is None:
            nome = (per_id.get(id_alexa) or {}).get("itemName") or voce.get("nome") or ""
            voce["nostro"] = trova_nostro(cfg, nome.strip()) if nome else None
            cambiato = cambiato or voce["nostro"] is not None
            if voce["nostro"] is None:
                continue
        voluto = stato_nostro(voce["nostro"])
        if voluto == voce.get("sync", "ACTIVE"):
            continue
        su_alexa = per_id.get(id_alexa)
        if not su_alexa:  # cancellata a mano su Alexa: non c'è più nulla da riportare
            voce["sync"] = "DELETED"
            cambiato = True
            continue
        nome = su_alexa.get("itemName", "")
        azione = {"COMPLETE": "completo", "ACTIVE": "riattivo", "DELETED": "cancello"}[voluto]
        if DRY:
            log(f"  [DRY] {azione} su Alexa '{nome}'")
            continue
        percorso = f"/lists/{id_lista}/items/{id_alexa}?version={su_alexa['version']}"
        if voluto == "DELETED":
            await alexa(api, "DELETE", percorso)
        else:
            await alexa(api, "PUT", percorso, {"itemAttributesToUpdate": [{"type": "itemStatus", "value": voluto}],
                                               "itemAttributesToRemove": []})
        log(f"  {azione} su Alexa '{nome}' (articolo nostro {voce['nostro']})")
        voce["sync"] = voluto
        cambiato = True
    if cambiato:
        salva_stato(stato)


def salva_sessione(api, ultimo):
    dati = dict(api._session_state_data.login_stored_data)
    dati["_email"] = ultimo.get("_email", "")
    testo = json.dumps(dati, default=lambda b: b.decode("latin1") if isinstance(b, bytes) else str(b))
    if testo != ultimo.get("_testo"):
        LOGIN.write_text(testo)
        LOGIN.chmod(0o600)
        ultimo["_testo"] = testo
        log("sessione Amazon aggiornata su disco")


async def main():
    stato = carica_stato()
    dati = json.loads(LOGIN.read_text())
    ultimo = {"_email": dati.pop("_email", ""), "_testo": LOGIN.read_text()}
    inizio, errori, ultimo_battito = time.time(), 0, 0.0
    async with ClientSession() as s:
        api = AmazonEchoApi(s, ultimo["_email"], "", save_data=AmazonSaveDataConfig(path=tempfile.mkdtemp()),
                            login_data=dati)
        await api.login.login_mode_stored_data()
        salva_sessione(api, ultimo)
        log(f"avviato: ogni {INTERVALLO}s, max {MAX_MIN or '∞'} min, liste: "
            f"{'; '.join(c['descrizione'] for c in LISTE)}, "
            f"{'SOLO LETTURA (DRY)' if DRY else 'scrive'}; voci importate: {len(stato)}")
        while not MAX_MIN or time.time() - inizio < MAX_MIN * 60:
            try:
                elenco = (await alexa(api, "POST", "/lists/fetch")).get("listInfoList", [])
                modo = modo_completa()
                for cfg in LISTE:
                    dest = destinazione_spesa() if cfg["sigla"] == "SHOP" else None
                    if dest and dest != (cfg["gruppo"], cfg["topic"]):
                        log(f"destinazione della spesa cambiata: gruppo {cfg['gruppo']} topic {cfg['topic']} -> gruppo {dest[0]} topic {dest[1]}")
                        cfg["gruppo"], cfg["topic"] = dest
                    lista = next((l for l in elenco if cfg["cerca"](l)), None)
                    if not lista:
                        if time.time() - cfg.get("_avvisata", 0) > BATTITO:
                            log(f"lista {cfg['sigla']} non trovata su Alexa")
                            cfg["_avvisata"] = time.time()
                        continue
                    if not DRY and not cfg["token"].exists():
                        log(f"lista {cfg['sigla']}: manca il token {cfg['token'].name}, la salto")
                        continue
                    risposta = await alexa(api, "POST", f"/lists/{lista['listId']}/items/fetch?limit=100")
                    tutte = risposta.get("itemInfoList", [])
                    # completa solo per la lista scelta dal creatore, e solo se la scelta si è letta in questo giro
                    completa = modo == "on" and dest is not None
                    if completa:
                        sync_completa.aggancia(DB, cfg, tutte, stato, log, DRY)
                    voci = [v for v in tutte if v.get("itemStatus") == "ACTIVE"]
                    nuove = [v for v in voci if v["itemId"] not in stato]
                    if nuove or time.time() - cfg.get("_battito", 0) > BATTITO:
                        log(f"poll {cfg['sigla']}: {len(voci)} da fare, {len(nuove)} nuove")
                        cfg["_battito"] = time.time()
                    for v in nuove:
                        nome = (v.get("itemName") or "").strip()
                        if not nome:
                            continue
                        if DRY:
                            log(f"  [DRY] importerei in {cfg['sigla']}: {nome}")
                            continue
                        codice, esito = inserisci(cfg, nome)
                        log(f"  importata '{nome}' ({cfg['sigla']}) -> [{codice}] {esito[:120]}")
                        if codice == 201:
                            ids = json.loads(esito).get("item_ids") or [None]
                            stato[v["itemId"]] = {"nostro": ids[0], "nome": nome, "sync": "ACTIVE", "lista": cfg["sigla"],
                                                  "quando": f"{datetime.now():%Y-%m-%d %H:%M:%S}"}
                            salva_stato(stato)
                    chiama = lambda metodo, percorso, corpo=None: alexa(api, metodo, percorso, corpo)
                    if completa:
                        noi = lambda azione, id_articolo: modifica(cfg, azione, id_articolo)
                        await sync_completa.sincronizza(chiama, noi, DB, cfg, lista["listId"], risposta, stato,
                                                        salva_stato, log, DRY)
                    elif modo == "rollback" and cfg["sigla"] == "SHOP" and not DRY:
                        await sync_completa.annulla(chiama, cfg, lista["listId"], risposta, stato, salva_stato, log)
                        INTERRUTTORE.unlink()
                        log("rollback completato: sincronizzazione completa spenta")
                    else:
                        await sincronizza(api, cfg, lista["listId"], tutte, stato)
                salva_sessione(api, ultimo)
                errori = 0
            except Exception as e:  # noqa: BLE001
                errori += 1
                log(f"errore {errori}: {type(e).__name__}: {str(e)[:140]}")
                if errori >= 5:
                    log("5 errori di fila: mi fermo (il controllo di cron lo riavvia)")
                    return
            if DRY:
                return
            await asyncio.sleep(INTERVALLO)
        log("durata massima raggiunta: fine")


asyncio.run(main())

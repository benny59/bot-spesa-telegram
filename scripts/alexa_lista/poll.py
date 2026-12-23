"""Poller sull'A51: lista della spesa di Alexa <-> gruppo SPESA, topic 0 (Omegna), categoria Alexa, autore AX.

Python 3.13 nel venv ~/alexa_poll/v313 (aioamazondevices; niente pyalexatodo né pydantic).

Alexa -> noi: ogni voce ATTIVA nuova diventa un articolo ("nome & Alexa") con POST /lista su 127.0.0.1:4568,
  a nome dell'ospite AX, con il messaggio al gruppo "Alexa ha inserito <nome>".
Noi -> Alexa: per le voci importate guarda l'articolo nostro (database in sola lettura) e, SOLO quando il suo stato
  cambia, lo riporta su Alexa: comprato -> voce completata; cancellato (o passata la scopetta) -> voce cancellata;
  comprato tolto -> voce di nuovo attiva. Quello che fai a mano su Alexa non viene mai riscritto.

Stato in ~/alexa_poll/stato.json: {"<id voce Alexa>": {"nostro": id articolo, "nome", "quando", "sync": ACTIVE|COMPLETE|DELETED}}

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

CASA = Path.home() / "alexa_poll"
LOGIN = CASA / "login_it.json"
STATO = CASA / "stato.json"
DB = Path.home() / "spesa" / "spesa.db"
TOKEN = Path.home() / "spesa" / ".alexa_token_ax"
TIPO_LISTA = "SHOP"  # lista della spesa predefinita di Alexa (la libreria la chiama "Shop")
GRUPPO_ID, TOPIC_ID, CATEGORIA = 17, 0, "Alexa"  # gruppo SPESA, topic 0 = Omegna
USER_ID = 2100000000  # ospite "AX"
AUTORI_ARTICOLI = (2100000000, 238095683)  # AX, e Marco (le prime due voci importate nella prova)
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
    STATO.write_text(json.dumps(stato, ensure_ascii=False, indent=1))
    STATO.chmod(0o600)


def inserisci(nome):
    corpo = json.dumps({"gruppo_id": GRUPPO_ID, "topic_id": TOPIC_ID, "user_id": USER_ID,
                        "nome": f"{nome} & {CATEGORIA}", "split_items": False,
                        "avviso": f"Alexa ha inserito {nome}"}).encode()
    req = urllib.request.Request(API, data=corpo, method="POST", headers={
        "Authorization": f"Bearer {TOKEN.read_text().strip()}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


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


def trova_nostro(nome):
    """Articolo già importato in una prova precedente (stato senza id articolo): per nome."""
    con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=5)
    try:
        segnaposto = ",".join("?" * len(AUTORI_ARTICOLI))
        riga = con.execute(
            f"SELECT id FROM items WHERE gruppo_id = ? AND topic_id = ? AND creato_da IN ({segnaposto}) "
            "AND lower(nome) = lower(?) ORDER BY id DESC LIMIT 1",
            (GRUPPO_ID, TOPIC_ID, *AUTORI_ARTICOLI, f"{nome} & {CATEGORIA}")).fetchone()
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


async def sincronizza(api, id_lista, tutte, stato):
    """Noi -> Alexa. 'tutte' sono le voci Alexa di ogni stato, con la versione corrente."""
    per_id = {v["itemId"]: v for v in tutte}
    cambiato = False
    for id_alexa, voce in stato.items():
        if voce.get("sync") == "DELETED":
            continue
        if voce.get("nostro") is None:
            nome = (per_id.get(id_alexa) or {}).get("itemName") or voce.get("nome") or ""
            voce["nostro"] = trova_nostro(nome.strip()) if nome else None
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
        log(f"avviato: ogni {INTERVALLO}s, max {MAX_MIN or '∞'} min, lista {TIPO_LISTA}, autore AX, "
            f"{'SOLO LETTURA (DRY)' if DRY else 'scrive'}; voci importate: {len(stato)}")
        while not MAX_MIN or time.time() - inizio < MAX_MIN * 60:
            try:
                elenco = (await alexa(api, "POST", "/lists/fetch")).get("listInfoList", [])
                lista = next((l for l in elenco if l.get("listType") == TIPO_LISTA), None)
                if not lista:
                    log(f"lista {TIPO_LISTA} non trovata")
                else:
                    risposta = await alexa(api, "POST", f"/lists/{lista['listId']}/items/fetch?limit=100")
                    tutte = risposta.get("itemInfoList", [])
                    voci = [v for v in tutte if v.get("itemStatus") == "ACTIVE"]
                    nuove = [v for v in voci if v["itemId"] not in stato]
                    if nuove or time.time() - ultimo_battito > BATTITO:
                        log(f"poll: {len(voci)} da fare, {len(nuove)} nuove")
                        ultimo_battito = time.time()
                    for v in nuove:
                        nome = (v.get("itemName") or "").strip()
                        if not nome:
                            continue
                        if DRY:
                            log(f"  [DRY] importerei: {nome}")
                            continue
                        codice, esito = inserisci(nome)
                        log(f"  importata '{nome}' -> [{codice}] {esito[:120]}")
                        if codice == 201:
                            ids = json.loads(esito).get("item_ids") or [None]
                            stato[v["itemId"]] = {"nostro": ids[0], "nome": nome, "sync": "ACTIVE",
                                                  "quando": f"{datetime.now():%Y-%m-%d %H:%M:%S}"}
                            salva_stato(stato)
                    await sincronizza(api, lista["listId"], tutte, stato)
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

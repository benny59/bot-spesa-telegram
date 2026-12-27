"""Sincronizzazione completa (prova): la lista scelta dal creatore <-> lista della spesa di Alexa.

Alexa elenca solo le voci attive: comprata, cancellata o spostata da noi -> tolta da Alexa; tornata attiva -> rimessa.
Da Alexa a noi: voce tolta -> articolo cancellato (annullabile); voce spuntata -> articolo comprato.

Interruttore: il file ~/alexa_poll/sync_completa ("on" = attiva, "rollback" = toglie da Alexa le voci esportate).

Stato (stessa struttura di poll.py) con in più:
  sync: ACTIVE, RIMOSSA (non più su Alexa: si rimette se l'articolo torna attivo),
        ERRORE (aggiunta non ritrovata: non si riprova)
  origine: "nostra" per le voci esportate; nostro_nome: l'ultimo nome nostro visto; mancata: assente in una lettura
"""
import sqlite3
from datetime import datetime

LIMITE = 100  # voci per lettura (una sola pagina)


def nome_per_alexa(nome):
    """'pane & Forno' -> 'pane': la categoria resta da noi."""
    return (nome or "").split("&", 1)[0].strip() or (nome or "").strip()


def attivi(db, gruppo, topic):
    """{id: nome} degli articoli da comprare della lista (database in sola lettura)."""
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=5)
    try:
        righe = con.execute(
            "SELECT id, nome FROM items WHERE gruppo_id = ? AND topic_id = ? AND deleted = 0 "
            "AND TRIM(COALESCE(comprato, '')) = '' ORDER BY id", (gruppo, topic)).fetchall()
    finally:
        con.close()
    return {i: nome_per_alexa(n) for i, n in righe if n and not n.startswith("__")}


def voce_nuova(nostro, nome, lista, origine="nostra", sync="ACTIVE"):
    return {"nostro": nostro, "nome": nome, "nostro_nome": nome, "sync": sync, "lista": lista, "origine": origine,
            "quando": f"{datetime.now():%Y-%m-%d %H:%M:%S}"}


def togli_vecchie(stato, sigla, nostro):
    for chiave in [k for k, v in stato.items()
                   if v.get("lista", "SHOP") == sigla and v.get("nostro") == nostro and v.get("sync") != "ACTIVE"]:
        del stato[chiave]


def aggancia(db, cfg, tutte, stato, log, dry=False):
    """Voci attive su Alexa, non ancora abbinate, con lo stesso nome di un nostro articolo: si abbinano
    (primo allineamento, o poller fermato a metà), così non vengono importate come doppioni."""
    sigla = cfg["sigla"]
    abbinati = {v.get("nostro") for v in stato.values() if v.get("sync", "ACTIVE") == "ACTIVE"}
    liberi = {i: n for i, n in attivi(db, cfg["gruppo"], cfg["topic"]).items() if i not in abbinati}
    for v in tutte:
        if v.get("itemStatus") != "ACTIVE" or v["itemId"] in stato:
            continue
        nome = (v.get("itemName") or "").strip()
        nostro = next((i for i, n in liberi.items() if n.casefold() == nome.casefold()), None)
        if nostro is None:
            continue
        del liberi[nostro]
        log(f"  {'[DRY] ' if dry else ''}abbino '{nome}' (articolo nostro {nostro})")
        togli_vecchie(stato, sigla, nostro)
        stato[v["itemId"]] = voce_nuova(nostro, nome, sigla, origine="alexa")


async def sincronizza(chiama, noi, db, cfg, id_lista, risposta, stato, salva, log, dry=False):
    """'chiama(metodo, percorso, corpo)' parla con Alexa; 'noi("cancella"|"comprato", id)' con la nostra API e
    torna True se è andata; 'risposta' è la lettura appena fatta della lista."""
    sigla = cfg["sigla"]
    tutte = risposta.get("itemInfoList", [])
    if risposta.get("nextToken"):
        log(f"lista {sigla}: più di {LIMITE} voci su Alexa, sincronizzazione completa sospesa")
        return
    per_id = {v["itemId"]: v for v in tutte}
    nostri = attivi(db, cfg["gruppo"], cfg["topic"])
    totale = len(tutte)
    attese = sum(1 for v in stato.values() if v.get("lista", "SHOP") == sigla and v.get("sync", "ACTIVE") == "ACTIVE")
    lettura_sospetta = not tutte and attese >= 3  # lista di colpo vuota: non si cancella niente da noi
    if lettura_sospetta:
        log(f"lista {sigla}: Alexa risponde vuota ma mi aspetto {attese} voci, non cancello nulla")

    def url(v):
        return f"/lists/{id_lista}/items/{v['itemId']}?version={v['version']}"

    # 1. voci già abbinate: togliere, rinominare o riportare da noi quello che è stato fatto su Alexa
    for chiave, voce in list(stato.items()):
        if voce.get("lista", "SHOP") != sigla or voce.get("nostro") is None:
            continue
        su = per_id.get(chiave)
        attivo = voce["nostro"] in nostri
        sync = voce.get("sync", "ACTIVE")
        if not attivo:
            if su:  # anche completata: su Alexa non deve restare
                log(f"  {'[DRY] ' if dry else ''}tolgo da Alexa '{su.get('itemName', '')}' (articolo nostro {voce['nostro']})")
                if not dry:
                    await chiama("DELETE", url(su))
                    totale -= 1
            voce["sync"] = "RIMOSSA"
            voce.pop("mancata", None)
        elif sync == "ACTIVE":
            if su is None:
                if lettura_sospetta:
                    continue
                if not voce.get("mancata"):  # si aspetta una seconda lettura prima di cancellare
                    voce["mancata"] = True
                    continue
                doppia = any(k in per_id and v.get("nostro") == voce["nostro"] and v.get("sync", "ACTIVE") == "ACTIVE"
                             for k, v in stato.items())
                if not doppia:
                    log(f"  {'[DRY] ' if dry else ''}'{voce.get('nome', '')}' tolta su Alexa: cancello da noi (articolo {voce['nostro']})")
                    if dry or not noi("cancella", voce["nostro"]):
                        continue
                    del nostri[voce["nostro"]]
                voce["sync"] = "RIMOSSA"
                voce.pop("mancata", None)
                continue
            voce.pop("mancata", None)
            if su.get("itemStatus") != "ACTIVE":
                log(f"  {'[DRY] ' if dry else ''}'{su.get('itemName', '')}' spuntata su Alexa: comprato da noi (articolo {voce['nostro']})")
                if dry or not noi("comprato", voce["nostro"]):
                    continue
                del nostri[voce["nostro"]]
                await chiama("DELETE", url(su))
                totale -= 1
                voce["sync"] = "RIMOSSA"
                continue
            nome = nostri[voce["nostro"]]
            if nome != voce.setdefault("nostro_nome", nome):
                log(f"  {'[DRY] ' if dry else ''}rinomino su Alexa '{su.get('itemName', '')}' -> '{nome}'")
                if not dry:
                    await chiama("PUT", url(su), {"itemAttributesToUpdate": [{"type": "itemName", "value": nome}],
                                                 "itemAttributesToRemove": []})
                    voce["nome"] = voce["nostro_nome"] = nome
    if not dry:
        salva(stato)

    # 2. articoli attivi che su Alexa non ci sono
    presenti = {v.get("nostro") for v in stato.values()
                if v.get("lista", "SHOP") == sigla and v.get("sync", "ACTIVE") in ("ACTIVE", "ERRORE")}
    noti = set(per_id)
    for nostro, nome in nostri.items():
        if nostro in presenti:
            continue
        if dry:
            log(f"  [DRY] aggiungo su Alexa '{nome}' (articolo nostro {nostro})")
            continue
        if totale >= LIMITE:
            log(f"lista {sigla}: raggiunte {LIMITE} voci su Alexa, le altre restano fuori")
            break
        await chiama("POST", f"/lists/{id_lista}/items", {"items": [{"itemType": "KEYWORD", "itemName": nome}]})
        dopo = (await chiama("POST", f"/lists/{id_lista}/items/fetch?limit={LIMITE}")).get("itemInfoList", [])
        create = [v for v in dopo if v["itemId"] not in noti and v["itemId"] not in stato]
        creata = next((v for v in create if (v.get("itemName") or "").strip().casefold() == nome.casefold()), None)
        togli_vecchie(stato, sigla, nostro)
        if creata:
            noti.add(creata["itemId"])
            stato[creata["itemId"]] = voce_nuova(nostro, nome, sigla)
            totale += 1
            log(f"  aggiunta su Alexa '{nome}' (articolo nostro {nostro})")
        else:
            stato[f"errore:{nostro}"] = voce_nuova(nostro, nome, sigla, sync="ERRORE")
            log(f"  '{nome}' aggiunta ma non ritrovata su Alexa: non riprovo")
        salva(stato)


async def annulla(chiama, cfg, id_lista, risposta, stato, salva, log):
    """Rollback: toglie da Alexa le voci esportate e riporta lo stato a quello che capisce la versione precedente."""
    per_id = {v["itemId"]: v for v in risposta.get("itemInfoList", [])}
    for chiave, voce in list(stato.items()):
        if voce.get("lista", "SHOP") != cfg["sigla"]:
            continue
        if voce.get("origine") == "nostra":
            su = per_id.get(chiave)
            if su:
                await chiama("DELETE", f"/lists/{id_lista}/items/{chiave}?version={su['version']}")
                log(f"  rollback: tolta da Alexa '{su.get('itemName', '')}'")
            del stato[chiave]
            salva(stato)
        elif voce.get("sync") == "RIMOSSA":
            voce["sync"] = "DELETED"
    salva(stato)

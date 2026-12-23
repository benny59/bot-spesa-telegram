"""Accesso ad Amazon (amazon.it) per il poller della lista Alexa: ottiene la sessione da copiare sull'A51.

Si lancia su un computer (non sull'A51), con Python 3.13+ e `pip install aioamazondevices==18.4.1`:

  python login.py login  [file]   chiede email, password e codice OTP; salva la sessione in `file` (default ./login_it.json, chmod 600)
  python login.py leggi  [file]   elenca le liste Alexa con il numero di voci da fare (sola lettura, non modifica nulla)

Poi: `scp login_it.json <A51>:alexa_poll/login_it.json` e `chmod 600` sull'A51. La password non viene salvata.
Requisiti dell'account Amazon: verifica in due passaggi ATTIVA con app di autenticazione (il codice a 6 cifre; SMS e passkey non bastano).
Fare l'accesso una sola volta e dallo stesso computer/rete che Amazon già conosce: troppi tentativi fanno scattare verifiche (captcha).

amazon.it rifiuta (404) la pagina di accesso con i parametri di amazon.com che la libreria usa: servono `return_to` su amazon.it e
`assoc_handle` con suffisso `_it` (verificato il 23/12/2026 con richieste senza credenziali). Qui sotto sono impostati a mano.
"""
import asyncio, getpass, json, os, sys, tempfile
from pathlib import Path

from aiohttp import ClientSession
from yarl import URL
from aioamazondevices.api import AmazonEchoApi
from aioamazondevices.structures import AmazonSaveDataConfig

SITO = os.environ.get("ALEXA_SITO", "https://www.amazon.it")
BASE = f"{SITO}/alexashoppinglists/api/v2"


def crea_api(sessione, email, password, dati=None):
    api = AmazonEchoApi(sessione, email, password, save_data=AmazonSaveDataConfig(path=tempfile.mkdtemp()), login_data=dati)
    if not dati:
        # primo accesso: la libreria non ha un parametro pubblico per il sito
        api._session_state_data.country_specific_data(SITO)

    costruisci = api.login._build_oauth_url
    dominio = api._session_state_data.domain

    def url_it(*a, **k):
        url = costruisci(*a, **k)
        if dominio == "com":
            return url
        q = dict(url.query)
        q["openid.return_to"] = f"https://www.amazon.{dominio}/ap/maplanding"
        q["openid.assoc_handle"] = f"amzn_dp_project_dee_ios_{dominio}"
        q["pageId"] = f"amzn_dp_project_dee_ios_{dominio}"
        return url.with_query(q)

    api.login._build_oauth_url = url_it
    return api


async def login(file):
    email = input("Email Amazon: ").strip()
    password = getpass.getpass("Password Amazon: ")
    otp = input("Codice OTP (app di autenticazione): ").strip()
    async with ClientSession() as s:
        api = crea_api(s, email, password)
        dati = await api.login.login_mode_interactive(otp)
        dati["_email"] = email
        file.write_text(json.dumps(dati, default=lambda b: b.decode("latin1") if isinstance(b, bytes) else str(b)))
        file.chmod(0o600)
        print("Accesso riuscito. Sito:", dati.get("site"), "- sessione salvata in", file)


async def leggi(file):
    dati = json.loads(file.read_text())
    email = dati.pop("_email", "")
    async with ClientSession() as s:
        api = crea_api(s, email, "", dati)
        await api.login.login_mode_stored_data()
        _, resp = await api._http_wrapper.session_request(method="POST", url=URL(f"{BASE}/lists/fetch"), input_data={}, json_data=True)
        for lista in (await resp.json()).get("listInfoList", []):
            _, r = await api._http_wrapper.session_request(
                method="POST", url=URL(f"{BASE}/lists/{lista['listId']}/items/fetch?limit=100"), input_data={}, json_data=True)
            voci = (await r.json()).get("itemInfoList", [])
            da_fare = sum(1 for v in voci if v.get("itemStatus") == "ACTIVE")
            nome = lista.get("listName") or lista.get("listType")
            print(f"{nome}: {da_fare} da fare, {len(voci)} totali" + ("   <- è quella che importa il poller" if lista.get("listType") == "SHOP" else ""))


if __name__ == "__main__":
    comando = sys.argv[1] if len(sys.argv) > 1 else ""
    file = Path(sys.argv[2] if len(sys.argv) > 2 else "login_it.json")
    if comando not in ("login", "leggi"):
        sys.exit(__doc__)
    asyncio.run({"login": login, "leggi": leggi}[comando](file))

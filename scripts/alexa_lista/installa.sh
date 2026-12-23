# Installa l'ambiente Python 3.13 del poller Alexa (Termux). Da lanciare con:  sh installa.sh   (dopo `pkg install python3.13`).
# Il pacchetto TUR python3.13 ha pyexpat rotto con la libexpat del telefono: ensurepip fallisce e il venv nasce senza pip,
# quindi si usa il pip di sistema puntato sul venv, con un finto pyexpat solo durante l'installazione.
mkdir -p ~/alexa_poll && cd ~/alexa_poll || exit 1
[ -d v313 ] || python3.13 -m venv v313 || true   # l'errore di ensurepip è atteso: la cartella v313 viene creata lo stesso
mkdir -p stub
cat > stub/pyexpat.py <<'EOS'
"""Finto pyexpat: il pyexpat di python3.13 (TUR) non carica con la libexpat di questo telefono.
Serve solo perche' pip importi xmlrpc.client; non fa parsing XML. Usato SOLO con PYTHONPATH durante l'installazione."""
import types
class ExpatError(Exception): pass
error = ExpatError
model = types.ModuleType("pyexpat.model"); errors = types.ModuleType("pyexpat.errors")
def ErrorString(code): return "expat non disponibile"
def ParserCreate(*a, **k): raise NotImplementedError("pyexpat finto")
EOS
export PYTHONPATH=$HOME/alexa_poll/stub
V=$HOME/alexa_poll/v313
export AIOHTTP_NO_EXTENSIONS=1 MULTIDICT_NO_EXTENSIONS=1 YARL_NO_EXTENSIONS=1 FROZENLIST_NO_EXTENSIONS=1 PROPCACHE_NO_EXTENSIONS=1
SP=$($V/bin/python -c "import sysconfig; print(sysconfig.get_paths()['purelib'])") || exit 1
mkdir -p "$SP"
cat > "$SP/meteorjson.py" <<'EOS'
"""Sostituto in Python puro di meteorjson (solo dumps/loads/JSONDecodeError), per Termux senza Rust."""
import json
JSONDecodeError = json.JSONDecodeError
def dumps(obj, *a, **k):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), default=str).encode("utf-8")
def loads(data, *a, **k):
    return json.loads(data)
EOS
$V/bin/python -c "import xmlrpc.client; print('xmlrpc ok con lo stub')" || exit 1
set -e
pip --python $V/bin/python install --no-deps "aioamazondevices==18.4.1"
pip --python $V/bin/python install aiohttp anyio beautifulsoup4 "httpx[http2]" langcodes python-dateutil
unset PYTHONPATH
$V/bin/python -c "import aioamazondevices, aiohttp, httpx, bs4, langcodes, meteorjson; print('IMPORT OK senza stub')"

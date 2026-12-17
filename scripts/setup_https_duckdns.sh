#!/data/data/com.termux/files/usr/bin/sh

# Configura HTTPS per api_server.rb (necessario per la PWA) usando:
#   - DuckDNS: nome pubblico che punta all'IP Tailscale dell'A51
#   - acme.sh: certificato Let's Encrypt via challenge DNS (l'A51 non deve essere esposto su Internet)
#   - Puma: serve HTTPS direttamente sulla porta SPESA_HTTPS_PORT (default 4443)
#
# Uso (sul telefono di produzione, in Termux):
#   DUCKDNS_TOKEN=<token> sh scripts/setup_https_duckdns.sh <sottodominio> [ip_tailscale] [sottodominio_pubblico]
#
#   <sottodominio>          es. "spesa-xxx" per spesa-xxx.duckdns.org
#   [ip_tailscale]          opzionale: se indicato aggiorna il record A su DuckDNS (es. 100.101.102.103);
#                           "-" per saltarlo
#   [sottodominio_pubblico] opzionale, per chi non usa Tailscale: secondo nome DuckDNS (già creato sul sito)
#                           che punta all'IP pubblico di casa. Viene aggiunto al certificato e un cron
#                           ogni 5 minuti lo tiene aggiornato (l'IP cambia ogni 24 ore). Serve inoltrare
#                           la porta HTTPS (4443) dal router all'A51.
#
# Chiamato dal cron (non a mano):
#   sh scripts/setup_https_duckdns.sh --aggiorna-ip <sottodominio_pubblico>
#   usa il token salvato da acme.sh; scrive duckdns.log solo se l'IP cambia o c'è un errore.
#
# Rieseguibile: se il certificato è già valido acme.sh non lo richiede di nuovo.
# Il rinnovo è automatico (cron di acme.sh) e riavvia solo l'API con check_spesa.sh restart-api.

set -e

# Aggiorna un nome DuckDNS con l'IP da cui parte la richiesta (ip vuoto = lo rileva DuckDNS).
# Stampa "UPDATED <ip>" o "NOCHANGE <ip>"; in caso di errore stampa il motivo e ritorna 1.
duckdns_ip_corrente() {
  _r=$(curl -fsS -m 20 "https://www.duckdns.org/update?domains=$1&token=$2&ip=&verbose=true" 2>&1) || { echo "richiesta fallita: $_r"; return 1; }
  [ "$(echo "$_r" | sed -n 1p)" = "OK" ] || { echo "risposta non valida: $(echo "$_r" | sed -n 1p)"; return 1; }
  echo "$(echo "$_r" | sed -n 4p) $(echo "$_r" | sed -n 2p)"
}

TERMUX_HOME="${TERMUX_HOME:-/data/data/com.termux/files/home}"
SPESA_DIR="${SPESA_DIR:-$TERMUX_HOME/spesa}"
CERT_DIR="$SPESA_DIR/certs"
HTTPS_PORT="${SPESA_HTTPS_PORT:-4443}"
ACME_HOME="$HOME/.acme.sh"
ACME="$ACME_HOME/acme.sh"

# Modalità cron: solo aggiornamento dell'IP del nome pubblico
if [ "${1:-}" = "--aggiorna-ip" ]; then
  PATH="/data/data/com.termux/files/usr/bin:$PATH"
  SUB="${2:-}"
  SUB="${SUB%.duckdns.org}"
  LOG="$SPESA_DIR/duckdns.log"
  TOKEN=$(sed -n "s/^SAVED_DuckDNS_Token=['\"]\{0,1\}\([^'\"]*\).*/\1/p" "$ACME_HOME/account.conf" 2>/dev/null | head -1)
  if [ -z "$SUB" ] || [ -z "$TOKEN" ]; then
    echo "$(date '+%F %T') ERRORE: sottodominio o token DuckDNS (in $ACME_HOME/account.conf) mancanti" >> "$LOG"
    exit 1
  fi
  if ! ESITO=$(duckdns_ip_corrente "$SUB" "$TOKEN"); then
    echo "$(date '+%F %T') ERRORE $SUB: $ESITO" >> "$LOG"
    exit 1
  fi
  case "$ESITO" in UPDATED*) echo "$(date '+%F %T') $SUB.duckdns.org -> ${ESITO#UPDATED }" >> "$LOG" ;; esac
  exit 0
fi

SUBDOMAIN="${1:-}"
TAILSCALE_IP="${2:-}"
[ "$TAILSCALE_IP" = "-" ] && TAILSCALE_IP=""
PUBBLICO="${3:-}"
PUBBLICO="${PUBBLICO%.duckdns.org}"

fail() {
  echo "[https] ERRORE: $1" >&2
  exit 1
}

[ -n "$SUBDOMAIN" ] || fail "uso: DUCKDNS_TOKEN=<token> sh $0 <sottodominio> [ip_tailscale] [sottodominio_pubblico]"
[ -n "$DUCKDNS_TOKEN" ] || fail "variabile DUCKDNS_TOKEN mancante (la trovi su duckdns.org)"
SUBDOMAIN="${SUBDOMAIN%.duckdns.org}"
DOMAIN="$SUBDOMAIN.duckdns.org"

for bin in curl openssl crontab; do
  command -v "$bin" >/dev/null 2>&1 || fail "'$bin' non trovato: pkg install curl openssl-tool cronie"
done

# 1. Puma deve essere compilato con supporto SSL
cd "$SPESA_DIR"
if ! bundle exec ruby -e 'require "puma"; exit(Puma.ssl? ? 0 : 1)'; then
  fail "Puma senza SSL. Prova: pkg install openssl && bundle pristine puma"
fi
echo "[https] Puma con SSL: ok"

# 2. Record A su DuckDNS -> IP Tailscale (solo se passato)
if [ -n "$TAILSCALE_IP" ]; then
  RESP=$(curl -fsS "https://www.duckdns.org/update?domains=$SUBDOMAIN&token=$DUCKDNS_TOKEN&ip=$TAILSCALE_IP")
  [ "$RESP" = "OK" ] || fail "aggiornamento DuckDNS fallito (risposta: $RESP)"
  echo "[https] $DOMAIN -> $TAILSCALE_IP"
fi

# 2b. Nome pubblico (opzionale) -> IP pubblico di casa, rilevato da DuckDNS
if [ -n "$PUBBLICO" ]; then
  ESITO=$(duckdns_ip_corrente "$PUBBLICO" "$DUCKDNS_TOKEN") || fail "aggiornamento DuckDNS di $PUBBLICO fallito: $ESITO"
  echo "[https] $PUBBLICO.duckdns.org -> ${ESITO#* }"
fi

# 3. acme.sh (installa anche il proprio cron di rinnovo)
if [ ! -x "$ACME" ]; then
  echo "[https] installazione acme.sh..."
  curl -fsSL https://get.acme.sh | sh
fi
[ -x "$ACME" ] || fail "acme.sh non installato in $ACME_HOME"

# 4. Emissione certificato (DuckDNS_Token viene salvato da acme.sh in account.conf)
export DuckDNS_Token="$DUCKDNS_TOKEN"
# Con il nome pubblico il certificato copre entrambi; se quello in uso non lo include va forzata la riemissione
set -- -d "$DOMAIN"
FORZA=""
if [ -n "$PUBBLICO" ]; then
  set -- "$@" -d "$PUBBLICO.duckdns.org"
  openssl x509 -in "$CERT_DIR/fullchain.pem" -noout -ext subjectAltName 2>/dev/null | grep -q "DNS:$PUBBLICO.duckdns.org" || FORZA="--force"
fi
set +e
"$ACME" --issue --dns dns_duckdns "$@" --keylength ec-256 --server letsencrypt $FORZA
RC=$?
set -e
# rc 2 = certificato già valido, nessun rinnovo necessario
[ "$RC" -eq 0 ] || [ "$RC" -eq 2 ] || fail "emissione certificato fallita (rc=$RC)"

# 5. Installazione nella cartella del progetto + comando di riavvio per i rinnovi
mkdir -p "$CERT_DIR"
chmod 700 "$CERT_DIR"
ECC=""
[ -d "$ACME_HOME/${DOMAIN}_ecc" ] && ECC="--ecc"
"$ACME" --install-cert $ECC -d "$DOMAIN" \
  --key-file "$CERT_DIR/key.pem" \
  --fullchain-file "$CERT_DIR/fullchain.pem" \
  --reloadcmd "sh $SPESA_DIR/check_spesa.sh restart-api"
chmod 600 "$CERT_DIR/key.pem"

# 6. Cron per tenere aggiornato il nome pubblico (idempotente)
if [ -n "$PUBBLICO" ]; then
  LINEA="*/5 * * * * sh $SPESA_DIR/scripts/setup_https_duckdns.sh --aggiorna-ip $PUBBLICO"
  ( crontab -l 2>/dev/null | grep -vF -e "setup_https_duckdns.sh --aggiorna-ip"; echo "$LINEA" ) | crontab -
  echo "[https] cron di aggiornamento IP installato per $PUBBLICO.duckdns.org (log: duckdns.log)"
fi

echo "[https] fatto. Verifica da iPhone/PC (con Tailscale attivo):"
echo "        curl -H 'Authorization: Bearer <api_token>' https://$DOMAIN:$HTTPS_PORT/ping"

#!/data/data/com.termux/files/usr/bin/sh
# DNS di casa sull'A51: risponde con l'IP della LAN ai nomi pubblici dell'app e gira tutto il resto a DNS pubblici.
# Serve perché il router di casa non rimanda il traffico verso il proprio IP pubblico: dal Wi-Fi il nome pubblico
# (bennyspesapub...) non si aprirebbe. Il router lo interroga come DNS primario del profilo APN, con un DNS
# pubblico come secondario: se l'A51 non risponde, la casa continua a navigare (solo il nome pubblico resta fuori).
#
# Uso (sul telefono, serve root per la porta 53):
#   sh scripts/dns_locale.sh start  <ip_lan_a51> <nome> [<nome>...]
#   sh scripts/dns_locale.sh stop
#   sh scripts/dns_locale.sh status
#   sh scripts/dns_locale.sh ensure   (se c'è una configurazione salvata e dnsmasq non gira lo riavvia: lo usa check_spesa.sh)
#   sh scripts/dns_locale.sh config <ip_lan_a51> <nome> [<nome>...]   (stampa la configurazione, non avvia nulla)

PATH="/data/data/com.termux/files/usr/bin:$PATH"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONF="$DIR/dnsmasq_spesa.conf"
PIDF="$DIR/dnsmasq_spesa.pid"
LOG="$DIR/dnsmasq_spesa.log"
AZIONE="${1:-}"
[ "$#" -gt 0 ] && shift

genera_conf() {
  [ "$#" -ge 2 ] || { echo "uso: $0 $AZIONE <ip_lan_a51> <nome> [<nome>...]" >&2; return 1; }
  IP="$1"; shift
  cat <<E
# Generato da scripts/dns_locale.sh: non modificare a mano
port=53
listen-address=$IP
bind-dynamic
user=root
no-resolv
no-hosts
server=1.1.1.1
server=8.8.8.8
cache-size=500
pid-file=$PIDF
log-facility=$LOG
E
  for nome in "$@"; do echo "address=/${nome%.}/$IP"; done
}

attivo() {
  [ -f "$PIDF" ] && su -c "kill -0 $(cat "$PIDF" 2>/dev/null)" >/dev/null 2>&1
}

# Avvia dnsmasq con la configurazione già in $CONF (ferma prima l'istanza attiva, se c'è)
avvia() {
  command -v dnsmasq >/dev/null 2>&1 || { echo "dnsmasq non installato: pkg install dnsmasq" >&2; return 1; }
  dnsmasq --test -C "$CONF" >/dev/null 2>&1 || { echo "configurazione non valida:" >&2; dnsmasq --test -C "$CONF"; return 1; }
  attivo && su -c "kill $(cat "$PIDF")" && sleep 1
  su -c "$(command -v dnsmasq) -C $CONF" || { echo "avvio fallito (vedi $LOG)" >&2; return 1; }
  sleep 1
  attivo || { echo "[dns] non risulta attivo (vedi $LOG)" >&2; return 1; }
}

case "$AZIONE" in
  config) genera_conf "$@" ;;
  start)
    genera_conf "$@" > "$CONF" || exit 1
    avvia || exit 1
    echo "[dns] attivo su $1:53 per: $(shift; echo "$@")"
    ;;
  ensure)
    [ -f "$CONF" ] || exit 0   # DNS di casa non configurato: niente da fare
    attivo && exit 0
    avvia && echo "$(date '+%F %T') [dns] riavviato" || exit 1
    ;;
  stop)
    attivo && su -c "kill $(cat "$PIDF")" && echo "[dns] fermato" || echo "[dns] non era attivo"
    ;;
  status)
    attivo && echo "[dns] attivo (pid $(cat "$PIDF"))" || { echo "[dns] fermo"; exit 1; }
    ;;
  *) echo "uso: $0 {start|stop|status|ensure|config} ..." >&2; exit 2 ;;
esac

#!/data/data/com.termux/files/usr/bin/sh
# Avvia il poller della lista Alexa se non sta girando. Idempotente: lo chiama check_spesa.sh (al boot e ogni 10 minuti).
# Dopo 5 errori di fila il poller esce da solo e il prossimo controllo lo riavvia.
CASA="$HOME/alexa_poll"
LOG="$CASA/poll.log"
cd "$CASA" || exit 1

if pgrep -f "v313/bin/python -u poll.py" >/dev/null 2>&1; then
  exit 0
fi

# senza la sessione Amazon non ha senso partire
[ -f "$CASA/login_it.json" ] || { echo "$(date '+%H:%M:%S') login_it.json mancante" >> "$LOG"; exit 1; }

echo "$(date '+%Y-%m-%d %H:%M:%S') poller non attivo, avvio..." >> "$LOG"
termux-wake-lock 2>/dev/null
INTERVALLO=120 MAX_MIN=0 setsid nohup "$CASA/v313/bin/python" -u poll.py >> "$LOG" 2>&1 </dev/null &

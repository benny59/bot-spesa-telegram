#!/system/bin/sh
# Fotografia delle impostazioni di Android che servono a far vivere Termux (e il resto) sull'A51.
# Non è nel cron: si lancia a mano dopo un cambio importante. Richiede root.
#
#   su -c "sh ~/spesa/scripts/snapshot_android.sh <cartella_di_uscita>"
#
# Scrive tanti file di testo nella cartella; poi si crea l'archivio e lo si carica sul NAS
# (vedi documenti/RIPRISTINO_A51.md, sezione "Impostazioni di Android").
# Sono solo letture: non cambia nessuna impostazione.

OUT="${1:?uso: snapshot_android.sh <cartella_di_uscita>}"
mkdir -p "$OUT"
PACCHETTI="com.termux com.termux.boot com.termux.api com.tailscale.ipn com.topjohnwu.magisk tech.ula"

dump() { # nome comando...
    nome="$1"; shift
    "$@" > "$OUT/$nome.txt" 2>&1
}

# Risparmio energetico, Doze e standby: le impostazioni che decidono se Termux viene fermato.
dump deviceidle_whitelist dumpsys deviceidle whitelist
dump deviceidle_stato dumpsys deviceidle
for p in $PACCHETTI; do
    {
        echo "== $p"
        echo "standby-bucket: $(am get-standby-bucket $p 2>&1)"
        appops get $p 2>&1
    } >> "$OUT/pacchetti_appops.txt"
done
dump batteria dumpsys battery
dump alimentazione dumpsys power
dump jobscheduler_termux dumpsys jobscheduler com.termux

# Impostazioni di sistema (settings), compresa la VPN sempre attiva e il timeout schermo.
dump settings_global settings list global
dump settings_system settings list system
dump settings_secure settings list secure

# Applicazioni installate (non di sistema) con versione, e permessi concessi a Termux.
dump pacchetti_terzi pm list packages -3 -f
for p in $PACCHETTI; do
    {
        echo "== $p"
        dumpsys package $p | grep -E "versionName|versionCode|granted=true|installerPackageName|firstInstallTime"
    } >> "$OUT/pacchetti_permessi.txt"
done

# Magisk: moduli e applicazioni a cui è concesso il root.
dump magisk_versione magisk -v
dump magisk_moduli ls -la /data/adb/modules
dump magisk_root_concesso magisk --sqlite "select * from policies"
dump magisk_impostazioni magisk --sqlite "select * from settings"

# Rete e dispositivo.
dump rete_interfacce ip -4 addr
dump rete_route ip route
dump rete_regole ip rule
dump proprieta getprop
dump orologio_fuso date
dump versione_android getprop ro.build.fingerprint

echo "snapshot in $OUT: $(ls "$OUT" | wc -l) file"

#!/bin/sh
# ripristina.sh - rimette in piedi l'A51 (o un telefono nuovo) dalle copie sul NAS.
# Si tiene anche sul NAS, in spesa/ripristino/, insieme a LEGGIMI.md (copia di documenti/RIPRISTINO_A51.md).
#
#   sh ripristina.sh                 mostra cosa farebbe e quali copie userebbe (non tocca niente)
#   sh ripristina.sh --esegui        esegue tutto: pacchetti, configurazione, repository, database
#   opzioni:  --sovrascrivi   sostituisce i file che esistono già (di default restano; i database vecchi vanno in *.prima_ripristino_*)
#             --senza-pkg     non installa pacchetti        --senza-repo   non clona i repository
#             --senza-db      non ripristina i database     --senza-config non ripristina la configurazione
#
# Variabili:  SORGENTE      rsync://rsync@100.72.123.32/rsync/spesa  (anche una cartella locale, per provare)
#             NAS_PASSWORD  password del NAS (altrimenti la chiede)
#             DESTINAZIONE  cartella dove scaricare le copie (default ~/ripristino_AAAAMMGG)
#
# Da eseguire in Termux. I repository si clonano via https con le credenziali del pacchetto di configurazione.
# Il Wi-Fi, il router, Tailscale e le impostazioni di Android restano a mano: vedi LEGGIMI.md.

SORGENTE="${SORGENTE:-rsync://rsync@100.72.123.32/rsync/spesa}"
DESTINAZIONE="${DESTINAZIONE:-$HOME/ripristino_$(date +%Y%m%d)}"
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
PACCHETTI="ruby rsync openssh sqlite git cronie termux-api dnsmasq python tar curl jq make clang libsqlite"
# cartella:indirizzo:ramo   (necrologi non è un repository: i suoi file stanno nel pacchetto della configurazione)
REPOSITORY="spesa:https://github.com/benny59/bot-spesa-telegram.git:development
daze:https://github.com/benny59/daze.git:main
architetti:https://github.com/benny59/architetti.git:termux
energia:https://github.com/benny59/energia.git:main
rssGenerator:https://github.com/benny59/rssGenerator.git:main"

ESEGUI=0; SOVRASCRIVI=0; PKG=1; REPO=1; DB=1; CONFIG=1
for a in "$@"; do
    case "$a" in
        --esegui) ESEGUI=1 ;;
        --sovrascrivi) SOVRASCRIVI=1 ;;
        --senza-pkg) PKG=0 ;;
        --senza-repo) REPO=0 ;;
        --senza-db) DB=0 ;;
        --senza-config) CONFIG=0 ;;
        -h|--help) sed -n 2,17p "$0"; exit 0 ;;
        *) echo "opzione sconosciuta: $a"; exit 2 ;;
    esac
done

dim() { echo; echo "== $*"; }
fai() { # esegue solo con --esegui, altrimenti lo mostra
    if [ "$ESEGUI" = 1 ]; then "$@"; else echo "  [piano] $*"; fi
}

# --- rsync e password ------------------------------------------------------------------
PWFILE=""
RS="rsync"
case "$SORGENTE" in
    rsync://*)
        command -v rsync >/dev/null 2>&1 || { [ "$ESEGUI" = 1 ] && [ "$PKG" = 1 ] && pkg install -y rsync; }
        command -v rsync >/dev/null 2>&1 || { echo "rsync non installato: pkg install rsync"; exit 1; }
        if [ -z "$NAS_PASSWORD" ]; then
            printf "Password del NAS (utente rsync): "
            stty -echo 2>/dev/null; read -r NAS_PASSWORD; stty echo 2>/dev/null; echo
        fi
        PWFILE=$(mktemp); chmod 600 "$PWFILE"; printf '%s' "$NAS_PASSWORD" > "$PWFILE"
        trap 'rm -f "$PWFILE"' EXIT INT TERM
        RS="rsync --password-file=$PWFILE --contimeout=20 --timeout=120"
        ;;
    *) command -v rsync >/dev/null 2>&1 || { echo "rsync non installato"; exit 1; } ;;
esac

# Nome dell'ultima copia di una cartella del NAS (i nomi hanno la data: l'ordine alfabetico basta).
ultima() { # cartella prefisso
    $RS --list-only "$SORGENTE/$1/" 2>/dev/null | awk '$1 ~ /^-/ {print $NF}' | grep "^$2" | sort | tail -1
}
scarica() { # cartella prefisso -> stampa il percorso locale, vuoto se manca
    nome=$(ultima "$1" "$2")
    [ -n "$nome" ] || { echo ""; return; }
    mkdir -p "$DESTINAZIONE"
    if [ "$ESEGUI" = 1 ]; then
        $RS -q "$SORGENTE/$1/$nome" "$DESTINAZIONE/" || { echo ""; return; }
    fi
    echo "$DESTINAZIONE/$nome"
}

dim "Copie sul NAS ($SORGENTE)"
CFG=$(scarica a51_config a51_config_);   echo "  configurazione: ${CFG:-NESSUNA}"
SPE=$(scarica a51 a51_);                 echo "  spesa.db:       ${SPE:-NESSUNA}"
ALT=$(scarica a51_altri_db a51_altri_db_); echo "  altri database: ${ALT:-NESSUNA}"
[ "$ESEGUI" = 1 ] || echo "  (cartella di destinazione: $DESTINAZIONE)"

estrai() { # archivio cartella [opzioni di tar...]
    arch="$1"; dove="$2"; shift 2
    if [ "$SOVRASCRIVI" = 1 ]; then tar -xzf "$arch" -C "$dove" "$@"; else tar -xzf "$arch" -C "$dove" --skip-old-files "$@"; fi
}

# --- 1. pacchetti ----------------------------------------------------------------------
if [ "$PKG" = 1 ]; then
    dim "1. Pacchetti Termux"
    fai pkg install -y $PACCHETTI
fi

# --- 2. credenziali per clonare, repository --------------------------------------------
if [ "$REPO" = 1 ]; then
    dim "2. Repository (https, con le credenziali del pacchetto di configurazione)"
    if [ -n "$CFG" ]; then
        fai estrai "$CFG" "$HOME" .gitconfig .git-credentials
        [ "$ESEGUI" = 1 ] && chmod 600 "$HOME/.git-credentials" 2>/dev/null
    else
        echo "  senza pacchetto di configurazione non ci sono credenziali: git potrebbe chiedere utente e token"
    fi
    echo "$REPOSITORY" | while IFS=: read -r cartella protocollo resto; do
        url="$protocollo:${resto%:*}"; ramo="${resto##*:}"
        if [ -d "$HOME/$cartella/.git" ]; then echo "  $cartella: c'è già"; continue; fi
        if [ -e "$HOME/$cartella" ] && [ -n "$(ls -A "$HOME/$cartella" 2>/dev/null)" ]; then
            echo "  $cartella: la cartella esiste e non è un repository, la salto"; continue
        fi
        fai git clone --branch "$ramo" "$url" "$HOME/$cartella"
    done
    if [ -f "$HOME/spesa/Gemfile" ] || [ "$ESEGUI" != 1 ]; then
        fai sh -c "cd '$HOME/spesa' && bundle install"
    fi
fi

# --- 3. configurazione -----------------------------------------------------------------
if [ "$CONFIG" = 1 ] && [ -n "$CFG" ]; then
    dim "3. Configurazione, certificati, crontab, chiavi SSH"
    fai estrai "$CFG" "$HOME" --exclude=sistema --exclude='ssh_host_*'
    if [ "$ESEGUI" = 1 ]; then
        chmod 600 "$HOME/.git-credentials" "$HOME/.nas_password" "$HOME/.ssh/authorized_keys" 2>/dev/null
        [ -d "$HOME/.cloudflared" ] && chmod 600 "$HOME"/.cloudflared/* 2>/dev/null
        mkdir -p "$DESTINAZIONE/config"
        tar -xzf "$CFG" -C "$DESTINAZIONE/config" --wildcards sistema "ssh_host_*"
        # chiavi del server SSH di Termux
        mkdir -p "$PREFIX/etc/ssh"
        for k in "$DESTINAZIONE"/config/ssh_host_*; do
            [ -f "$k" ] || continue
            if [ ! -e "$PREFIX/etc/ssh/$(basename "$k")" ] || [ "$SOVRASCRIVI" = 1 ]; then
                cp "$k" "$PREFIX/etc/ssh/"; case "$k" in *.pub) ;; *) chmod 600 "$PREFIX/etc/ssh/$(basename "$k")" ;; esac
            fi
        done
        # crontab: solo se ora non ce n'è uno (o con --sovrascrivi)
        if [ -f "$DESTINAZIONE/config/sistema/crontab.txt" ]; then
            if ! crontab -l >/dev/null 2>&1 || [ "$SOVRASCRIVI" = 1 ]; then
                crontab "$DESTINAZIONE/config/sistema/crontab.txt" && echo "  crontab ripristinato"
            else
                echo "  crontab già presente: il vecchio è in $DESTINAZIONE/config/sistema/crontab.txt"
            fi
        fi
        # script di avvio di Magisk (servono root)
        if [ -d "$DESTINAZIONE/config/sistema/magisk_service.d/service.d" ] && command -v su >/dev/null 2>&1; then
            su -c "cp -n '$DESTINAZIONE'/config/sistema/magisk_service.d/service.d/*.sh /data/adb/service.d/ 2>/dev/null; chmod 755 /data/adb/service.d/*.sh; chown root:root /data/adb/service.d/*.sh" \
                && echo "  script Magisk copiati in /data/adb/service.d (quelli già presenti non sono stati toccati)"
        fi
    else
        echo "  [piano] estrae il pacchetto nella home (senza sovrascrivere), copia le chiavi SSH in $PREFIX/etc/ssh,"
        echo "  [piano] carica il crontab se non ce n'è uno, copia gli script Magisk, imposta i permessi dei file segreti"
    fi
fi

# --- 4. database -----------------------------------------------------------------------
metti_db() { # file_origine destinazione
    if [ -e "$2" ] && [ "$SOVRASCRIVI" != 1 ]; then echo "  $2 esiste già: lo lascio (usa --sovrascrivi)"; return; fi
    mkdir -p "$(dirname "$2")"
    [ -e "$2" ] && mv "$2" "$2.prima_ripristino_$(date +%H%M%S)"
    cp "$1" "$2" && echo "  ripristinato $2"
}
if [ "$DB" = 1 ]; then
    dim "4. Database (fermare prima bot e API se girano)"
    if [ "$ESEGUI" = 1 ]; then
        if [ -n "$SPE" ]; then
            mkdir -p "$DESTINAZIONE/spesa" && tar -xzf "$SPE" -C "$DESTINAZIONE/spesa"
            metti_db "$DESTINAZIONE/spesa/spesa.db" "$HOME/spesa/spesa.db"
            [ -d "$DESTINAZIONE/spesa/data/carte" ] && mkdir -p "$HOME/spesa/data" && cp -rn "$DESTINAZIONE/spesa/data/carte" "$HOME/spesa/data/" && echo "  data/carte ripristinata"
        fi
        if [ -n "$ALT" ]; then
            mkdir -p "$DESTINAZIONE/altri" && tar -xzf "$ALT" -C "$DESTINAZIONE/altri"
            for f in "$DESTINAZIONE"/altri/*.db; do
                [ -f "$f" ] || continue
                nome=$(basename "$f"); metti_db "$f" "$HOME/$(echo "$nome" | sed 's#__#/#')"
            done
        fi
    else
        echo "  [piano] spesa.db e data/carte in ~/spesa; architetti/records.db, daze/daze_history.db, necrologi.db nelle loro cartelle"
    fi
fi

# --- 5. cosa resta a mano --------------------------------------------------------------
dim "Restano a mano"
cat <<'FINE'
  - Termux:Boot e Termux:API installati e aperti una volta; Termux e Tailscale senza restrizioni di batteria.
  - Tailscale: "tailscale up" / accesso con l'account; VPN sempre attiva.
  - Router: associazione IP-MAC di 192.168.8.15 sul MAC dell'Ethernet nuova; inoltro della 4443 verso .15; DNS nel profilo APN.
  - Avvio: sh ~/spesa/check_spesa.sh ensure ; sshd ; crond (se non parte da solo)
  - Verifiche: ruby ~/spesa/scripts/altervista.rb stato ; sh ~/spesa/scripts/dns_locale.sh status ; la PWA dalla rete mobile.
  - Dettagli: LEGGIMI.md (documenti/RIPRISTINO_A51.md nel repository).
FINE
if [ "$ESEGUI" != 1 ]; then echo; echo "Questo era solo il piano. Per eseguire: sh ripristina.sh --esegui"; fi

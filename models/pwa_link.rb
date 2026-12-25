# frozen_string_literal: true

require "openssl"
require "securerandom"
require_relative "../db"

# Accesso alla PWA dell'A51: PIN monouso (10 minuti, lo scambia POST /collega) e link che lo porta con sé.
module PwaLink
  CERTIFICATO = File.expand_path("../certs/fullchain.pem", __dir__)

  module_function

  # Ogni nuovo PIN annulla il precedente dello stesso utente.
  # valido_minuti: /collega accetta il PIN per 10 minuti dalla creazione; per averne di più si data la riga nel futuro.
  def crea_pin(user_id, nome, valido_minuti: 10)
    pin = format("%06d", SecureRandom.random_number(1_000_000))
    DB.execute("DELETE FROM link_pins WHERE user_id = ?", [user_id])
    DB.execute("INSERT INTO link_pins (pin, user_id, first_name, created_at) VALUES (?, ?, ?, datetime('now', ?))",
               [pin, user_id, nome.to_s, "+#{valido_minuti.to_i - 10} minutes"])
    pin
  end

  # Testo da inoltrare a una persona senza Telegram (ospite).
  def messaggio_ospite(base, pin, nome, minuti:)
    <<~TESTO
      📲 Ciao #{nome}, ecco la tua app della spesa (il link vale #{minuti} minuti, una volta sola)

      #{base}#pin=#{pin}

      • Android: apri il link in Chrome, premi "Collega", poi installa l'app dal menu ⋮.
      • iPhone: apri il link in Safari ma NON premere "Collega": prima Condividi → "Aggiungi alla schermata Home", poi apri l'app dalla Home e lì premi "Collega" (se il riquadro è vuoto, incolla il link).
      • Se il link scade, chiedi di riceverne uno nuovo.

      Il codice da solo è #{pin}.
    TESTO
  end

  # tailscale: il link è del nome raggiungibile solo dalla rete Tailscale (vedi pubblico?)
  def messaggio(base, pin, tailscale: true)
    avviso = tailscale ? "Prima accendi Tailscale: senza, la pagina non si apre." : "Si apre da qualsiasi rete, anche senza Tailscale."
    <<~TESTO
      📲 La tua app della spesa (vale 10 minuti, una volta sola)

      #{base}#pin=#{pin}

      #{avviso}

      • Prima volta su Android: apri il link in Chrome, premi "Collega", poi installa l'app dal menu ⋮.
      • Prima volta su iPhone: in Safari NON premere "Collega": prima Condividi → "Aggiungi alla schermata Home", poi fai come qui sotto.
      • App già installata (Android): apri il link e scegli l'app. Se è già collegata te lo dice e non devi fare altro.
      • App già installata (iPhone): copia il link, apri l'app dalla schermata Home, incollalo nel riquadro e premi "Collega".

      Il codice da solo è #{pin}.
    TESTO
  end

  # Risposta a /collegaapp: PWA (link) e app Android (codice) con lo stesso PIN. base nil = indirizzo della PWA non configurato.
  def messaggio_collegamento(base, pin, tailscale: true)
    pwa = if base
      avviso = tailscale ? "Prima accendi Tailscale: senza, la pagina non si apre." : "Si apre da qualsiasi rete, anche senza Tailscale."
      <<~PWA
        📲 PWA (iPhone e Android, senza store)
        #{base}#pin=#{pin}
        #{avviso}
        • Android: apri il link in Chrome, premi "Collega", poi installa l'app dal menu ⋮.
        • iPhone: in Safari NON premere "Collega": prima Condividi → "Aggiungi alla schermata Home", poi apri l'app dalla Home, incolla il link nel riquadro e premi "Collega".
      PWA
    else
      "📲 PWA: indirizzo non configurato, chiedi al creatore.\n"
    end
    <<~TESTO
      🔗 Collega la tua app della spesa

      Il codice vale 10 minuti, una volta sola, per un solo dispositivo: scegli una delle due strade.

      #{pwa}
      🤖 App Android (APK)
      Apri l'app e inserisci il codice: #{pin}

      Per collegare un altro dispositivo rifai /collegaapp (il codice precedente si annulla).
    TESTO
  end

  # Nomi DNS del certificato HTTPS: il primo è quello Tailscale, l'eventuale secondo quello pubblico
  # (scripts/setup_https_duckdns.sh <nome> <ip_tailscale> <nome_pubblico>).
  def nomi(certificato = CERTIFICATO)
    return [] unless File.exist?(certificato)

    san = OpenSSL::X509::Certificate.new(File.read(certificato)).extensions.find { |e| e.oid == "subjectAltName" }
    san ? san.value.scan(/DNS:([^,\s]+)/).flatten : []
  end

  def config_pwa_url
    DB.get_first_value("SELECT value FROM config WHERE key = 'pwa_url'").to_s.strip
  end

  # true se base() sceglie il nome pubblico del certificato (raggiungibile anche senza Tailscale)
  def pubblico?(certificato = CERTIFICATO)
    config_pwa_url.empty? && nomi(certificato).size > 1
  end

  # Indirizzo della PWA: config "pwa_url"; altrimenti il nome pubblico del certificato, se c'è, o il suo primo nome.
  # nil se manca tutto.
  def base(certificato = CERTIFICATO)
    scelto = config_pwa_url
    return "#{scelto.chomp('/')}/" unless scelto.empty?

    elenco = nomi(certificato)
    dominio = elenco[1] || elenco[0]
    dominio && "https://#{dominio}:#{ENV['SPESA_HTTPS_PORT'] || 4443}/app/"
  end
end

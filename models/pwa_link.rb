# frozen_string_literal: true

require "openssl"
require "securerandom"
require_relative "../db"

# Accesso alla PWA dell'A51: PIN monouso (10 minuti, lo scambia POST /collega) e link che lo porta con sé.
module PwaLink
  CERTIFICATO = File.expand_path("../certs/fullchain.pem", __dir__)

  module_function

  # Ogni nuovo PIN annulla il precedente dello stesso utente.
  def crea_pin(user_id, nome)
    pin = format("%06d", SecureRandom.random_number(1_000_000))
    DB.execute("DELETE FROM link_pins WHERE user_id = ?", [user_id])
    DB.execute("INSERT INTO link_pins (pin, user_id, first_name) VALUES (?, ?, ?)", [pin, user_id, nome.to_s])
    pin
  end

  def messaggio(base, pin)
    <<~TESTO
      📲 La tua app della spesa (vale 10 minuti, una volta sola)

      #{base}#pin=#{pin}

      Prima accendi Tailscale: senza, la pagina non si apre.

      • Prima volta: apri il link nel browser (Chrome o Safari), premi "Collega", poi installa l'app dal menu ⋮.
      • App già installata (Android): apri il link e scegli l'app. Se è già collegata te lo dice e non devi fare altro.
      • App già installata (iPhone): copia il link, apri l'app dalla schermata Home, incollalo nel riquadro e premi "Collega".

      Il codice da solo è #{pin}.
    TESTO
  end

  # Indirizzo della PWA: config "pwa_url", altrimenti il dominio del certificato HTTPS. nil se manca tutto.
  def base(certificato = CERTIFICATO)
    scelto = DB.get_first_value("SELECT value FROM config WHERE key = 'pwa_url'").to_s.strip
    return "#{scelto.chomp('/')}/" unless scelto.empty?
    return nil unless File.exist?(certificato)

    nomi = OpenSSL::X509::Certificate.new(File.read(certificato)).extensions.find { |e| e.oid == "subjectAltName" }
    dominio = nomi && nomi.value[/DNS:([^,\s]+)/, 1]
    dominio && "https://#{dominio}:#{ENV['SPESA_HTTPS_PORT'] || 4443}/app/"
  end
end

#!/usr/bin/env ruby
# frozen_string_literal: true

# Controllo della batteria dell'A51 (Termux), da cron ogni 5 minuti.
#
#   ruby scripts/batteria.rb            legge la batteria, aggiunge una riga a batteria.log, avvisa se serve
#   ruby scripts/batteria.rb --prova    come sopra ma non scrive il log né lo stato e non manda messaggi
#   ruby scripts/batteria.rb stato      ultima lettura e ultimo avviso
#
# Crontab (da ~/spesa):
#   */5 * * * * cd ~/spesa && ruby scripts/batteria.rb >> batteria_cron.log 2>&1
#
# Avvisa il creatore del bot (primo della whitelist) con un messaggio privato:
#   - al 30% se il telefono non è in carica, e di nuovo al 15%;
#   - quando torna in carica, o risale al 50%, un solo messaggio di "tutto a posto".
# Legge il database senza passare da db.rb, per non eseguire migrazioni.
# Il log (batteria.log) ha una riga per lettura: data, percentuale, stato, alimentazione, corrente in mA, gradi.

require "fileutils"
require "json"
require "net/http"
require "sqlite3"
require "time"

module ControlloBatteria
  RADICE = File.expand_path("..", __dir__)
  SOGLIE = [30, 15].freeze      # percentuali di avviso, dalla più alta alla più bassa
  RIENTRO = 50                  # sotto carica o sopra questa percentuale l'allarme rientra
  RIGHE_LOG = 4000              # ~14 giorni a una lettura ogni 5 minuti

  module_function

  def db_path
    ENV["SPESA_DB"].to_s.empty? ? File.join(RADICE, "spesa.db") : ENV["SPESA_DB"]
  end

  def log_path
    ENV["BATTERIA_LOG"] || File.join(RADICE, "batteria.log")
  end

  def stato_path
    ENV["BATTERIA_STATO"] || File.join(File.dirname(db_path), "data", "batteria_stato.json")
  end

  def leggi_stato
    JSON.parse(File.read(stato_path))
  rescue Errno::ENOENT, JSON::ParserError
    {}
  end

  def salva_stato(stato)
    FileUtils.mkdir_p(File.dirname(stato_path))
    File.write("#{stato_path}.tmp", JSON.pretty_generate(stato))
    File.rename("#{stato_path}.tmp", stato_path)
  end

  # Lettura di termux-battery-status (Termux:API), come hash; nil se non risponde.
  def leggi_batteria
    json = ENV["BATTERIA_JSON"] || IO.popen(["timeout", "15", "termux-battery-status"], err: File::NULL, &:read)
    dati = JSON.parse(json.to_s)
    dati["percentage"] ? dati : nil
  rescue JSON::ParserError
    nil
  end

  def in_carica?(dati)
    %w[CHARGING FULL].include?(dati["status"])
  end

  def riga_log(dati)
    corrente_ma = (dati["current"].to_f / 1000).round
    [Time.now.strftime("%F %T"), dati["percentage"], dati["status"], dati["plugged"], corrente_ma, dati["temperature"]].join(",")
  end

  def scrivi_log(dati)
    righe = File.exist?(log_path) ? File.readlines(log_path, chomp: true) : []
    righe << riga_log(dati)
    File.write(log_path, "#{righe.last(RIGHE_LOG).join("\n")}\n")
  end

  # Decide cosa dire: [testo, nuovo_stato] oppure nil se non c'è niente da segnalare.
  def valuta(dati, stato)
    pct = dati["percentage"].to_i
    soglia_avvisata = stato["soglia"]
    if in_carica?(dati) || pct >= RIENTRO
      return nil unless soglia_avvisata

      motivo = in_carica?(dati) ? "è tornato in carica" : "è risalito"
      return ["🔌 A51: #{motivo} (#{pct}%).", stato.merge("soglia" => nil)]
    end

    soglia = SOGLIE.find { |s| pct <= s && (soglia_avvisata.nil? || s < soglia_avvisata) }
    return nil unless soglia

    ["🔋 A51 al #{pct}% e non in carica (#{dati["plugged"]}, #{(dati["current"].to_f / 1000).round} mA). " \
     "Controllare l'alimentatore.", stato.merge("soglia" => soglia)]
  end

  def con_db
    raise "database non trovato: #{db_path}" unless File.exist?(db_path)

    db = SQLite3::Database.new(db_path, readonly: true)
    db.busy_timeout = 10_000
    yield db
  ensure
    db&.close
  end

  def config(chiave)
    con_db { |db| db.get_first_value("SELECT value FROM config WHERE key = ?", [chiave]) }
  end

  # Messaggio privato al creatore del bot. Se non parte, resta la riga nel log.
  def avvisa(testo)
    puts "#{Time.now.strftime("%F %T")} #{testo}"
    chiave = config("environment").to_s == "production" ? "token" : "token_dev"
    token = ENV["TELEGRAM_BOT_TOKEN"] || config(chiave)
    creatore = con_db { |db| db.get_first_value("SELECT user_id FROM whitelist ORDER BY added_at LIMIT 1") }
    return false unless token && creatore

    Net::HTTP.post_form(URI("https://api.telegram.org/bot#{token}/sendMessage"),
                        "chat_id" => creatore.to_s, "text" => testo).is_a?(Net::HTTPSuccess)
  rescue StandardError => e
    # Il messaggio dell'eccezione può contenere l'indirizzo con il token: si scrive solo il tipo.
    puts "avviso Telegram non inviato: #{e.class}"
    false
  end

  def controlla(prova: false)
    dati = leggi_batteria
    return puts("#{Time.now.strftime("%F %T")} termux-battery-status non risponde") unless dati

    puts riga_log(dati) if prova
    scrivi_log(dati) unless prova
    stato = leggi_stato
    testo, nuovo = valuta(dati, stato)
    return unless testo

    if prova
      puts "[prova] avviserebbe: #{testo}"
    elsif avvisa(testo)
      salva_stato(nuovo.merge("ultimo_avviso" => Time.now.to_i))
    end
  end

  def mostra_stato
    puts "ultima riga del log: #{File.exist?(log_path) ? File.readlines(log_path).last : "(nessuna)"}"
    puts "stato avvisi: #{leggi_stato.inspect}"
  end
end

if $PROGRAM_NAME == __FILE__
  case ARGV
  in [] then ControlloBatteria.controlla
  in ["--prova"] then ControlloBatteria.controlla(prova: true)
  in ["stato"] then ControlloBatteria.mostra_stato
  else abort "uso: ruby scripts/batteria.rb [--prova | stato]"
  end
end

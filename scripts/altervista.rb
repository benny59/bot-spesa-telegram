#!/usr/bin/env ruby
# frozen_string_literal: true

# Lavori periodici dell'A51, fuori dal bot (un sito o un NAS lenti non bloccano le chat).
#
#   ruby scripts/altervista.rb collega '<link>'   una volta: link di "Aggiungi un mio dispositivo" della PWA
#   ruby scripts/altervista.rb salute             da cron ogni ora al minuto 24 (alle 23:24 fa anche la scopetta)
#   ruby scripts/altervista.rb link               da cron ogni 3 minuti: legge i link incollati su Altervista
#   ruby scripts/altervista.rb backup             da cron una volta al giorno: A51 e Altervista sul NAS
#   ruby scripts/altervista.rb nas rsync://utente@host/modulo/cartella ~/.nas_password   una volta: dove mettere le copie
#   ruby scripts/altervista.rb stato
#
# Crontab (da ~/spesa):
#   */3 * * * * cd ~/spesa && ruby scripts/altervista.rb link >> altervista.log 2>&1
#   24 * * * * cd ~/spesa && ruby scripts/altervista.rb salute >> altervista.log 2>&1
#   40 3 * * * cd ~/spesa && ruby scripts/altervista.rb backup >> altervista.log 2>&1
#
# Legge il database senza passare da db.rb, per non eseguire migrazioni.

require "fileutils"
require "json"
require "net/http"
require "sqlite3"
require "tmpdir"
require "zlib"
require_relative "../models/altervista_client"
require_relative "../models/backup_nas"
require_relative "../models/gtin"

module LavoriAltervista
  RADICE = File.expand_path("..", __dir__)
  GUASTI_PRIMA_DI_AVVISARE = 2 # un singolo errore di rete non merita un messaggio
  MINUTI_DI_TENTATIVI = 30 # poi un link di un sito noto che non si legge resta com'è

  module_function

  def db_path
    ENV["SPESA_DB"].to_s.empty? ? File.join(RADICE, "spesa.db") : ENV["SPESA_DB"]
  end

  def stato_path
    File.join(File.dirname(db_path), "data", "altervista_stato.json")
  end

  def leggi_stato
    JSON.parse(File.read(stato_path))
  rescue Errno::ENOENT, JSON::ParserError
    {}
  end

  def salva_stato(cambi)
    FileUtils.mkdir_p(File.dirname(stato_path))
    nuovo = leggi_stato.merge(cambi)
    File.write("#{stato_path}.tmp", JSON.pretty_generate(nuovo))
    File.rename("#{stato_path}.tmp", stato_path)
    nuovo
  end

  def con_db
    raise "database non trovato: #{db_path}" unless File.exist?(db_path)

    db = SQLite3::Database.new(db_path)
    db.busy_timeout = 10_000
    yield db
  ensure
    db&.close
  end

  def config(chiave)
    con_db { |db| db.get_first_value("SELECT value FROM config WHERE key = ?", [chiave]) }
  end

  def imposta(chiave, valore)
    con_db { |db| db.execute("INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)", [chiave, valore]) }
  end

  def client
    base = config("altervista_url")
    token = config("altervista_token")
    base && token ? AltervistaClient.new(base, token) : nil
  end

  def nas
    destinazione = config("nas_destinazione")
    file_password = config("nas_password_file")
    destinazione && file_password ? BackupNas.new(destinazione, file_password) : nil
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

  # Avvisa quando il sito smette di rispondere e quando torna: un messaggio per cambio di stato.
  def salute(client = self.client)
    return puts("Altervista non collegato: usare 'collega'") unless client

    prima = leggi_stato
    begin
      client.gruppi
      avvisa("✅ Altervista risponde di nuovo.") if prima["avvisato"]
      salva_stato("guasti" => 0, "avvisato" => false, "ultimo_ok" => Time.now.to_i, "errore" => nil)
      true
    rescue AltervistaClient::Errore => e
      guasti = prima["guasti"].to_i + 1
      avvisato = prima["avvisato"] || false
      if guasti >= GUASTI_PRIMA_DI_AVVISARE && !avvisato
        avvisato = avvisa("⚠️ Altervista non risponde (#{guasti} tentativi): #{e.message}")
      end
      salva_stato("guasti" => guasti, "avvisato" => avvisato, "errore" => e.message)
      false
    end
  end

  # Copia coerente del database anche mentre bot e API scrivono (non un semplice cp), più le immagini delle carte.
  def archivio_a51(cartella, adesso)
    Dir.mktmpdir do |tmp|
      copia = File.join(tmp, "spesa.db")
      con_db { |db| db.execute("VACUUM INTO ?", [copia]) }
      prova = SQLite3::Database.new(copia, readonly: true)
      esito = prova.get_first_value("PRAGMA quick_check")
      prova.close
      raise "copia del database non integra: #{esito}" unless esito == "ok"

      archivio = File.join(cartella, "a51_#{adesso}.tar.gz")
      radice = File.dirname(db_path)
      carte = Dir.exist?(File.join(radice, "data", "carte")) ? ["-C", radice, "data/carte"] : []
      system("tar", "-czf", archivio, "-C", tmp, "spesa.db", *carte, exception: true)
      archivio
    end
  end

  def backup_a51(nas, cartella, adesso)
    nas.carica(archivio_a51(cartella, adesso), "a51")
  end

  # nil se i dati non sono cambiati dall'ultima copia arrivata sul NAS.
  def backup_altervista(nas, cartella, adesso, client = self.client)
    risposta = client.esporta(leggi_stato["impronta"])
    return nil if risposta["invariato"]

    file = File.join(cartella, "altervista_#{adesso}.json.gz")
    Zlib::GzipWriter.open(file) { |gz| gz.write(JSON.generate(risposta)) }
    nas.carica(file, "altervista")
    salva_stato("impronta" => risposta.fetch("impronta"))
    file
  end

  # Le due copie sono indipendenti: se una fallisce l'altra si fa lo stesso.
  def backup(nas = self.nas, client = self.client)
    return avvisa("⚠️ Backup non eseguito: NAS non configurato.") && false unless nas

    adesso = Time.now.strftime("%Y%m%d_%H%M")
    errori = []
    Dir.mktmpdir do |cartella|
      begin
        backup_a51(nas, cartella, adesso)
        salva_stato("backup_a51" => Time.now.to_i)
      rescue StandardError => e
        errori << "A51: #{e.message}"
      end
      begin
        if client
          backup_altervista(nas, cartella, adesso, client)
          salva_stato("backup_altervista" => Time.now.to_i)
        end
      rescue StandardError => e
        errori << "Altervista: #{e.message}"
      end
    end
    avvisa("⚠️ Backup sul NAS fallito\n#{errori.join("\n")}") unless errori.empty?
    errori.empty?
  end

  # Legge i link incollati su Altervista (da lì non si esce in rete) e rimanda nome, barcode o ingredienti.
  # Un guasto del sito qui tace: lo segnala già "salute". Restituisce quanti articoli ha sistemato.
  def link(client = self.client, lettore: nil)
    return 0 unless client

    attesa = client.azione("link_attesa").fetch("articoli")
    return 0 if attesa.empty?

    lettore ||= lettore_dei_link
    attesa.count { |articolo| leggi_link(client, lettore, articolo) }
  rescue AltervistaClient::Errore => e
    puts "#{Time.now.strftime("%F %T")} link non letti: #{e.message}"
    0
  end

  # Caricato solo quando c'è qualcosa da leggere: cron passa spesso.
  def lettore_dei_link
    require_relative "../models/recipe_importer"
    RecipeImporter
  end

  def leggi_link(client, lettore, articolo)
    url = articolo["link_url"].to_s
    esito = {}
    if lettore.supports?(url)
      begin
        letto = lettore.preview(url)
        esito = { titolo: letto[:title], ingredienti: letto[:ingredients], categoria: letto[:categoria],
                  link_url: letto[:source_url], gtin: Gtin.normalizza(letto[:gtin]) }.compact
      rescue StandardError => e
        puts "#{Time.now.strftime("%F %T")} link non letto (#{url}): #{e.message}"
        return false if articolo["minuti"].to_i < MINUTI_DI_TENTATIVI
      end
    end
    client.azione("link_esito", id: articolo["id"], **esito)["ok"]
  end

  # Se la passata precedente è ancora in corso (sito lento), questa si salta.
  def una_alla_volta(nome)
    FileUtils.mkdir_p(File.dirname(stato_path))
    File.open(File.join(File.dirname(stato_path), "#{nome}.lock"), File::WRONLY | File::CREAT) do |file|
      yield if file.flock(File::LOCK_EX | File::LOCK_NB)
    end
  end

  def riepilogo
    s = leggi_stato
    quando = ->(t) { t ? Time.at(t).strftime("%d/%m %H:%M") : "mai" }
    sito = if !config("altervista_token")
             "non collegato"
           elsif s["guasti"].to_i.positive?
             "non risponde (#{s["errore"]})"
           else
             "ok"
           end
    ["Altervista: #{sito}, ultima risposta #{quando.call(s["ultimo_ok"])}",
     "Backup A51: #{quando.call(s["backup_a51"])}",
     "Backup Altervista: #{quando.call(s["backup_altervista"])}"].join("\n")
  end

  def collega(link)
    base, codice = AltervistaClient.leggi_invito(link)
    token = AltervistaClient.new(base).accetta_invito(codice)
    imposta("altervista_url", base)
    imposta("altervista_token", token)
    AltervistaClient.new(base, token).azione("gestione") # fallisce se l'invito non era del gestore
    puts "Collegato a #{base} come gestore."
  end

  def esegui(argomenti)
    case argomenti.first
    when "collega" then collega(argomenti.fetch(1))
    when "salute" then salute
    when "link" then una_alla_volta("link") { link }
    when "backup"
      riuscito = backup
      avvisa("✅ Backup sul NAS fatto.\n#{riepilogo}") if riuscito && argomenti.include?("--esito")
      riuscito
    when "nas"
      prova = BackupNas.new(argomenti.fetch(1), argomenti.fetch(2))
      prova.prepara
      imposta("nas_destinazione", argomenti.fetch(1))
      imposta("nas_password_file", File.expand_path(argomenti.fetch(2)))
      puts "NAS configurato e raggiungibile."
    when "stato" then puts riepilogo
    else
      warn "uso: ruby scripts/altervista.rb collega <link> | nas <rsync://utente@host/modulo/cartella> <file_password> | salute | link | backup | stato"
      exit 2
    end
  end
end

LavoriAltervista.esegui(ARGV) if $PROGRAM_NAME == __FILE__

#!/usr/bin/env ruby
# frozen_string_literal: true

# Copia periodica sul NAS della configurazione dell'A51 e dei database degli altri progetti.
# Il database di Spesa e Altervista li copia già `altervista.rb backup`; qui c'è il resto.
#
#   ruby scripts/backup_config.rb            fa le due copie e le carica sul NAS
#   ruby scripts/backup_config.rb --prova    le prepara in una cartella temporanea e ne elenca il contenuto, senza caricare
#
# Crontab (da ~/spesa), dopo il backup delle 03:40:
#   50 3 * * * cd ~/spesa && PATH=/data/data/com.termux/files/usr/bin:/system/bin ruby scripts/backup_config.rb >> altervista.log 2>&1
#
# Sul NAS, con la stessa rotazione di altervista.rb (14 giornaliere + 12 mensili):
#   a51_config/a51_config_AAAAMMGG_HHMM.tar.gz   configurazione, script di avvio, certificati, crontab, elenco pacchetti
#   a51_altri_db/a51_altri_db_AAAAMMGG_HHMM.tar.gz   database di architetti, daze e necrologi (copie consistenti)
#
# Il pacchetto della configurazione contiene dei segreti (.git-credentials, password del NAS, chiave di Let's Encrypt,
# credenziali Cloudflare, Wi-Fi salvati) e per scelta è in chiaro: il NAS è in LAN. Per cifrarlo basta aggiungere un
# passaggio dopo `tar` in `pacchetto_config`. Passi per rimettere in piedi un telefono nuovo: documenti/RIPRISTINO_A51.md.

require "fileutils"
require "open3"
require "sqlite3"
require "tmpdir"
require_relative "altervista"

module BackupConfig
  # Percorsi relativi alla home (quelli che non esistono si saltano).
  CONFIGURAZIONE = %w[
    .termux/boot .env dns.conf .gitconfig .git-credentials .nas_password .termux_authinfo
    .acme.sh .cloudflared .ssh/authorized_keys .ssh/config
    spesa/certs spesa/dnsmasq_spesa.conf spesa/Gemfile.lock
    start_ha.sh start_ha_background.sh status_ha.sh homeassistant_server.sh homeassistant_url.txt
    start_necrologi.sh risorse.sh system_inspection.sh
  ].freeze

  # Fuori dall'archivio: gli script di esempio di acme.sh (si reinstallano) e i log.
  ESCLUSI = %w[.acme.sh/dnsapi .acme.sh/deploy .acme.sh/notify *.log].freeze

  # Database da copiare in modo consistente (non spesa.db: lo fa già altervista.rb).
  DATABASE = %w[architetti/records.db daze/daze_history.db necrologi.db].freeze

  # Le chiavi del server SSH di Termux: senza, ogni computer vedrebbe un telefono "nuovo".
  CHIAVI_SSH_PREFISSO = "etc/ssh"

  WIFI_ANDROID = %w[
    /data/misc/apexdata/com.android.wifi/WifiConfigStore.xml
    /data/misc/wifi/WifiConfigStore.xml
  ].freeze

  module_function

  def home
    ENV["HOME"]
  end

  def prefisso
    ENV["PREFIX"] || "/data/data/com.termux/files/usr"
  end

  # Esegue un comando e restituisce l'uscita, o nil se non esiste o fallisce.
  def uscita_di(*comando)
    uscita, _errore, esito = Open3.capture3(*comando)
    esito.success? ? uscita : nil
  rescue Errno::ENOENT
    nil
  end

  def scrivi(cartella, nome, contenuto)
    return false if contenuto.nil? || contenuto.empty?

    File.write(File.join(cartella, nome), contenuto)
    true
  end

  # Copia di una cartella di sistema Android letta con root; non fa niente se non c'è root.
  # Si ferma al primo percorso che esiste. BACKUP_SENZA_ROOT=1 la salta (prove su un computer).
  def copia_con_root(cartella, nome, percorsi)
    return if ENV["BACKUP_SENZA_ROOT"]

    destinazione = File.join(cartella, nome)
    percorsi.any? do |percorso|
      uscita_di("su", "-c", "test -e #{percorso} && mkdir -p #{destinazione} && " \
                            "cp -r #{percorso} #{destinazione}/ && chown -R #{Process.uid} #{destinazione}")
    end
  end

  # Collegamenti simbolici che Termux non riesce a leggere senza root (puntano a un altro progetto):
  # restano fuori dall'archivio e se ne salva l'indirizzo in sistema/collegamenti.txt.
  def collegamenti_illeggibili(presenti)
    require "find"
    presenti.flat_map do |relativo|
      Find.find(File.join(home, relativo)).select do |percorso|
        File.symlink?(percorso) && begin
          File.readlink(percorso)
          false
        rescue SystemCallError
          true
        end
      end
    end.map { |percorso| percorso.delete_prefix("#{home}/") }
  end

  def scrivi_collegamenti(cartella, illeggibili)
    righe = illeggibili.filter_map do |relativo|
      destinazione = ENV["BACKUP_SENZA_ROOT"] ? nil : uscita_di("su", "-c", "readlink #{File.join(home, relativo)}")
      "#{relativo} -> #{destinazione ? destinazione.strip : "(non leggibile)"}"
    end
    scrivi(cartella, "collegamenti.txt", righe.join("\n") + "\n") unless righe.empty?
  end

  def info_di_sistema(tmp, illeggibili)
    cartella = File.join(tmp, "sistema")
    FileUtils.mkdir_p(cartella)
    scrivi_collegamenti(cartella, illeggibili)
    scrivi(cartella, "crontab.txt", uscita_di("crontab", "-l"))
    scrivi(cartella, "pkg.txt", uscita_di("pkg", "list-installed"))
    scrivi(cartella, "gem.txt", uscita_di("gem", "list"))
    scrivi(cartella, "ruby_versione.txt", uscita_di("ruby", "-v"))
    scrivi(cartella, "indirizzi_ip.txt", uscita_di("ip", "-4", "addr"))
    copia_con_root(cartella, "magisk_service.d", ["/data/adb/service.d"])
    copia_con_root(cartella, "magisk_post-fs-data.d", ["/data/adb/post-fs-data.d"])
    copia_con_root(cartella, "wifi", WIFI_ANDROID)
    cartella
  end

  # Pacchetto della configurazione: file dalla home + chiavi SSH di Termux + informazioni di sistema.
  def pacchetto_config(cartella, adesso)
    Dir.mktmpdir do |tmp|
      presenti = CONFIGURAZIONE.select { |p| File.exist?(File.join(home, p)) || File.symlink?(File.join(home, p)) }
      illeggibili = collegamenti_illeggibili(presenti)
      sistema = info_di_sistema(tmp, illeggibili)
      chiavi = Dir.glob(File.join(prefisso, CHIAVI_SSH_PREFISSO, "ssh_host_*"))
      archivio = File.join(cartella, "a51_config_#{adesso}.tar.gz")
      comando = ["tar", "-czf", archivio, *illeggibili.map { |r| "--exclude=#{r}" }, *ESCLUSI.map { |r| "--exclude=#{r}" }, "-C", home, *presenti, "-C", File.dirname(sistema), File.basename(sistema)]
      chiavi.each { |c| comando.push("-C", File.dirname(c), File.basename(c)) }
      _uscita, errore, esito = Open3.capture3(*comando)
      raise "tar: #{errore.lines.first.to_s.strip}" unless esito.success?

      [archivio, presenti, chiavi.size]
    end
  end

  # VACUUM INTO + quick_check: la copia è una fotografia coerente anche se il database è in uso.
  def pacchetto_db(cartella, adesso)
    Dir.mktmpdir do |tmp|
      copiati = []
      DATABASE.each do |relativo|
        origine = File.join(home, relativo)
        next unless File.size?(origine)

        destinazione = File.join(tmp, relativo.tr("/", "__"))
        db = SQLite3::Database.new(origine, readonly: true)
        db.busy_timeout = 10_000
        db.execute("VACUUM INTO ?", [destinazione])
        db.close
        prova = SQLite3::Database.new(destinazione, readonly: true)
        esito = prova.get_first_value("PRAGMA quick_check")
        prova.close
        raise "#{relativo}: copia non integra (#{esito})" unless esito == "ok"

        copiati << relativo
      end
      return nil if copiati.empty?

      archivio = File.join(cartella, "a51_altri_db_#{adesso}.tar.gz")
      _uscita, errore, esito = Open3.capture3("tar", "-czf", archivio, "-C", tmp, ".")
      raise "tar: #{errore.lines.first.to_s.strip}" unless esito.success?

      [archivio, copiati]
    end
  end

  def elenco(archivio)
    uscita_di("tar", "-tzf", archivio).to_s.lines.map(&:strip).reject { |r| r.end_with?("/") }
  end

  # Le due copie sono indipendenti: se una fallisce l'altra si fa lo stesso.
  def esegui(prova: false)
    nas = prova ? nil : LavoriAltervista.nas
    unless prova || nas
      LavoriAltervista.avvisa("⚠️ Backup configurazione non eseguito: NAS non configurato.")
      return false
    end

    adesso = Time.now.strftime("%Y%m%d_%H%M")
    errori = []
    Dir.mktmpdir do |cartella|
      begin
        archivio, presenti, chiavi = pacchetto_config(cartella, adesso)
        puts "#{File.basename(archivio)} (#{File.size(archivio) / 1024} KB): #{presenti.size} voci dalla home, #{chiavi} chiavi SSH"
        puts elenco(archivio).map { |r| "  #{r}" } if prova
        nas.carica(archivio, "a51_config") unless prova
      rescue StandardError => e
        errori << "configurazione: #{e.message}"
      end
      begin
        if (risultato = pacchetto_db(cartella, adesso))
          archivio, copiati = risultato
          puts "#{File.basename(archivio)} (#{File.size(archivio) / 1024} KB): #{copiati.join(", ")}"
          nas.carica(archivio, "a51_altri_db") unless prova
        end
      rescue StandardError => e
        errori << "database: #{e.message}"
      end
    end
    if errori.empty?
      LavoriAltervista.salva_stato("backup_config" => Time.now.to_i) unless prova
    else
      errori.each { |e| puts "ERRORE #{e}" }
      LavoriAltervista.avvisa("⚠️ Backup della configurazione sul NAS fallito\n#{errori.join("\n")}") unless prova
    end
    errori.empty?
  end
end

if $PROGRAM_NAME == __FILE__
  case ARGV
  in [] then exit(BackupConfig.esegui ? 0 : 1)
  in ["--prova"] then exit(BackupConfig.esegui(prova: true) ? 0 : 1)
  else abort "uso: ruby scripts/backup_config.rb [--prova]"
  end
end

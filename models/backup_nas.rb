# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"
require "uri"

# Copie a rotazione su una cartella del NAS, con il server rsync del NAS (utente limitato, con password).
# Il traffico passa dentro Tailscale. Sul telefono: pkg install rsync.
class BackupNas
  Errore = Class.new(StandardError)

  GIORNALIERE = 14
  MENSILI = 12
  DATA_NEL_NOME = /_(\d{6})\d{2}_\d{4}\./.freeze # nome_AAAAMMGG_HHMM.ext

  # Nomi da cancellare: restano le ultime `giornaliere` copie e la prima di ciascuno degli ultimi `mensili` mesi.
  # La rotazione conta le copie, non i giorni: se non se ne fanno di nuove, le vecchie non spariscono.
  def self.da_cancellare(nomi, giornaliere: GIORNALIERE, mensili: MENSILI)
    copie = nomi.grep(DATA_NEL_NOME).sort
    prime_del_mese = copie.group_by { |n| n[DATA_NEL_NOME, 1] }.sort.last(mensili).map { |_mese, lista| lista.first }
    copie - copie.last(giornaliere) - prime_del_mese
  end

  # destinazione: "rsync://utente@host/modulo/cartella"; file_password: la password sola, permessi 600.
  def initialize(destinazione, file_password)
    uri = URI.parse(destinazione)
    modulo, cartella = uri.path.to_s.sub(%r{\A/}, "").split("/", 2)
    raise Errore, "destinazione non valida: serve rsync://utente@host/modulo/cartella" unless uri.scheme == "rsync" && uri.user && modulo

    @modulo = "rsync://#{uri.user}@#{uri.host}:#{uri.port || 873}/#{modulo}/"
    @cartella = cartella.to_s.chomp("/")
    @file_password = File.expand_path(file_password)
  end

  # rsync scrive con un nome provvisorio e rinomina solo a copia completa e verificata.
  def carica(file, sotto)
    invia(sotto) { |dir| FileUtils.cp(file, dir) }
    ruota(sotto)
  end

  # Verifica l'accesso e crea la cartella delle copie.
  def prepara
    invia
  end

  def elenco(sotto)
    rsync("--list-only", remota(sotto)).lines.filter_map { |riga| riga.split.last if riga.start_with?("-") }
  end

  private

  # Si ricostruisce in locale il percorso: così anche i vecchi rsync dei NAS creano le cartelle mancanti.
  def invia(sotto = nil)
    Dir.mktmpdir do |tmp|
      dir = File.join(tmp, *[@cartella, sotto].compact.reject(&:empty?))
      FileUtils.mkdir_p(dir)
      yield dir if block_given?
      rsync("-r", "#{tmp}/", @modulo)
    end
  end

  def remota(sotto)
    "#{@modulo}#{[@cartella, sotto].reject(&:empty?).join("/")}/"
  end

  # Da una cartella vuota, --delete tocca solo i file inclusi: le altre copie restano.
  def ruota(sotto)
    vecchie = self.class.da_cancellare(elenco(sotto))
    return if vecchie.empty?

    Dir.mktmpdir do |vuota|
      rsync("-r", "--delete", *vecchie.map { |n| "--include=/#{n}" }, "--exclude=*", "#{vuota}/", remota(sotto))
    end
  end

  def rsync(*argomenti)
    uscita, errore, esito = Open3.capture3("rsync", "--password-file=#{@file_password}",
                                           "--contimeout=20", "--timeout=120", *argomenti)
    raise Errore, "NAS: #{errore.strip.lines.first.to_s.strip}" unless esito.success?

    uscita
  rescue Errno::ENOENT
    raise Errore, "rsync non installato"
  end
end

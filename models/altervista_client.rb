# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"
require "uri"

# Chiamate al server "La Spesa" su Altervista (versione light, PHP).
# Altervista non può chiamare l'esterno: è sempre l'A51 a interrogarlo.
# Il piano è gratuito: poche richieste, niente ripetizioni automatiche.
class AltervistaClient
  class Errore < StandardError
    # stato: codice HTTP se il server ha risposto (nil se non raggiungibile); motivo: la sua spiegazione
    attr_reader :stato, :motivo

    def initialize(messaggio = nil, stato: nil, motivo: nil)
      super(messaggio)
      @stato = stato
      @motivo = motivo
    end
  end

  VERBI = { "GET" => Net::HTTP::Get, "POST" => Net::HTTP::Post, "PATCH" => Net::HTTP::Patch, "DELETE" => Net::HTTP::Delete }.freeze

  attr_reader :base

  # Da "https://sito/spesa/app/#invito=abc" (menu "Aggiungi un mio dispositivo") a [base, codice].
  def self.leggi_invito(link)
    base, codice = link.to_s.strip.split("#invito=", 2)
    unless codice.to_s.match?(/\A[a-f0-9]{32}\z/) && base.to_s.start_with?("http")
      raise Errore, "link d'invito non riconosciuto"
    end

    [base.sub(%r{app/?\z}, ""), codice]
  end

  def initialize(base, token = nil, attesa: 15)
    @base = base.end_with?("/") ? base : "#{base}/"
    @token = token
    @attesa = attesa
  end

  # Consuma l'invito e restituisce il token di questo "dispositivo".
  def accetta_invito(codice, nome = nil)
    azione("invito_accetta", **{ codice: codice, nome: nome }.compact).fetch("token")
  end

  # Le stesse rotte del server del bot, imitate da rest.php: GET e DELETE con i parametri nell'indirizzo.
  def rotta(verbo, percorso, parametri = {})
    uri = URI.join(@base, "rest.php")
    in_indirizzo = %w[GET DELETE].include?(verbo)
    uri.query = URI.encode_www_form({ _r: percorso }.merge(in_indirizzo ? parametri : {}))
    richiesta = VERBI.fetch(verbo).new(uri)
    unless in_indirizzo
      richiesta["Content-Type"] = "application/json"
      richiesta.body = JSON.generate(parametri)
    end
    invia(richiesta)
  end

  # Richiesta leggera e autenticata: verifica che PHP e MySQL rispondano.
  # È anche la richiesta che fa scattare la scopetta notturna "pigra" del server.
  def gruppi
    uri = URI.join(@base, "rest.php")
    uri.query = URI.encode_www_form(_r: "/gruppi")
    invia(Net::HTTP::Get.new(uri))
  end

  # Copia di tutti i dati; con l'impronta dell'ultima copia il server risponde solo "invariato".
  def esporta(impronta = nil)
    azione("esporta", impronta: impronta.to_s)
  end

  def azione(nome, **parametri)
    richiesta = Net::HTTP::Post.new(URI.join(@base, "api.php"))
    richiesta["Content-Type"] = "application/json"
    richiesta.body = JSON.generate(parametri.merge(azione: nome))
    invia(richiesta)
  end

  private

  def invia(richiesta)
    richiesta["X-Token"] = @token if @token
    richiesta["User-Agent"] = "bot-spesa"
    uri = richiesta.uri
    opzioni = { use_ssl: uri.scheme == "https", open_timeout: @attesa, read_timeout: @attesa }
    opzioni[:cert_store] = archivio_certificati if opzioni[:use_ssl]
    risposta = Net::HTTP.start(uri.host, uri.port, **opzioni) { |http| http.request(richiesta) }
    dati = JSON.parse(risposta.body.to_s)
    return dati if risposta.is_a?(Net::HTTPSuccess)

    motivo = dati.is_a?(Hash) ? (dati["errore"] || dati["error"]) : nil
    raise Errore.new("HTTP #{risposta.code}#{": #{motivo}" if motivo}", stato: risposta.code.to_i, motivo: motivo)
  rescue JSON::ParserError
    raise Errore, "risposta non valida (HTTP #{risposta&.code})"
  rescue SystemCallError, IOError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError => e
    raise Errore, "non raggiungibile: #{e.class}"
  end

  # Con OpenSSL recenti (Termux) l'archivio predefinito di Ruby può pretendere le CRL e rifiutare certificati
  # validi ("unable to get certificate CRL"). Questo verifica comunque catena, scadenza e nome del sito.
  def archivio_certificati
    OpenSSL::X509::Store.new.tap(&:set_default_paths)
  end
end

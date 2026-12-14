# frozen_string_literal: true

require "cgi"
require_relative "../db"
require_relative "altervista_client"
require_relative "group_manager"

# Ponte verso i gruppi che vivono su Altervista ("esterni"). Il gruppo locale resta solo come voce di rubrica
# (nome, chat Telegram, membri): articoli, spunte e pause stanno sul server esterno, chiamato a nome di chi scrive.
module Ponte
  # Gli id degli articoli esterni si spostano di tanto: così non si confondono con quelli locali. Deve restare
  # sotto il miliardo, lo scarto con cui la PWA (fonti.js) distingue il secondo server.
  SCARTO = 500_000_000
  ATTESA = 6 # secondi: il bot gestisce un messaggio alla volta

  # Messaggio da mostrare a chi ha fatto la richiesta.
  class Errore < StandardError
    attr_reader :stato

    def initialize(messaggio, stato = 502)
      super(messaggio)
      @stato = stato
    end
  end

  DB.execute("CREATE TABLE IF NOT EXISTS ponte_gruppi (gruppo_id INTEGER PRIMARY KEY, remoto_id INTEGER NOT NULL)")
  DB.execute("CREATE TABLE IF NOT EXISTS ponte_utenti (user_id INTEGER PRIMARY KEY, remoto_id INTEGER, token TEXT NOT NULL)")

  module_function

  # Id del gruppo su Altervista, nil se il gruppo è locale.
  def remoto(gruppo_id)
    return nil if gruppo_id.to_i.zero?

    DB.get_first_value("SELECT remoto_id FROM ponte_gruppi WHERE gruppo_id = ?", [gruppo_id.to_i])
  end

  def esterno?(gruppo_id) = !remoto(gruppo_id).nil?

  def articolo_esterno?(item_id) = item_id.to_i >= SCARTO

  def base_url = DB.get_first_value("SELECT value FROM config WHERE key = 'altervista_url'")

  def chiama(user_id, verbo, percorso, parametri = {})
    token = DB.get_first_value("SELECT token FROM ponte_utenti WHERE user_id = ?", [user_id.to_i])
    raise Errore.new("Non sei ancora collegato a questo gruppo: chiedi al creatore del bot.", 403) unless token
    raise Errore.new("Server esterno non configurato.", 503) unless base_url

    AltervistaClient.new(base_url, token, attesa: ATTESA).rotta(verbo, percorso, parametri)
  rescue AltervistaClient::Errore => e
    warn "[PONTE] #{verbo} #{percorso}: #{e.message}"
    # I motivi dati dal server (es. "In questo gruppo sei in pausa") sono già scritti per l'utente.
    raise Errore.new(e.motivo, e.stato) if e.motivo && e.stato < 500

    raise Errore.new("Il server esterno non risponde: riprova più tardi.")
  end

  # Articoli della lista, con i campi che usa il bot.
  def lista(user_id, gruppo_id)
    chiama(user_id, "GET", "/lista", { gruppo_id: remoto(gruppo_id), topic_id: 0 }).map { |voce| riga(voce, gruppo_id) }
  end

  def riga(voce, gruppo_id)
    voce.merge(
      "id" => voce["id"] + SCARTO, "gruppo_id" => gruppo_id.to_i, "topic_id" => 0,
      # le categorie di Altervista hanno altri id: l'ordine lo ha già dato il server
      "categoria_id" => nil,
      "deleted" => voce["deleted"] ? 1 : 0, "disponibile" => voce["disponibile"] ? 1 : 0, "ha_foto" => 0,
      "autore_init" => voce["user_initials"].to_s.empty? ? nil : voce["user_initials"],
      "buyer_init" => voce["buyer_initials"].to_s.empty? ? nil : voce["buyer_initials"]
    )
  end

  def aggiungi(user_id, gruppo_id, testo)
    chiama(user_id, "POST", "/lista", { gruppo_id: remoto(gruppo_id), topic_id: 0, nome: testo, split_items: true })
  end

  def inverti_comprato(user_id, gruppo_id, item_id, voluto = nil)
    parametri = { gruppo_id: remoto(gruppo_id), comprato: voluto }.compact
    chiama(user_id, "PATCH", "/lista/#{item_id - SCARTO}/toggle", parametri)
  end

  def cancella(user_id, item_id) = chiama(user_id, "DELETE", "/lista/#{item_id - SCARTO}")

  def ripristina(user_id, item_id) = chiama(user_id, "POST", "/lista/#{item_id - SCARTO}/restore")

  def disponibile(user_id, item_id, valore)
    chiama(user_id, "PATCH", "/lista/#{item_id - SCARTO}/disponibile", { disponibile: valore })
  end

  def scopetta(user_id, gruppo_id)
    chiama(user_id, "DELETE", "/lista/comprati", { gruppo_id: remoto(gruppo_id), topic_id: 0 })
  end

  # Le richieste dell'app e della PWA all'A51 che riguardano un gruppo esterno. Il server PHP imita le stesse
  # rotte: si traducono solo id e utente.
  module Api
    INOLTRATE = [
      ["GET", %r{\A/(lista|categorie)\z}],
      ["POST", %r{\A/lista\z}],
      ["PATCH", %r{\A/lista/\d+(/(toggle|disponibile|oggi))?\z}],
      ["DELETE", %r{\A/lista/(comprati|\d+(/rimuovi)?)\z}],
      ["POST", %r{\A/lista/\d+/restore\z}]
    ].freeze
    # Restano locali anche per un gruppo esterno: non toccano gli articoli.
    LOCALI = %r{\A/(carte|gruppi|topics|prodotti|promemoria|import|admin|utente|me)\b}

    module_function

    # nil se la richiesta è locale, altrimenti [stato, risposta, notifica al gruppo o nil].
    def gestisci(verbo, percorso, query, corpo)
      return nil if percorso.match?(LOCALI)

      articolo = percorso[%r{\A/(?:lista|foto|checklist)/(\d+)}, 1].to_i
      gruppo = (corpo["gruppo_id"] || query["gruppo_id"]).to_i
      spostati = (Array(corpo["item_ids"]) + Array(corpo["ids"])).any? { |id| Ponte.articolo_esterno?(id) }
      return nil unless Ponte.articolo_esterno?(articolo) || Ponte.esterno?(gruppo) || spostati

      unless !spostati && INOLTRATE.any? { |v, modello| v == verbo && percorso.match?(modello) }
        raise Errore.new("Funzione non ancora disponibile per questo gruppo.", 501)
      end

      inoltra(verbo, percorso, query.merge(corpo), gruppo, articolo)
    rescue Errore => e
      [e.stato, { error: e.message }, nil]
    end

    def inoltra(verbo, percorso, parametri, gruppo, articolo)
      user_id = parametri["user_id"].to_i
      if Ponte.esterno?(gruppo)
        raise Errore.new("Liste aggiuntive non ancora disponibili per questo gruppo.", 501) if parametri["topic_id"].to_i != 0
      elsif !gruppo.zero?
        raise Errore.new("articolo e gruppo non corrispondono", 404)
      end

      invio = parametri.reject { |k, _| %w[user_id picture_id picture_file_name foto_url].include?(k) }
      invio["gruppo_id"] = Ponte.remoto(gruppo) unless gruppo.zero?
      rotta = Ponte.articolo_esterno?(articolo) ? percorso.sub(articolo.to_s, (articolo - SCARTO).to_s) : percorso

      avvisare = gruppo != 0 && user_id != 0 && GroupManager.notifiche_operazioni_abilitate?(gruppo)
      # il nome va letto prima: dopo la cancellazione definitiva non c'è più
      nome = nome_articolo(user_id, gruppo, articolo) if avvisare && Ponte.articolo_esterno?(articolo)

      risposta = Ponte.chiama(user_id, verbo, rotta, invio)
      avviso = avvisare ? notifica(verbo, percorso, parametri, user_id, nome) : nil
      [verbo == "POST" && percorso == "/lista" ? 201 : 200, traduci(risposta, gruppo), avviso && [gruppo, 0, avviso]]
    end

    def traduci(risposta, gruppo)
      case risposta
      when Array
        risposta.map do |voce|
          voce.key?("gruppo_id") ? voce.merge("id" => voce["id"] + SCARTO, "gruppo_id" => gruppo, "topic_id" => 0) : voce
        end
      when Hash
        risposta.to_h do |chiave, valore|
          %w[item_ids esistenti].include?(chiave) ? [chiave, valore.map { |id| id + SCARTO }] : [chiave, valore]
        end
      else
        risposta
      end
    end

    def nome_articolo(user_id, gruppo, articolo)
      Ponte.lista(user_id, gruppo).find { |voce| voce["id"] == articolo }&.fetch("nome")
    end

    def notifica(verbo, percorso, parametri, user_id, nome)
      utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || "Utente"
      if verbo == "POST" && percorso == "/lista"
        testo = parametri["items"].is_a?(Array) ? "#{parametri["items"].size} ingredienti" : parametri["nome"].to_s
        return "➕ <b>#{utente}</b> ha aggiunto: #{CGI.escapeHTML(testo)}"
      end
      return nil unless nome

      azione = case
               when percorso.end_with?("/restore") then "rimesso_in_lista"
               when percorso.end_with?("/rimuovi") then "rimosso_dalla_lista"
               when verbo == "DELETE" then "soft_delete"
               when percorso.end_with?("/disponibile")
                 parametri["disponibile"].to_s == "false" ? "non_disponibile" : "disponibile"
               end
      azione && DataManager.build_item_action_message(utente, nome, azione)
    end
  end
end

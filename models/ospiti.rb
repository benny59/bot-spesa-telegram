# frozen_string_literal: true

require_relative "../db"
require_relative "whitelist"
require_relative "pwa_link"

# Ospiti: persone senza rapporti col bot Telegram che il Creatore aggiunge a un gruppo. Hanno un id sintetico, una riga in
# whitelist (così funzionano token e API come per tutti) e una membership nel gruppo. Entrano con un link/PIN che il Creatore
# consegna a mano. La "pausa" toglie la membership: la persona non vede più il gruppo, ma l'app resta collegata.
module Ospiti
  # Id sopra i 2,1 miliardi (gli id Telegram di oggi arrivano a ~8 miliardi, ma non in questa fascia di uso familiare) e sotto
  # 2^31: l'app Android memorizza l'id come intero a 32 bit. Positivi, perché diversi controlli trattano <= 0 come "nessun utente".
  PRIMO_ID = 2_100_000_000
  ULTIMO_ID = 2_147_483_647
  VALIDITA_PIN = 60 # minuti
  NOME_VALIDO = /\A[\p{L}\p{N} .'-]{1,30}\z/

  class Errore < StandardError; end

  module_function

  def ospite?(user_id)
    id = user_id.to_i
    id >= PRIMO_ID && !DB.get_first_value("SELECT 1 FROM ospiti WHERE user_id = ?", [id]).nil?
  end

  def pulisci(nome)
    nome = nome.to_s.gsub(/\s+/, " ").strip
    raise Errore, "Scrivi il nome: /ospite Nome" if nome.empty?
    raise Errore, "Il nome può avere lettere, numeri, spazi, punto, apostrofo e trattino (massimo 30 caratteri)." unless nome.match?(NOME_VALIDO)

    nome
  end

  def trova(nome) = DB.get_first_value("SELECT user_id FROM ospiti WHERE LOWER(nome) = LOWER(?)", [nome])

  def nuovo_id
    ultimo = DB.get_first_value(
      "SELECT MAX(id) FROM (SELECT user_id AS id FROM ospiti UNION ALL SELECT user_id FROM whitelist UNION ALL SELECT user_id FROM user_names)
       WHERE id BETWEEN ? AND ?", [PRIMO_ID, ULTIMO_ID] # gli id Telegram reali oltre 2^31 (es. 6149752672) non contano
    )
    id = (ultimo || PRIMO_ID - 1) + 1
    raise Errore, "Id per gli ospiti esauriti." if id > ULTIMO_ID

    id
  end

  # Aggiunge (o riammette) l'ospite al gruppo e prepara un PIN. Ritorna { user_id:, nome:, nuovo:, pin: }.
  def aggiungi(nome, gruppo_id, creato_da)
    nome = pulisci(nome)
    raise Errore, "Gruppo inesistente." unless DB.get_first_value("SELECT 1 FROM gruppi WHERE id = ?", [gruppo_id])

    id = trova(nome)
    nome = DB.get_first_value("SELECT nome FROM ospiti WHERE user_id = ?", [id]) if id # sempre il nome com'è stato salvato
    if id.nil? && DB.get_first_value("SELECT 1 FROM user_names WHERE LOWER(first_name) = LOWER(?)", [nome])
      raise Errore, "C'è già una persona che si chiama #{nome}: aggiungi un cognome o un'iniziale per distinguerli."
    end

    nuovo = false
    DB.transaction do
      if id.nil?
        id = nuovo_id
        Whitelist.add_user(id, nil, nome)
        Whitelist.ensure_user_name(id, nome)
        DB.execute("INSERT INTO ospiti (user_id, nome, creato_da) VALUES (?, ?, ?)", [id, nome, creato_da])
        nuovo = true
      end
      DB.execute("INSERT OR IGNORE INTO memberships (user_id, gruppo_id) VALUES (?, ?)", [id, gruppo_id])
    end
    { user_id: id, nome: nome, nuovo: nuovo, pin: PwaLink.crea_pin(id, nome, valido_minuti: VALIDITA_PIN) }
  end

  # Pausa: l'ospite non vede più il gruppo (la sua app e gli altri gruppi restano com'erano). Ritorna true se c'era.
  def metti_in_pausa(nome, gruppo_id)
    id = trova(pulisci(nome)) or raise Errore, "Non trovo un ospite che si chiama #{nome.to_s.strip}."
    DB.execute("DELETE FROM memberships WHERE user_id = ? AND gruppo_id = ?", [id, gruppo_id])
    DB.changes.positive?
  end

  # Un ospite per riga, con i gruppi in cui è e quanti dispositivi ha collegato. gruppo_id: solo quelli di quel gruppo.
  def elenco(gruppo_id = nil)
    righe = DB.execute("SELECT user_id, nome FROM ospiti ORDER BY nome")
    righe.filter_map do |o|
      gruppi = DB.execute("SELECT g.id, g.nome FROM memberships m JOIN gruppi g ON g.id = m.gruppo_id WHERE m.user_id = ? ORDER BY g.nome", [o["user_id"]])
      next if gruppo_id && gruppi.none? { |g| g["id"] == gruppo_id }

      dispositivi = DB.execute("SELECT ultimo_uso FROM api_tokens WHERE user_id = ? AND revocato = 0", [o["user_id"]])
      { user_id: o["user_id"], nome: o["nome"], gruppi: gruppi.map { |g| g["nome"] }, gruppi_id: gruppi.map { |g| g["id"] },
        dispositivi: dispositivi.size, ultimo_uso: dispositivi.map { |d| d["ultimo_uso"].to_s }.max.to_s }
    end
  end
end

# frozen_string_literal: true

require "digest"
require "securerandom"
require_relative "../db"

# Token personali dell'API: uno per dispositivo di ogni utente (al posto del token unico per tutti).
# Nel database resta solo l'impronta SHA-256: il token in chiaro esiste una volta sola, nella risposta che lo emette.
module ApiToken
  PREFISSO = "spt_"
  AGGIORNA_USO_OGNI = 300 # secondi: evita una scrittura su SQLite a ogni richiesta

  module_function

  def impronta(token) = Digest::SHA256.hexdigest(token.to_s)

  def emetti(user_id, dispositivo = "")
    token = "#{PREFISSO}#{SecureRandom.hex(24)}"
    DB.execute("INSERT INTO api_tokens (user_id, dispositivo, impronta) VALUES (?, ?, ?)",
               [user_id.to_i, dispositivo.to_s.strip[0, 60], impronta(token)])
    token
  end

  # Ritorna { "id", "user_id" } se il token è valido, l'utente è ancora nella whitelist e non è revocato.
  def risolvi(token)
    return nil unless token.to_s.start_with?(PREFISSO)

    riga = DB.get_first_row(
      "SELECT t.id, t.user_id, t.ultimo_uso, strftime('%s','now') - COALESCE(strftime('%s', t.ultimo_uso), 0) AS fermo
       FROM api_tokens t JOIN whitelist w ON w.user_id = t.user_id
       WHERE t.impronta = ? AND t.revocato = 0", [impronta(token)]
    )
    return nil unless riga

    DB.execute("UPDATE api_tokens SET ultimo_uso = datetime('now') WHERE id = ?", [riga["id"]]) if riga["fermo"].to_i >= AGGIORNA_USO_OGNI
    { "id" => riga["id"], "user_id" => riga["user_id"] }
  end

  def elenca(user_id)
    DB.execute("SELECT id, dispositivo, creato_il, ultimo_uso, revocato FROM api_tokens WHERE user_id = ? ORDER BY id", [user_id.to_i])
  end

  # user_id: così un utente può revocare solo i propri.
  def revoca(id, user_id)
    DB.execute("UPDATE api_tokens SET revocato = 1 WHERE id = ? AND user_id = ?", [id.to_i, user_id.to_i])
    DB.changes.positive?
  end
end

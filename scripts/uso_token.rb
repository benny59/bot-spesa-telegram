#!/usr/bin/env ruby
# frozen_string_literal: true

# Chi usa ancora il token unico (o quello del bot) e chi è stato respinto; poi i dispositivi con token personale.
#   ruby scripts/uso_token.rb
require_relative "../models/api_token"

def tabella(titolo, righe, colonne)
  puts "\n#{titolo}"
  return puts("  (nessuno)") if righe.empty?

  righe.each { |r| puts "  " + colonne.map { |c| r[c].to_s }.join("  ") }
end

acc = ApiToken.accessi_senza_token_personale
nomi = DB.execute("SELECT user_id, first_name FROM user_names").to_h { |r| [r["user_id"], r["first_name"]] }
acc.each { |r| r["chi"] = r["user_id"].zero? ? "-" : "#{r['user_id']} (#{nomi[r['user_id']] || '?'})" }

tabella("TOKEN UNICO: dispositivi non ancora migrati (ultimo uso, volte, utente dichiarato, app)",
        acc.select { |r| r["tipo"] == "unico" }, %w[ultimo_uso conteggio chi agente])
tabella("TOKEN DEL BOT usato come token API (da chiudere subito)",
        acc.select { |r| r["tipo"] == "bot" }, %w[ultimo_uso conteggio chi agente])
tabella("RIFIUTATI (401) per indirizzo", acc.select { |r| r["tipo"] == "rifiutato" }.first(15), %w[ultimo_uso conteggio ultimo_ip])

personali = DB.execute("SELECT t.id, t.user_id, t.dispositivo, t.creato_il, t.ultimo_uso, t.revocato FROM api_tokens t ORDER BY t.user_id, t.id")
personali.each { |r| r["chi"] = "#{r['user_id']} (#{nomi[r['user_id']] || '?'})"; r["stato"] = r["revocato"] == 1 ? "REVOCATO" : "attivo" }
tabella("TOKEN PERSONALI (id, utente, dispositivo, ultimo uso, stato)", personali, %w[id chi dispositivo ultimo_uso stato])

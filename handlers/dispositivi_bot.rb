# frozen_string_literal: true

require "cgi"
require "time"
require_relative "../models/api_token"
require_relative "../models/whitelist"
require_relative "../models/ospiti"

# /dispositivi: gli accessi personali di app e PWA di chi scrive, con il tasto per revocarli.
# Per il Creatore, /dispositivi tutti riassume chi ha già il token personale e chi usa ancora quello condiviso.
module DispositiviBot
  module_function

  def quando(testo)
    return "mai" if testo.to_s.empty?

    Time.parse("#{testo} UTC").localtime.strftime("%d/%m %H:%M")
  rescue ArgumentError
    testo.to_s
  end

  def esc(testo) = CGI.escapeHTML(testo.to_s)

  # [testo HTML, [[etichetta, callback_data], ...]]
  def pannello(user_id)
    attivi = ApiToken.elenca(user_id).reject { |t| t["revocato"] == 1 }
    righe = attivi.map do |t|
      nome = t["dispositivo"].to_s.empty? ? "dispositivo" : t["dispositivo"]
      "• <b>#{esc(nome)}</b> (n. #{t['id']}): collegato il #{quando(t['creato_il'])}, ultimo uso #{quando(t['ultimo_uso'])}"
    end
    ancora = DB.get_first_row("SELECT MAX(ultimo_uso) AS u FROM api_accessi WHERE tipo IN ('unico','bot') AND user_id = ?", [user_id.to_i])
    testo = +"📱 <b>I tuoi dispositivi</b>\n\n"
    testo << (righe.empty? ? "Nessun dispositivo con accesso personale.\n" : "#{righe.join("\n")}\n")
    testo << "\n⚠️ Un dispositivo usa ancora l'accesso condiviso (ultimo uso #{quando(ancora['u'])}): si aggiorna da solo aprendo l'app.\n" if ancora && ancora["u"]
    testo << "\nPer revocare un dispositivo premi il suo tasto: dovrà ricollegarsi con /pwa o /collegaapp." unless righe.empty?
    tasti = attivi.map { |t| ["🚫 Revoca n. #{t['id']}", "disp_revoca:#{t['id']}"] }
    [testo, tasti]
  end

  def riepilogo_creatore
    nomi = DB.execute("SELECT user_id, first_name FROM user_names").to_h { |r| [r["user_id"], r["first_name"]] }
    nome = ->(id) { id.to_i.zero? ? "utente non indicato" : "#{nomi[id] || 'sconosciuto'}#{Ospiti.ospite?(id) ? ' [ospite]' : " (#{id})"}" }
    personali = DB.execute("SELECT user_id, COUNT(*) AS n, MAX(ultimo_uso) AS u FROM api_tokens WHERE revocato = 0 GROUP BY user_id")
    testo = +"🔐 <b>Accessi all'API</b>\n\n<b>Con token personale</b>\n"
    testo << (personali.empty? ? "nessuno\n" : personali.map { |r| "• #{esc(nome.call(r['user_id']))}: #{r['n']} dispositivo/i, ultimo uso #{quando(r['u'])}" }.join("\n") + "\n")
    accessi = ApiToken.accessi_senza_token_personale
    unici = accessi.select { |r| r["tipo"] == "unico" }
    testo << "\n<b>Ancora col token condiviso</b>\n"
    testo << (unici.empty? ? "nessuno ✅\n" : unici.map { |r| "• #{esc(nome.call(r['user_id']))}, #{esc(r['agente'].to_s[0, 30])}: ultimo uso #{quando(r['ultimo_uso'])}" }.join("\n") + "\n")
    bot = accessi.select { |r| r["tipo"] == "bot" }
    testo << "\n⚠️ Qualcuno ha usato il token del bot come token API (ultimo uso #{quando(bot.map { |r| r['ultimo_uso'] }.max)}).\n" unless bot.empty?
    rifiutati = accessi.select { |r| r["tipo"] == "rifiutato" }
    testo << "\n<b>Respinti (401)</b>: #{rifiutati.size} indirizzi, #{rifiutati.sum { |r| r['conteggio'] }} richieste, ultimo #{quando(rifiutati.map { |r| r['ultimo_uso'] }.max)}\n" unless rifiutati.empty?
    testo
  end

  def tastiera(tasti)
    return nil if tasti.empty?

    Telegram::Bot::Types::InlineKeyboardMarkup.new(
      inline_keyboard: tasti.map { |etichetta, dati| [Telegram::Bot::Types::InlineKeyboardButton.new(text: etichetta, callback_data: dati)] }
    )
  end

  # Sempre in privato: i dettagli dei dispositivi non vanno in un gruppo.
  def comando(bot, user_id, argomento = "")
    if argomento.to_s.strip.downcase == "tutti"
      return bot.api.send_message(chat_id: user_id, text: "Solo il Creatore può vedere il riepilogo di tutti.") unless Whitelist.is_creator?(user_id)

      return bot.api.send_message(chat_id: user_id, text: riepilogo_creatore, parse_mode: "HTML")
    end

    testo, tasti = pannello(user_id)
    bot.api.send_message(chat_id: user_id, text: testo, parse_mode: "HTML", reply_markup: tastiera(tasti))
  end

  # Ritorna true se il callback è di questo modulo.
  def callback(bot, callback)
    return false unless callback.data.to_s =~ /\Adisp_revoca:(\d+)\z/

    id = Regexp.last_match(1).to_i
    utente = callback.from.id
    revocato = ApiToken.revoca(id, utente) # solo i propri
    testo, tasti = pannello(utente)
    bot.api.edit_message_text(
      chat_id: callback.message.chat.id, message_id: callback.message.message_id,
      text: (revocato ? "✅ Dispositivo n. #{id} revocato.\n\n" : "") + testo,
      parse_mode: "HTML", reply_markup: tastiera(tasti)
    )
    true
  end
end

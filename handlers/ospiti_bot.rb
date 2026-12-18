# frozen_string_literal: true

require "cgi"
require "time"
require_relative "../models/ospiti"
require_relative "../models/group_manager"

# /ospite Nome, /pausa Nome, /ospiti: il Creatore aggiunge al gruppo una persona senza Telegram, la mette in pausa, vede chi c'è.
# Il link col PIN va sempre in privato al Creatore (che lo gira alla persona): nel gruppo non compare mai.
module OspitiBot
  module_function

  def esc(testo) = CGI.escapeHTML(testo.to_s)

  def quando(testo)
    return "mai aperta" if testo.to_s.empty?

    Time.parse("#{testo} UTC").localtime.strftime("%d/%m %H:%M")
  rescue ArgumentError
    testo.to_s
  end

  def comando(bot, context, msg, nome_comando, argomento)
    u_id = msg.from.id
    c_id = msg.chat.id
    t_id = context.config["topic_id"].to_i
    rispondi = lambda do |testo|
      bot.api.send_message(chat_id: c_id, message_thread_id: (t_id.positive? && context.group_chat? ? t_id : nil), text: testo, parse_mode: "HTML")
    end
    return rispondi.call("⛔ Solo il Creatore può gestire gli ospiti.") unless Whitelist.is_creator?(u_id)

    gruppo = context.group_chat? ? GroupManager.find_by_chat_id(c_id) : nil
    return scegli_contatto(bot, c_id) if nome_comando == "ospite" && !context.group_chat? && argomento.to_s.strip.empty?

    case nome_comando
    when "ospiti" then rispondi.call(elenco(gruppo))
    when "pausa" then pausa(bot, rispondi, context, gruppo, argomento)
    else aggiungi(bot, rispondi, context, gruppo, u_id, argomento)
    end
  rescue Ospiti::Errore => e
    rispondi.call("⚠️ #{esc(e.message)}")
  end

  # Chat privata: un tasto apre la rubrica di Telegram e il bot riceve l'id della persona scelta (anche se non ha mai scritto al bot).
  def scegli_contatto(bot, c_id)
    tasto = Telegram::Bot::Types::KeyboardButton.new(
      text: "👤 Scegli la persona",
      request_users: Telegram::Bot::Types::KeyboardButtonRequestUsers.new(request_id: 1, user_is_bot: false, max_quantity: 1, request_name: true)
    )
    bot.api.send_message(
      chat_id: c_id,
      text: "Scegli la persona dalla rubrica: la registro come ospite, poi la assegni ai gruppi dalla PWA rossa (menu → Ospiti).",
      reply_markup: Telegram::Bot::Types::ReplyKeyboardMarkup.new(keyboard: [[tasto]], resize_keyboard: true, one_time_keyboard: true)
    )
  end

  # Risposta al tasto di scegli_contatto (messaggio users_shared): solo il Creatore, solo in privato.
  # Registra la persona tra gli utenti conosciuti (senza gruppo): i gruppi si assegnano dalla PWA.
  def id_condiviso(bot, msg)
    return unless Whitelist.is_creator?(msg.from.id)

    righe = msg.users_shared.users.map do |u|
      nome = Ospiti.nome_da_telegram(u.first_name, u.last_name, u.user_id)
      esito = Ospiti.registra(nome, u.user_id, msg.from.id)
      if esito[:nuovo]
        "✅ <b>#{esc(esito[:nome])}</b> registrata come ospite (ID <code>#{u.user_id}</code>)"
      else
        "ℹ️ <b>#{esc(esito[:nome])}</b> era già tra gli ospiti (ID <code>#{u.user_id}</code>)"
      end
    rescue Ospiti::Errore => e
      "⚠️ #{esc(e.message)}"
    end
    bot.api.send_message(chat_id: msg.chat.id, parse_mode: "HTML", reply_markup: Telegram::Bot::Types::ReplyKeyboardRemove.new(remove_keyboard: true),
                         text: "#{righe.join("\n")}\n\nOra assegnala a un gruppo dalla PWA rossa (menu → Ospiti): lì crei il link da girarle e la metti in pausa quando serve.")
  end

  def aggiungi(bot, rispondi, context, gruppo, u_id, nome)
    return rispondi.call("⚠️ Scrivi il comando dentro il gruppo a cui vuoi aggiungere la persona: /ospite Nome") unless gruppo

    esito = Ospiti.aggiungi(nome, gruppo["id"], u_id)
    base = PwaLink.base
    return rispondi.call("⚠️ Indirizzo della PWA non configurato: l'ospite è stato aggiunto ma non posso preparare il link.") unless base

    testo = PwaLink.messaggio_ospite(base, esito[:pin], esito[:nome], minuti: Ospiti::VALIDITA_PIN)
    bot.api.send_message(chat_id: u_id, text: "Inoltra questo messaggio a #{esito[:nome]}:\n\n#{testo}", link_preview_options: { is_disabled: true })
    stato = esito[:nuovo] ? "è stato aggiunto" : "è di nuovo nel gruppo"
    rispondi.call("✅ <b>#{esc(esito[:nome])}</b> #{stato} a <i>#{esc(gruppo["nome"])}</i> (senza Telegram: solo app o PWA). Il link è nella nostra chat privata.")
  rescue Telegram::Bot::Exceptions::ResponseError
    rispondi.call("⚠️ #{esc(nome)} è nel gruppo, ma non riesco a scriverti in privato: apri una chat col bot e rilancia /ospite.")
  end

  def pausa(_bot, rispondi, _context, gruppo, nome)
    return rispondi.call("⚠️ Scrivi il comando dentro il gruppo: /pausa Nome") unless gruppo

    if Ospiti.metti_in_pausa(nome, gruppo["id"])
      rispondi.call("⏸ <b>#{esc(Ospiti.pulisci(nome))}</b> è in pausa: non vede più <i>#{esc(gruppo["nome"])}</i>. Per riammetterla: /ospite #{esc(Ospiti.pulisci(nome))}")
    else
      rispondi.call("ℹ️ #{esc(Ospiti.pulisci(nome))} non era in questo gruppo.")
    end
  end

  def elenco(gruppo)
    ospiti = Ospiti.elenco(gruppo && gruppo["id"])
    return "Nessun ospite#{gruppo ? " in questo gruppo" : ""}." if ospiti.empty?

    righe = ospiti.map do |o|
      app = o[:dispositivi].zero? ? "app non ancora collegata" : "app collegata (ultimo uso #{quando(o[:ultimo_uso])})"
      "• <b>#{esc(o[:nome])}</b>: #{o[:gruppi].empty? ? "in pausa (nessun gruppo)" : esc(o[:gruppi].join(", "))}; #{app}"
    end
    "👥 <b>Ospiti</b>\n\n#{righe.join("\n")}"
  end
end

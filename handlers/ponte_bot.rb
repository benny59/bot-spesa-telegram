# frozen_string_literal: true

require_relative "../db"
require_relative "../models/ponte"
require_relative "../models/group_operational_notifier"
require_relative "../utils/keyboard_generator"

# I comandi e i bottoni del bot quando il gruppo vive su Altervista. Rispondono true se hanno gestito loro
# la richiesta: in quel caso il resto del bot (che lavora sul DB locale) non deve toccarla.
module PonteBot
  NON_DISPONIBILE = "⚠️ Funzione non ancora disponibile per questo gruppo."

  module_function

  def messaggio(bot, msg, context)
    testo = msg.text.to_s
    return false if testo.empty?

    g_id = context.config["db_id"].to_i
    pendente = DataManager.ottieni_pending(context.chat_id, context.config["topic_id"].to_i)
    in_attesa = pendente && pendente["action"].to_s.start_with?("add")
    g_id = pendente["gruppo_id"].to_i if in_attesa && !testo.start_with?("/", "+", "*", "?")
    return false unless Ponte.esterno?(g_id)

    azione = case testo
             when /\A\+(.*)/m then [:aggiungi, Regexp.last_match(1).strip]
             when "➕ AGGIUNGI PRODOTTO" then nil # prepara solo l'attesa: l'aggiunta passa di qui dopo
             when %r{\A(/lista(@\w+)?\z|\?|🛒 LISTA)} then [:lista]
             when %r{\A/(modello|modelli|pdf|ss|share|checklist)\b} then [:non_disponibile]
             when %r{\A[/*]}, "📦 TUTTI GLI ARTICOLI", "📋 I MIEI ARTICOLI", "⚙️ IMPOSTA GRUPPO", "💳 LE MIE CARTE" then nil
             else
               [:aggiungi, testo.strip, true] if in_attesa
             end
    return false unless azione

    esegui_messaggio(bot, msg, context, g_id, azione)
    true
  end

  def esegui_messaggio(bot, msg, context, g_id, (cosa, testo, da_attesa))
    return rispondi(bot, context, NON_DISPONIBILE) if cosa == :non_disponibile
    return rispondi(bot, context, "⚠️ Le liste aggiuntive non sono ancora disponibili per questo gruppo.") if altra_lista?(context, g_id)
    return mostra(bot, context, g_id) if cosa == :lista
    return if testo.to_s.empty?

    Ponte.aggiungi(context.user_id, g_id, testo)
    DataManager.rimuovi_pending(context.chat_id, context.config["topic_id"].to_i) if da_attesa
    pulito = CGI.escapeHTML(testo)
    if context.private_chat?
      GroupOperationalNotifier.notify(bot: bot, gruppo_id: g_id, topic_id: 0, disable_notification: true,
                                      text: "➕ <b>#{msg.from.first_name}</b> ha aggiunto: #{pulito}")
      nome = DataManager.recupera_nomi_contesto(g_id, 0)[:nome]
      rispondi(bot, context, "✅ <b>#{pulito}</b> aggiunto alla lista <b>#{nome}</b>.")
    else
      rispondi(bot, context, "✅ <b>#{pulito}</b> aggiunto")
    end
  rescue Ponte::Errore => e
    rispondi(bot, context, "⚠️ #{testo ? "<b>#{CGI.escapeHTML(testo)}</b> NON aggiunto. " : ""}#{e.message}")
  end

  # Nei gruppi Telegram senza argomenti anche una risposta porta un thread: conta solo un argomento registrato.
  def altra_lista?(context, g_id)
    t_id = context.config["topic_id"].to_i
    t_id != 0 && !DB.get_first_value("SELECT 1 FROM topics WHERE chat_id = ? AND topic_id = ?",
                                     [DataManager.get_real_chat_id(g_id), t_id]).nil?
  end

  def thread(context)
    t_id = context.config["topic_id"].to_i
    !context.private_chat? && t_id > 0 ? t_id : nil
  end

  def rispondi(bot, context, testo)
    bot.api.send_message(chat_id: context.chat_id, message_thread_id: thread(context), text: testo, parse_mode: "HTML")
  end

  def interfaccia(context, g_id, items, pagina)
    KeyboardGenerator.genera_lista(items, g_id, 0, pagina,
                                   { nome_target: DataManager.genera_header_contesto(g_id, 0), is_group: !context.private_chat? })
  end

  def mostra(bot, context, g_id)
    ui = interfaccia(context, g_id, Ponte.lista(context.user_id, g_id), 0)
    bot.api.send_message(chat_id: context.chat_id, message_thread_id: thread(context), text: ui[:text],
                         reply_markup: ui[:markup], parse_mode: "HTML")
  end

  def aggiorna(bot, callback, context, g_id, pagina, items = nil)
    ui = interfaccia(context, g_id, items || Ponte.lista(callback.from.id, g_id), pagina)
    bot.api.edit_message_text(chat_id: callback.message.chat.id, message_id: callback.message.message_id,
                              text: ui[:text], reply_markup: ui[:markup], parse_mode: "HTML")
  rescue Telegram::Bot::Exceptions::ResponseError => e
    raise unless e.message.include?("message is not modified")
  end

  BOTTONI = [
    [:comprato, /\Amycomprato:(\d+):(-?\d+):\d+:(\d+):\d(?::([01]))?\z/],
    [:cancella, /\Adelete_item:(\d+):(-?\d+):\d+:(\d+)\z/],
    [:disponibile, /\Atoggle_disponibile:(\d+):(-?\d+):\d+:(\d+)\z/],
    [:pagina, /\Aui_page:(-?\d+):\d+:(\d+)\z/],
    [:ricarica, /\A(?:ui_back_to_list|pin_refresh):(-?\d+):\d+\z/],
    [:nuova, /\Atrigger_list:(-?\d*):\d*\z/],
    [:scopetta, /\Aui_cleanup:(-?\d+):\d+\z/],
    [:non_disponibile, /\A(?:ui_checklist|show_storico|show_photos):(-?\d+):\d+\z/],
    [:non_disponibile, /\A(?:add_from_hist_id|add_from_hist|modello_richiama|modello_elimina):[^:]+:(-?\d+):\d+\z/]
  ].freeze

  def callback(bot, callback, context)
    cosa, trovato = BOTTONI.lazy.filter_map { |c, modello| (m = modello.match(callback.data.to_s)) && [c, m] }.first
    return false unless cosa

    item_id, g_id, pagina = case cosa
                            when :comprato, :cancella, :disponibile then trovato.captures.map(&:to_i)
                            when :pagina then [nil, trovato[1].to_i, trovato[2].to_i]
                            else [nil, trovato[1].to_i, 0]
                            end
    g_id = context.config["db_id"].to_i if cosa == :nuova && trovato[1].empty?
    return false unless Ponte.esterno?(g_id)

    voluto = trovato[4] && trovato[4] == "1" if cosa == :comprato
    # la spunta risponde dopo, per poter avvisare "già preso"
    esegui_bottone(bot, callback, context, cosa, item_id, g_id, pagina, voluto)
    true
  end

  def esegui_bottone(bot, callback, context, cosa, item_id, g_id, pagina, voluto = nil)
    user_id = callback.from.id
    case cosa
    when :non_disponibile then rispondi(bot, context, NON_DISPONIBILE)
    when :nuova then mostra(bot, context, g_id)
    when :pagina, :ricarica then aggiorna(bot, callback, context, g_id, pagina)
    when :scopetta then scopetta(bot, callback, context, g_id)
    else tocco(bot, callback, context, cosa, item_id, g_id, pagina, voluto)
    end
  rescue Ponte::Errore => e
    rispondi_tocco(bot, callback) if cosa == :comprato
    bot.api.send_message(chat_id: user_id == context.chat_id ? user_id : context.chat_id,
                         message_thread_id: thread(context), text: "⚠️ #{e.message}")
  end

  def rispondi_tocco(bot, callback, gia_preso = nil)
    avviso = gia_preso ? { text: "Già preso da #{gia_preso}", show_alert: true } : {}
    bot.api.answer_callback_query(callback_query_id: callback.id, **avviso)
  rescue StandardError => e
    warn "[PONTE] risposta al bottone non riuscita: #{e.message}"
  end

  def tocco(bot, callback, context, cosa, item_id, g_id, pagina, voluto = nil)
    user_id = callback.from.id
    prima = Ponte.lista(user_id, g_id)
    voce = prima.find { |i| i["id"] == item_id }
    # bottone di un messaggio vecchio: l'articolo non c'è più, si mostra la lista com'è
    unless voce
      rispondi_tocco(bot, callback) if cosa == :comprato
      return aggiorna(bot, callback, context, g_id, pagina, prima)
    end

    azione = case cosa
             when :comprato
               preso = !voce["comprato"].to_s.empty?
               esito = Ponte.inverti_comprato(user_id, g_id, item_id, voluto)
               rispondi_tocco(bot, callback, esito["gia_preso"])
               # già com'era richiesto: nessun avviso al gruppo
               if voluto != preso
                 esito["comprato"].to_s.empty? ? "rimesso_in_lista" : "carrello"
               end
             when :cancella
               voce["deleted"] == 1 ? Ponte.ripristina(user_id, item_id) && "rimesso_in_lista" : Ponte.cancella(user_id, item_id) && "soft_delete"
             when :disponibile
               Ponte.disponibile(user_id, item_id, voce["disponibile"] == 0)
               voce["disponibile"] == 0 ? "disponibile" : "non_disponibile"
             end
    GroupOperationalNotifier.item_action(bot: bot, item: voce, actor: callback.from.first_name || "Utente", action: azione) if azione
    aggiorna(bot, callback, context, g_id, pagina)
  end

  def scopetta(bot, callback, context, g_id)
    voci = Ponte.lista(callback.from.id, g_id)
    cancellati, restanti = voci.partition { |i| i["deleted"] == 1 }
    comprati = restanti.reject { |i| i["comprato"].to_s.empty? }
    mantenuti = restanti.select { |i| i["comprato"].to_s.empty? && i["disponibile"] == 0 }
    Ponte.scopetta(callback.from.id, g_id)
    unless comprati.empty? && cancellati.empty?
      GroupOperationalNotifier.scopetta(bot: bot, gruppo_id: g_id, topic_id: 0, actor: callback.from.first_name,
                                        comprati: comprati.map { |i| i["nome"] }, cancellati: cancellati.map { |i| i["nome"] },
                                        mantenuti: mantenuti.map { |i| i["nome"] }, force: true)
    end
    aggiorna(bot, callback, context, g_id, 0)
  end
end

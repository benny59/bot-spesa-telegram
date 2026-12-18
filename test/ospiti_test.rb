# frozen_string_literal: true

# /ospite: persone senza Telegram aggiunte dal Creatore a un gruppo (id sintetico, PIN lungo, pausa, protezioni).
require "json"
require "ostruct"
require "rack/mock"
require "tmpdir"

ENV.delete("SPESA_DB")

Dir.mktmpdir("ospiti-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)
    require File.expand_path("../handlers/ospiti_bot", __dir__)
    require File.expand_path("../handlers/dispositivi_bot", __dir__)

    def verifica(nome, condizione) = condizione || raise("FALLITO: #{nome}")

    DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER, gruppo_id INTEGER, last_seen DATETIME DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (user_id, gruppo_id))")
    # schema della whitelist com'è in produzione (un database nuovo non ha ancora queste colonne)
    %w[username full_name].each { |c| DB.execute("ALTER TABLE whitelist ADD COLUMN #{c} TEXT") unless DB.execute("PRAGMA table_info(whitelist)").any? { |r| r["name"] == c } }
    DB.execute("INSERT INTO config (key, value) VALUES ('api_token', 'unico')")
    DB.execute("INSERT INTO config (key, value) VALUES ('pwa_url', 'https://casa.example.org:4443/app/')")
    DB.execute("INSERT INTO whitelist (user_id, added_at) VALUES (11, '2026-01-01 00:00:00'), (22, '2026-02-01 00:00:00')")
    DB.execute("INSERT INTO user_names (user_id, first_name, initials) VALUES (11, 'Marco', 'MA'), (22, 'Anna', 'AN')")
    DB.execute("INSERT INTO gruppi (id, nome, chat_id, creato_da) VALUES (1, 'Natale 2026', -1001, 11), (2, 'Altro', -1002, 11)")
    DB.execute("INSERT INTO memberships (user_id, gruppo_id) VALUES (11, 1), (22, 1), (11, 2)")

    # --- modello ---
    g = Ospiti.aggiungi("Giulia", 1, 11)
    verifica("id nella fascia riservata", g[:user_id].between?(Ospiti::PRIMO_ID, Ospiti::ULTIMO_ID) && g[:nuovo] && Ospiti.ospite?(g[:user_id]))
    verifica("whitelist, nome, iniziali e membership", DB.get_first_value("SELECT 1 FROM whitelist WHERE user_id = ?", [g[:user_id]]) &&
                                                      DB.get_first_value("SELECT initials FROM user_names WHERE user_id = ?", [g[:user_id]]).to_s.length == 2 &&
                                                      DB.get_first_value("SELECT 1 FROM memberships WHERE user_id = ? AND gruppo_id = 1", [g[:user_id]]))
    verifica("il Creatore resta lo stesso", Whitelist.get_creator_id == 11 && !Whitelist.is_creator?(g[:user_id]))
    minuti = DB.get_first_value("SELECT (julianday(created_at) - julianday('now')) * 1440 FROM link_pins WHERE pin = ?", [g[:pin]])
    verifica("PIN valido 60 minuti (riga datata 50 minuti avanti)", minuti.between?(49, 51))
    verifica("gli utenti veri non sono ospiti", !Ospiti.ospite?(11) && !Ospiti.ospite?(22))

    verifica("stesso nome (anche con maiuscole): stesso ospite", begin
      r = Ospiti.aggiungi("  giulia ", 1, 11)
      r[:user_id] == g[:user_id] && !r[:nuovo]
    end)
    verifica("secondo ospite: id diverso", Ospiti.aggiungi("Paolo", 1, 11)[:user_id] == g[:user_id] + 1)
    verifica("nome di una persona vera: rifiutato", (Ospiti.aggiungi("anna", 1, 11) rescue :errore) == :errore)
    verifica("nome vuoto o strano: rifiutato", (Ospiti.aggiungi("  ", 1, 11) rescue :e1) == :e1 && (Ospiti.aggiungi("<b>x</b>", 1, 11) rescue :e2) == :e2)
    verifica("gruppo inesistente: rifiutato", (Ospiti.aggiungi("Luca", 99, 11) rescue :errore) == :errore)

    # --- l'ospite si collega con il PIN, come tutti ---
    app = Rack::MockRequest.new(Sinatra::Application)
    chiama = lambda do |verbo, percorso, token: nil, corpo: nil|
      env = {}
      env["HTTP_AUTHORIZATION"] = "Bearer #{token}" if token
      env.merge!("CONTENT_TYPE" => "application/json", input: corpo.to_json) if corpo
      app.request(verbo, percorso, env)
    end
    verifica("un nuovo PIN annulla il precedente", chiama.call("POST", "/collega", corpo: { pin: g[:pin] }).status == 404)
    pin_attuale = DB.get_first_value("SELECT pin FROM link_pins WHERE user_id = ?", [g[:user_id]])
    r = chiama.call("POST", "/collega", corpo: { pin: pin_attuale })
    dati = JSON.parse(r.body)
    verifica("collega con il PIN dell'ospite", r.status == 200 && dati["user_id"] == g[:user_id] && dati["first_name"] == "Giulia" && dati["api_token"].to_s.start_with?("spt_"))
    token = dati["api_token"]
    gruppi = ->(utente = g[:user_id], tk = token) { JSON.parse(chiama.call("GET", "/gruppi?user_id=#{utente}", token: tk).body).map { |x| x["nome"] } }
    verifica("l'ospite vede solo il suo gruppo", gruppi.call.include?("Natale 2026") && !gruppi.call.include?("Altro"))
    verifica("il suo token non vale per un altro utente", chiama.call("GET", "/gruppi?user_id=22", token: token).status == 403)

    # --- pausa e riammissione ---
    verifica("pausa", Ospiti.metti_in_pausa("giulia", 1) && !gruppi.call.include?("Natale 2026"))
    verifica("in pausa l'app resta collegata (token valido)", chiama.call("GET", "/gruppi?user_id=#{g[:user_id]}", token: token).status == 200)
    verifica("pausa ripetuta: nessun effetto", Ospiti.metti_in_pausa("Giulia", 1) == false)
    verifica("pausa di uno sconosciuto: errore", (Ospiti.metti_in_pausa("Nessuno", 1) rescue :errore) == :errore)
    r2 = Ospiti.aggiungi("Giulia", 1, 11)
    verifica("riammessa: stesso id, il gruppo ricompare con lo stesso token", r2[:user_id] == g[:user_id] && !r2[:nuovo] && gruppi.call.include?("Natale 2026"))

    # --- protezioni ---
    verifica("foto: non disponibili per gli ospiti", begin
      allega_foto(1, g[:user_id], "x")
      false
    rescue FotoError => e
      e.status == 501
    end)
    chiamate = []
    api = Object.new
    api.define_singleton_method(:get_chat_member) { |**k| chiamate << k; raise "non va chiamata" }
    verifica("niente verifica su Telegram per gli ospiti", DataManager.sincronizza_memberships_telegram(g[:user_id], api) == 0 && chiamate.empty?)
    riepilogo = DispositiviBot.riepilogo_creatore
    verifica("riepilogo del Creatore: l'ospite è segnalato", riepilogo.include?("Giulia [ospite]"))

    # --- comandi del bot (bot finto) ---
    class FakeApi
      attr_reader :inviati
      def initialize = @inviati = []
      def send_message(**k) = @inviati << k
    end
    bot = OpenStruct.new(api: FakeApi.new)
    contesto = lambda { |gruppo| OpenStruct.new(config: { "topic_id" => 0 }, group_chat?: gruppo) }
    messaggio = ->(utente, chat) { OpenStruct.new(from: OpenStruct.new(id: utente), chat: OpenStruct.new(id: chat)) }

    OspitiBot.comando(bot, contesto.call(true), messaggio.call(22, -1001), "ospite", "Luca")
    verifica("solo il Creatore", bot.api.inviati.last[:text].include?("Solo il Creatore") && Ospiti.trova("Luca").nil?)
    OspitiBot.comando(bot, contesto.call(false), messaggio.call(11, 11), "ospite", "Luca")
    verifica("in privato: serve il gruppo", bot.api.inviati.last[:text].include?("dentro il gruppo") && Ospiti.trova("Luca").nil?)

    bot.api.inviati.clear
    OspitiBot.comando(bot, contesto.call(true), messaggio.call(11, -1001), "ospite", "Luca")
    in_gruppo = bot.api.inviati.find { |m| m[:chat_id] == -1001 }
    in_privato = bot.api.inviati.find { |m| m[:chat_id] == 11 }
    pin_luca = DB.get_first_value("SELECT pin FROM link_pins WHERE user_id = ?", [Ospiti.trova("Luca")])
    verifica("il link col PIN va solo in privato al Creatore", in_privato && in_privato[:text].include?("#pin=#{pin_luca}") && !in_gruppo[:text].include?(pin_luca))
    verifica("conferma nel gruppo", in_gruppo[:text].include?("Luca") && in_gruppo[:text].include?("Natale 2026"))

    OspitiBot.comando(bot, contesto.call(true), messaggio.call(11, -1001), "ospiti", nil)
    verifica("elenco del gruppo", bot.api.inviati.last[:text].include?("Giulia") && bot.api.inviati.last[:text].include?("Luca"))
    OspitiBot.comando(bot, contesto.call(true), messaggio.call(11, -1001), "pausa", "Luca")
    verifica("pausa dal bot", bot.api.inviati.last[:text].include?("in pausa") && DB.get_first_value("SELECT COUNT(*) FROM memberships WHERE user_id = ?", [Ospiti.trova("Luca")]).zero?)
    OspitiBot.comando(bot, contesto.call(true), messaggio.call(11, -1001), "pausa", "Luca")
    verifica("pausa già fatta", bot.api.inviati.last[:text].include?("non era in questo gruppo"))
    bot.api.inviati.clear
    OspitiBot.comando(bot, contesto.call(false), messaggio.call(11, 11), "ospite", nil)
    tasto = bot.api.inviati.last[:reply_markup]&.keyboard&.flatten&.first
    verifica("in privato senza nome: tasto per scegliere la persona", tasto&.request_users)
    bot.api.inviati.clear
    OspitiBot.id_condiviso(bot, OpenStruct.new(from: OpenStruct.new(id: 11), chat: OpenStruct.new(id: 11), users_shared: OpenStruct.new(users: [OpenStruct.new(user_id: 555_000_111, first_name: "Elena", last_name: "Rossi 🎉")])))
    elena = 555_000_111
    verifica("il bot la registra e risponde", bot.api.inviati.last[:text].include?("Elena Rossi") && bot.api.inviati.last[:text].include?("<code>555000111</code>"))
    verifica("ospite reale, in whitelist, senza gruppo", DB.get_first_value("SELECT reale FROM ospiti WHERE user_id = ?", [elena]) == 1 &&
                                                        !DB.get_first_value("SELECT 1 FROM whitelist WHERE user_id = ?", [elena]).nil? &&
                                                        DB.get_first_value("SELECT COUNT(*) FROM memberships WHERE user_id = ?", [elena]).zero?)
    bot.api.inviati.clear
    OspitiBot.id_condiviso(bot, OpenStruct.new(from: OpenStruct.new(id: 11), chat: OpenStruct.new(id: 11), users_shared: OpenStruct.new(users: [OpenStruct.new(user_id: 555_000_111, first_name: "Elena", last_name: "Rossi")])))
    verifica("già registrata: nessun doppione", bot.api.inviati.last[:text].include?("già tra gli ospiti") && DB.get_first_value("SELECT COUNT(*) FROM ospiti WHERE user_id = ?", [elena]) == 1)
    verifica("nome senza caratteri validi: ripiego", Ospiti.nome_da_telegram("🎉", nil, 123_456_789) == "Ospite 6789")
    bot.api.inviati.clear
    OspitiBot.id_condiviso(bot, OpenStruct.new(from: OpenStruct.new(id: 22), chat: OpenStruct.new(id: 22), users_shared: OpenStruct.new(users: [OpenStruct.new(user_id: 1, first_name: "X")])))
    verifica("l'id lo vede solo il Creatore", bot.api.inviati.empty?)
    OspitiBot.comando(bot, contesto.call(true), messaggio.call(11, -1001), "ospite", "<b>")
    verifica("nome non valido: messaggio chiaro", bot.api.inviati.last[:text].include?("Il nome può avere"))

    DB.execute("INSERT INTO whitelist (user_id, added_at) VALUES (6149752672, '2026-02-23 00:00:00')")
    verifica("un id Telegram oltre 2^31 non esaurisce gli id degli ospiti", Ospiti.nuovo_id.between?(Ospiti::PRIMO_ID, Ospiti::ULTIMO_ID))

    # id dell'ospite che coincide con un utente Telegram vero: nessuna fusione, nessuna sovrascrittura
    giulia = Ospiti.trova("Giulia")
    begin
      Whitelist.approve_user(giulia, "vera", "Giulia Vera")
      verifica("approve_user su id di ospite deve fallire", false)
    rescue Whitelist::Conflitto => e
      verifica("messaggio chiaro", e.message.include?("Giulia"))
    end
    verifica("l'ospite è rimasto com'era", Ospiti.ospite?(giulia) && DB.get_first_value("SELECT full_name FROM whitelist WHERE user_id = ?", [giulia]) != "Giulia Vera")
    begin
      Whitelist.add_user(giulia, nil, "Altra")
      verifica("add_user su id esistente deve fallire", false)
    rescue Whitelist::Conflitto
      verifica("add_user non sovrascrive", DB.get_first_value("SELECT full_name FROM whitelist WHERE user_id = ?", [giulia]) != "Altra")
    end
    DB.execute("CREATE TABLE IF NOT EXISTS pending_requests (user_id INTEGER PRIMARY KEY, username TEXT, full_name TEXT, requested_at DATETIME DEFAULT CURRENT_TIMESTAMP)")
    Whitelist.approve_user(777_777_777, "x", "Normale")
    verifica("un utente normale si approva ancora", !DB.get_first_value("SELECT 1 FROM whitelist WHERE user_id = 777777777").nil?)

    puts "ospiti_test: ok"
  end
end

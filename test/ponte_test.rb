# frozen_string_literal: true

# Il ponte verso i gruppi che vivono su Altervista, contro un Altervista vero in locale
# (repo spesa-light, database vuoto: "docker compose up -d"):
#   ALTERVISTA_PROVA=http://127.0.0.1:8089/spesa/ ruby test/ponte_test.rb
base = ENV["ALTERVISTA_PROVA"].to_s
if base.empty?
  puts "ponte: saltata (manca ALTERVISTA_PROVA)"
  return
end
abort "solo contro un server in locale" unless base.match?(%r{\Ahttp://(127\.0\.0\.1|localhost)[:/]})

require "tmpdir"
require "stringio"
cartella = Dir.mktmpdir("ponte_test")
ENV["SPESA_DB"] = File.join(cartella, "spesa.db")
ENV["APP_ENV"] = "test"
at_exit { FileUtils.rm_rf(cartella) }

require "telegram/bot"
require "rack"
require_relative "../db"
DataManager.setup_database
DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER, gruppo_id INTEGER, last_seen DATETIME DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (user_id, gruppo_id))")
require_relative "../handlers/message_handler"
require_relative "../handlers/callback_handler"
require_relative "../scripts/ponte"
require_relative "../api_server"
Sinatra::Application.set :run, false

def verifica(nome, condizione)
  raise "FALLITO: #{nome}" unless condizione

  $stderr.puts "ok  #{nome}"
end

class Api
  attr_reader :inviati, :modificati, :risposte

  def initialize
    @inviati = []
    @modificati = []
    @risposte = []
  end

  def send_message(**p) = @inviati << p
  def edit_message_text(**p) = @modificati << p
  def answer_callback_query(p = {}) = @risposte << p
  def method_missing(*, **) = nil
  def respond_to_missing?(*) = true
end

Bot = Struct.new(:api)
$bot = Bot.new(Api.new)
CHAT = -1003286152474

def utente(id, nome) = { id: id, is_bot: false, first_name: nome }

def scrivi(testo, id, nome, chat = CHAT)
  msg = Telegram::Bot::Types::Message.new(message_id: 1, date: Time.now.to_i, text: testo, from: utente(id, nome),
                                          chat: { id: chat, type: chat.negative? ? "supergroup" : "private" })
  $bot.api.inviati.clear
  MessageHandler.route($bot, msg, Context.from_message(msg))
  $bot.api.inviati.map { |m| m[:text] }.join("\n")
end

def tocca(data, id, nome)
  messaggio = { message_id: 7, date: Time.now.to_i, chat: { id: CHAT, type: "supergroup" } }
  cb = Telegram::Bot::Types::CallbackQuery.new(id: "1", chat_instance: "x", data: data, from: utente(id, nome), message: messaggio)
  $bot.api.inviati.clear
  $bot.api.modificati.clear
  $bot.api.risposte.clear
  CallbackHandler.route($bot, cb, Context.from_callback(cb))
end

# bottoni dell'ultima lista mostrata, per nome articolo
def bottoni
  ui = $bot.api.modificati.last || $bot.api.inviati.reverse.find { |m| m[:reply_markup] }
  ui[:reply_markup].inline_keyboard.select { |r| r.first.callback_data.start_with?("mycomprato") }
    .to_h { |r| [r.first.text.delete("~").strip.downcase, r] }
end

def avviso = $bot.api.risposte.filter_map { |r| r[:text] }.join

def locali = DB.get_first_value("SELECT COUNT(*) FROM items").to_i

def app(verbo, percorso, corpo = nil)
  opzioni = corpo ? { "CONTENT_TYPE" => "application/json", :input => JSON.generate(corpo) } : {}
  r = Rack::MockRequest.new(Sinatra::Application).request(verbo, percorso, opzioni.merge("HTTP_HOST" => "localhost"))
  [r.status, JSON.parse(r.body)]
end

# --- preparazione: gestore e gruppo su Altervista, gruppo e utenti sull'A51 ---
libero = AltervistaClient.new(base)
gestore_token = libero.azione("gestore", chiave: "chiave-di-prova-solo-locale", nome: "Marco").fetch("token")
gestore = AltervistaClient.new(base, gestore_token)
remoto = gestore.azione("gruppo_crea", nome: "Ferragosto #{Process.pid}")["gruppi"].map { |g| g["id"] }.max
marco = gestore.azione("sincronizza")["utente"]["id"]

DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('altervista_url', ?)", [base])
DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('altervista_token', ?)", [gestore_token])
DB.execute("INSERT INTO gruppi (id, nome, chat_id, creato_da, notifiche_operazioni) VALUES (48, 'Ferragosto', ?, 11, 0)", [CHAT])
anna_nome = "Anna#{Process.pid}"
[[11, "Marco"], [22, anna_nome], [33, "Ugo"]].each do |id, nome|
  DB.execute("INSERT OR REPLACE INTO user_names (user_id, first_name, initials) VALUES (?, ?, ?)", [id, nome, nome[0, 2].upcase])
  DB.execute("INSERT OR REPLACE INTO whitelist (user_id) VALUES (?)", [id])
  DB.execute("INSERT INTO memberships (user_id, gruppo_id) VALUES (?, 48)", [id])
end

zitto = $stdout
$stdout = StringIO.new
PonteComandi.abbina(11, marco.to_s, remoto)
PonteComandi.abbina(22, "nuovo", remoto)
PonteComandi.collega(48, remoto)
$stdout = zitto
anna = DB.get_first_value("SELECT remoto_id FROM ponte_utenti WHERE user_id = 22")
verifica("utenti abbinati e gruppo collegato", anna && anna != marco && Ponte.esterno?(48))
# le iniziali le assegna Altervista
sigle = gestore.azione("gestione")["utenti"].to_h { |u| [u["id"], u["iniziali"]] }

$stdout = StringIO.new
begin
  # --- bot, chat del gruppo ---
  verifica("+pane confermato", scrivi("+pane", 22, anna_nome).include?("aggiunto"))
  verifica("niente sul DB locale", locali.zero?)
  scrivi("+latte, uova", 11, "Marco")
  scrivi("?", 22, anna_nome)
  verifica("la lista viene da Altervista", bottoni.keys.sort == %w[latte pane uova])
  verifica("id spostati", bottoni["pane"][0].callback_data.split(":")[1].to_i >= Ponte::SCARTO)
  verifica("autore di chi ha scritto", bottoni["pane"][1].text.include?(sigle[anna]))

  comprato = bottoni["pane"][0].callback_data
  tocca(comprato, 11, "Marco")
  verifica("spunta", bottoni["pane"][1].text.include?("✅ #{sigle[marco]}"))
  # chi ha ancora davanti il messaggio vecchio e tocca lo stesso bottone non annulla la spunta
  tocca(comprato, 22, anna_nome)
  verifica("doppia spunta: resta preso", bottoni["pane"][1].text.include?("✅ #{sigle[marco]}"))
  verifica("doppia spunta: avvisa chi arriva secondo", avviso == "Già preso da #{sigle[marco]}")
  tocca(comprato, 11, "Marco")
  verifica("doppio tocco proprio: resta preso, senza avviso", bottoni["pane"][1].text.include?("✅") && avviso.empty?)
  tocca(bottoni["pane"][0].callback_data, 11, "Marco")
  verifica("spunta tolta", !bottoni["pane"][1].text.include?("✅"))

  cestino = bottoni["latte"][1].callback_data
  tocca(cestino, 22, anna_nome)
  verifica("cancellato", bottoni["latte"][1].text.include?("↩️"))
  tocca(cestino, 22, anna_nome)
  verifica("ripristinato", bottoni["latte"][1].text.include?("🗑️"))

  tocca(comprato, 11, "Marco")
  tocca("ui_cleanup:48:0", 11, "Marco")
  verifica("scopetta", bottoni.keys.sort == %w[latte uova])

  tocca("show_storico:48:0", 11, "Marco")
  verifica("funzione non ancora disponibile", $bot.api.inviati.last[:text].include?("non ancora disponibile"))

  # --- bot, privato con il gruppo come destinazione ---
  DataManager.salva_config_utente(22, { "db_id" => 48, "topic_id" => 0 })
  verifica("aggiunta dal privato", scrivi("+burro", 22, anna_nome, 22).include?("aggiunto alla lista"))
  DataManager.set_pending(chat_id: 22, topic_id: 0, action: "add:Anna", gruppo_id: 48)
  verifica("aggiunta dopo il tasto Aggiungi", scrivi("sale", 22, anna_nome, 22).include?("aggiunto") && locali.zero?)

  verifica("utente non abbinato", scrivi("+vino", 33, "Ugo").include?("NON aggiunto"))

  gestore.azione("membro_pausa", gruppo: remoto, utente: anna, pausa: true)
  verifica("in pausa non aggiunge", scrivi("+vino", 22, anna_nome).include?("In questo gruppo sei in pausa"))
  gestore.azione("membro_pausa", gruppo: remoto, utente: anna, pausa: false)

  # --- app Android / PWA verso l'API dell'A51 ---
  stato, lista = app("GET", "/lista?gruppo_id=48&topic_id=0&user_id=22")
  verifica("app: lista", stato == 200 && lista.map { |v| v["nome"] }.sort == %w[burro latte sale uova])
  verifica("app: id spostati e gruppo locale", lista.all? { |v| v["id"] >= Ponte::SCARTO && v["gruppo_id"] == 48 })
  id = lista.find { |v| v["nome"] == "uova" }["id"]
  stato, r = app("POST", "/lista", { gruppo_id: 48, topic_id: 0, user_id: 22, nome: "olio" })
  verifica("app: aggiunta", stato == 201 && r["item_ids"].first >= Ponte::SCARTO && locali.zero?)
  stato, r = app("PATCH", "/lista/#{id}/toggle", { gruppo_id: 48, user_id: 22 })
  verifica("app: spunta", stato == 200 && !r["comprato"].empty?)
  stato, r = app("PATCH", "/lista/#{id}/toggle", { gruppo_id: 48, user_id: 11, comprato: true })
  verifica("app: doppia spunta", stato == 200 && r["comprato"] == sigle[anna] && r["gia_preso"] == sigle[anna])
  stato, r = app("PATCH", "/lista/#{id}/toggle", { gruppo_id: 48, user_id: 11, comprato: false })
  verifica("app: spunta tolta", stato == 200 && r["comprato"].empty? && !r.key?("gia_preso"))
  verifica("app: cancella", app("DELETE", "/lista/#{id}?gruppo_id=48&user_id=22").first == 200)
  verifica("app: ripristina", app("POST", "/lista/#{id}/restore?gruppo_id=48&user_id=22").first == 200)
  verifica("app: non disponibile", app("PATCH", "/lista/#{id}/disponibile", { gruppo_id: 48, user_id: 22, disponibile: false }).first == 200)
  verifica("app: rimuovi", app("DELETE", "/lista/#{id}/rimuovi?gruppo_id=48&user_id=22").first == 200)
  verifica("app: scopetta", app("DELETE", "/lista/comprati?gruppo_id=48&topic_id=0&user_id=11").first == 200)
  verifica("app: nome del gruppo segnato", app("GET", "/gruppi?user_id=11").last.any? { |g| g["nome"] == "Ferragosto \u2601\uFE0F" })
  verifica("app: categorie", app("GET", "/categorie?gruppo_id=48&topic_id=0&user_id=11").first == 200)
  stato, r = app("GET", "/checklist?gruppo_id=48&topic_id=0&user_id=11")
  verifica("app: il resto è rifiutato", stato == 501 && r["error"].include?("non ancora disponibile"))
  verifica("app: utente non abbinato", app("GET", "/lista?gruppo_id=48&user_id=33").first == 403)
  verifica("app: niente sul DB locale", locali.zero?)

  # --- gruppo locale: stesse regole ---
  DB.execute("INSERT INTO gruppi (id, nome, chat_id, creato_da, notifiche_operazioni) VALUES (49, 'Casa', -49, 11, 0)")
  DB.execute("INSERT INTO items (id, gruppo_id, topic_id, nome, comprato, creato_da) VALUES (1, 49, 0, 'riso', '', 11)")
  _, r = app("PATCH", "/lista/1/toggle", { gruppo_id: 49, user_id: 11, comprato: true })
  verifica("locale: spunta", r["comprato"] == "MA" && !r.key?("gia_preso"))
  _, r = app("PATCH", "/lista/1/toggle", { gruppo_id: 49, user_id: 22, comprato: true })
  verifica("locale: doppia spunta", r["comprato"] == "MA" && r["gia_preso"] == "MA")
  tocca("mycomprato:1:49:0:0:0:1", 22, anna_nome)
  verifica("locale, bot: resta preso e avvisa", DataManager.comprato?(1) && avviso == "Già preso da MA")
  tocca("mycomprato:1:49:0:0:0:0", 11, "Marco")
  verifica("locale, bot: spunta tolta", !DataManager.comprato?(1))
  tocca("mycomprato:1:49:0:0:0", 11, "Marco")
  verifica("locale, bottone di prima: inverte", DataManager.comprato?(1))
  app("PATCH", "/lista/1/toggle", { gruppo_id: 49, user_id: 11 })
  verifica("locale, app non aggiornata: inverte", !DataManager.comprato?(1))
  DB.execute("DELETE FROM items")

  # --- Altervista irraggiungibile ---
  DB.execute("UPDATE config SET value = 'http://127.0.0.1:1/spesa/' WHERE key = 'altervista_url'")
  verifica("server giù: lo dice", scrivi("+vino", 22, anna_nome).include?("non risponde") && locali.zero?)
  verifica("server giù: app", app("GET", "/lista?gruppo_id=48&user_id=22").first == 502)
ensure
  $stdout = zitto
end
puts "ponte ok"

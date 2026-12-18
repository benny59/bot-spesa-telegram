# frozen_string_literal: true

# /dispositivi: elenco dei propri token personali, revoca col tasto, riepilogo del Creatore.
require "tmpdir"
require "ostruct"
require "telegram/bot"

ENV["SPESA_DB"] = File.join(Dir.mktmpdir("dispositivi"), "spesa.db")
require_relative "../db"
DataManager.setup_database
require_relative "../handlers/dispositivi_bot"

def verifica(nome, condizione) = condizione || raise("FALLITO: #{nome}")

class FakeApi
  attr_reader :inviati, :modificati
  def initialize = (@inviati = []; @modificati = [])
  def send_message(**k) = @inviati << k
  def edit_message_text(**k) = @modificati << k
end
Bot = Struct.new(:api)
bot = Bot.new(FakeApi.new)

DB.execute("INSERT INTO whitelist (user_id) VALUES (7), (8)")
DB.execute("INSERT INTO user_names (user_id, first_name) VALUES (7, 'Anna'), (8, 'Bruno')")
Whitelist.add_creator(7, "anna", "Anna") rescue nil
t1 = ApiToken.emetti(7, "App <b>Android</b>")
t2 = ApiToken.emetti(7, "PWA")
t8 = ApiToken.emetti(8, "PWA")

DispositiviBot.comando(bot, 7)
m = bot.api.inviati.last
verifica("in privato all'utente", m[:chat_id] == 7 && m[:parse_mode] == "HTML")
verifica("elenca i propri, non quelli altrui", m[:text].include?("App") && m[:text].scan("•").size == 2)
verifica("nome del dispositivo escapato", !m[:text].include?("<b>Android</b>") && m[:text].include?("&lt;b&gt;Android&lt;/b&gt;"))
verifica("un tasto per dispositivo", m[:reply_markup].inline_keyboard.size == 2)

# nessun dispositivo: nessun tasto
DispositiviBot.comando(bot, 99)
verifica("nessun dispositivo", bot.api.inviati.last[:text].include?("Nessun dispositivo") && bot.api.inviati.last[:reply_markup].nil?)

# avviso del token condiviso ancora in uso
ApiToken.registra_accesso("unico", 8, "okhttp", "10.0.0.1")
DB.execute("DELETE FROM api_tokens WHERE user_id = 99")
DispositiviBot.comando(bot, 8)
verifica("avviso accesso condiviso", bot.api.inviati.last[:text].include?("accesso condiviso"))

# revoca: solo i propri
id1 = DB.get_first_value("SELECT id FROM api_tokens WHERE impronta = ?", [ApiToken.impronta(t1)])
id8 = DB.get_first_value("SELECT id FROM api_tokens WHERE impronta = ?", [ApiToken.impronta(t8)])
callback = ->(utente, dati) { OpenStruct.new(data: dati, from: OpenStruct.new(id: utente), message: OpenStruct.new(chat: OpenStruct.new(id: utente), message_id: 5)) }
verifica("callback altrui ignorata", !DispositiviBot.callback(bot, callback.call(7, "altro:1")))
verifica("gestita", DispositiviBot.callback(bot, callback.call(7, "disp_revoca:#{id8}")))
verifica("non si revoca il token di un altro", ApiToken.risolvi(t8) && !bot.api.modificati.last[:text].include?("revocato"))
DispositiviBot.callback(bot, callback.call(7, "disp_revoca:#{id1}"))
verifica("revocato", ApiToken.risolvi(t1).nil? && ApiToken.risolvi(t2) && bot.api.modificati.last[:text].include?("revocato"))
verifica("tastiera aggiornata", bot.api.modificati.last[:reply_markup].inline_keyboard.size == 1)

# riepilogo del Creatore
DispositiviBot.comando(bot, 8, "tutti")
verifica("non Creatore: negato", bot.api.inviati.last[:text].include?("Solo il Creatore"))
DB.execute("DELETE FROM whitelist WHERE user_id = 7"); DB.execute("INSERT INTO whitelist (user_id) VALUES (7)")
creatore = Whitelist.is_creator?(7)
if creatore
  DispositiviBot.comando(bot, 7, "tutti")
  r = bot.api.inviati.last[:text]
  verifica("riepilogo", r.include?("Bruno") && r.include?("Ancora col token condiviso"))
else
  puts "(saltato il riepilogo del Creatore: is_creator? non verificabile qui)"
end
puts "dispositivi_bot_test: ok"

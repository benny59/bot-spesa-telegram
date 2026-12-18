# frozen_string_literal: true

# Percorso inverso del ponte (Altervista -> A51), contro un Altervista vero in locale (repo spesa-light):
#   (cd ~/repos/spesa-light && docker compose up -d)
#   ALTERVISTA_PROVA=http://127.0.0.1:8089/spesa/ ruby test/ponte_riporto_test.rb
# Il database dell'A51 è temporaneo: non tocca mai spesa.db né la produzione.
base = ENV["ALTERVISTA_PROVA"].to_s
if base.empty?
  puts "ponte_riporto: saltata (manca ALTERVISTA_PROVA)"
  return
end
abort "solo contro un server in locale" unless base.match?(%r{\Ahttp://(127\.0\.0\.1|localhost)[:/]})

require "tmpdir"
require "stringio"
cartella = Dir.mktmpdir("riporto_test")
ENV["SPESA_DB"] = File.join(cartella, "spesa.db")
ENV["APP_ENV"] = "test"
at_exit { FileUtils.rm_rf(cartella) }

require "telegram/bot"
require_relative "../db"
DataManager.setup_database
DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER, gruppo_id INTEGER, last_seen DATETIME DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (user_id, gruppo_id))")
require_relative "../scripts/ponte"

def verifica(nome, condizione)
  raise "FALLITO: #{nome}" unless condizione

  $stderr.puts "ok  #{nome}"
end

CHAT = -1_001_234_567
libero = AltervistaClient.new(base)
gestore_token = libero.azione("gestore", chiave: "chiave-di-prova-solo-locale", nome: "Marco").fetch("token")
gestore = AltervistaClient.new(base, gestore_token)
remoto = gestore.azione("gruppo_crea", nome: "Ferragosto #{Process.pid}")["gruppi"].map { |g| g["id"] }.max
lista_extra = gestore.azione("lista_crea", gruppo: remoto, nome: "Cucina")["gruppi"].find { |g| g["id"] == remoto }["liste"].first["id"]
marco = gestore.azione("sincronizza")["utente"]["id"]

DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('altervista_url', ?)", [base])
DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('altervista_token', ?)", [gestore_token])
DB.execute("INSERT INTO gruppi (id, nome, chat_id, creato_da, notifiche_operazioni) VALUES (48, 'Ferragosto', ?, 11, 0)", [CHAT])
DB.execute("INSERT INTO topics (chat_id, topic_id, nome) VALUES (?, 0, 'Generale')", [CHAT])
anna_nome = "Anna#{Process.pid}"
[[11, "Marco"], [22, anna_nome], [33, "Ugo"]].each do |id, nome|
  DB.execute("INSERT OR REPLACE INTO user_names (user_id, first_name, initials) VALUES (?, ?, ?)", [id, nome, nome[0, 2].upcase])
  DB.execute("INSERT OR REPLACE INTO whitelist (user_id) VALUES (?)", [id])
  DB.execute("INSERT INTO memberships (user_id, gruppo_id) VALUES (?, 48)", [id])
end
DB.execute("INSERT INTO categorie (gruppo_id, topic_id, nome) VALUES (0, 0, 'Frutta')")
frutta = DB.get_first_value("SELECT id FROM categorie WHERE nome = 'Frutta'")

zitto = $stdout
$stdout = StringIO.new
PonteComandi.abbina(11, marco.to_s, remoto)
PonteComandi.abbina(22, "nuovo", remoto)
PonteComandi.collega(48, remoto)
$stdout = zitto
anna = DB.get_first_value("SELECT remoto_id FROM ponte_utenti WHERE user_id = 22")

# --- dati su Altervista, come li scrivono bot e app ---
scrivi = ->(utente, parametri) { Ponte.chiama(utente, "POST", "/lista", { gruppo_id: remoto, topic_id: 0 }.merge(parametri)) }
scrivi.call(22, { nome: "pane" })
scrivi.call(22, { nome: "mele & Frutta" })
scrivi.call(11, { nome: "uova & Gastronomia" })
scrivi.call(11, { nome: "latte" })
scrivi.call(11, { nome: "sale" })
Ponte.chiama(22, "POST", "/lista", { gruppo_id: remoto, topic_id: lista_extra, nome: "pentola" })
voci = Ponte.chiama(11, "GET", "/lista", { gruppo_id: remoto, topic_id: 0 })
idv = ->(nome) { voci.find { |v| v["nome"] == nome }&.fetch("id") }
Ponte.chiama(22, "PATCH", "/lista/#{idv.call("pane")}/toggle", { gruppo_id: remoto, comprato: true })
Ponte.chiama(11, "DELETE", "/lista/#{idv.call("sale")}", {})
Ponte.chiama(11, "PATCH", "/lista/#{idv.call("latte")}/disponibile", { disponibile: false })
Ponte.chiama(11, "POST", "/modelli", { gruppo_id: remoto, topic_id: 0, nome: "Colazione", items: %w[caffe biscotti] })
locali = -> { DB.get_first_value("SELECT COUNT(*) FROM items WHERE gruppo_id = 48") }

tabelle = -> { gestore.esporta["tabelle"] }

# --- prova a secco: legge, non scrive ---
piano = PonteRiporto.piano(48, tabelle.call)
verifica("blocco: lista «Cucina» senza topic sull'A51", piano[:blocchi].size == 1 && piano[:blocchi][0].include?("Cucina"))
verifica("con un blocco non si applica", (PonteRiporto.applica(piano) rescue :bloccato) == :bloccato && locali.call.zero?)

# un membro che sta solo su Altervista (nessun abbinamento a Telegram) va segnalato
con_ospite = tabelle.call
con_ospite["sl_utenti"] << { "id" => "999", "nome" => "Ospite" }
con_ospite["sl_membri"] << { "gruppo_id" => remoto.to_s, "utente_id" => "999", "in_pausa" => "0" }
piano_ospite = PonteRiporto.piano(48, con_ospite)
verifica("eccezione: chi non ha Telegram", piano_ospite[:solo_altervista] == ["Ospite"] && !piano_ospite[:completo] && piano_ospite[:avvisi].any? { |a| a.include?("resta anche su Altervista") })
verifica("tutti abbinati e nel gruppo: completo", PonteRiporto.piano(48, tabelle.call)[:completo])
DB.execute("DELETE FROM memberships WHERE user_id = 22 AND gruppo_id = 48")
verifica("eccezione: su Altervista ma non nel gruppo Telegram", PonteRiporto.piano(48, tabelle.call)[:fuori_dal_gruppo] == [anna_nome] && !PonteRiporto.piano(48, tabelle.call)[:completo])
DB.execute("INSERT INTO memberships (user_id, gruppo_id) VALUES (22, 48)")

DB.execute("INSERT INTO topics (chat_id, topic_id, nome) VALUES (?, 7, 'cucina')", [CHAT])
piano = PonteRiporto.piano(48, tabelle.call)
verifica("nessun blocco col topic omonimo", piano[:blocchi].empty? && piano[:liste].values.sort == [0, 7])
verifica("6 articoli nel piano (5 + 1 della lista Cucina)", piano[:articoli].size == 6)
verifica("la prova a secco non scrive", locali.call.zero? && DB.get_first_value("SELECT COUNT(*) FROM ponte_importati") == 0)
verifica("a secco da script non scrive", begin
  $stdout = StringIO.new
  PonteComandi.riporta(48, client: gestore)
  $stdout = zitto
  locali.call.zero? && Ponte.esterno?(48)
end)

# --- esecuzione ---
DB.execute("INSERT INTO storico_articoli (gruppo_id, topic_id, nome, conteggio) VALUES (48, 0, 'olio', 5)") # già nello storico dell'A51
copia = PonteRiporto.copia_di_sicurezza
verifica("copia di sicurezza leggibile", File.size(copia) > 0 && SQLite3::Database.new(copia).get_first_value("SELECT COUNT(*) FROM items") == 0)
esito = PonteRiporto.applica(piano)
verifica("riportati 6 articoli", esito[:articoli] == 6 && locali.call == 6 && !esito[:scollegato] && Ponte.esterno?(48))
riga = ->(nome) { DB.get_first_row("SELECT * FROM items WHERE gruppo_id = 48 AND nome = ?", [nome]) }
verifica("autore abbinato a Telegram", riga.call("pane")["creato_da"] == 22 && riga.call("latte")["creato_da"] == 11)
verifica("chi ha comprato", riga.call("pane")["comprato"] == "22" && riga.call("latte")["comprato"] == "")
verifica("cancellato e non disponibile", riga.call("sale")["deleted"] == 1 && riga.call("latte")["disponibile"] == 0 && riga.call("pane")["disponibile"] == 1)
verifica("categoria che esiste sull'A51", DB.get_first_row("SELECT * FROM items WHERE nome = 'mele'")&.fetch("categoria_id") == frutta)
verifica("categoria libera nel nome", riga.call("uova & Gastronomia") && riga.call("uova & Gastronomia")["categoria_id"].nil?)
verifica("lista aggiuntiva nel topic omonimo", riga.call("pentola")["topic_id"] == 7)
verifica("storico (soliti)", DB.get_first_value("SELECT COUNT(*) FROM storico_articoli WHERE gruppo_id = 48") >= 5)
verifica("modello", JSON.parse(DB.get_first_value("SELECT items_raw FROM liste_modello WHERE gruppo_id = 48 AND nome = 'Colazione'")) == %w[caffe biscotti])

# --- ripetere non duplica; i nuovi articoli sì ---
piano2 = PonteRiporto.piano(48, tabelle.call)
verifica("secondo giro: niente da riportare", piano2[:articoli].empty? && piano2[:soliti].empty? && piano2[:modelli].empty?)
scrivi.call(11, { nome: "olio" })
piano3 = PonteRiporto.piano(48, tabelle.call)
verifica("solo l'articolo nuovo", piano3[:articoli].map { |a| a[:nome] } == ["olio"])
piano4 = PonteRiporto.piano(48, tabelle.call)
PonteRiporto.applica(piano4)
verifica("storico: si somma a quello già sull'A51, solo il nuovo uso", DB.get_first_value("SELECT conteggio FROM storico_articoli WHERE gruppo_id = 48 AND nome = 'olio'") == 6)
# gruppo completo: --scollega --elimina-remoto riporta e cancella il gruppo su Altervista
verifica("il gruppo esiste ancora su Altervista", gestore.azione("gestione")["gruppi"].any? { |g| g["id"] == remoto })
$stdout = StringIO.new
PonteComandi.riporta(48, esegui: true, scollega: true, elimina_remoto: true, client: gestore)
rapporto = $stdout.string
$stdout = zitto
verifica("--scollega: il gruppo torna locale", !Ponte.esterno?(48) && locali.call == 7)
verifica("gruppo cancellato su Altervista", gestore.azione("gestione")["gruppi"].none? { |g| g["id"] == remoto })
verifica("rapporto: tutti i membri tornati", rapporto.include?("con tutti i suoi membri"))
verifica("scollegato non si riporta più", (PonteRiporto.piano(48, tabelle.call) rescue :errore) == :errore)

# --- gruppo con un membro senza Telegram: torna sull'A51 ma resta anche su Altervista ---
CHAT2 = -1_001_234_999
remoto2 = gestore.azione("gruppo_crea", nome: "Cena #{Process.pid}")["gruppi"].map { |g| g["id"] }.max
DB.execute("INSERT INTO gruppi (id, nome, chat_id, creato_da, notifiche_operazioni) VALUES (49, 'Cena', ?, 11, 0)", [CHAT2])
DB.execute("INSERT INTO topics (chat_id, topic_id, nome) VALUES (?, 0, 'Generale')", [CHAT2])
[11, 22].each { |u| DB.execute("INSERT INTO memberships (user_id, gruppo_id) VALUES (?, 49)", [u]) }
$stdout = StringIO.new
PonteComandi.abbina(11, marco.to_s, remoto2)
PonteComandi.abbina(22, anna.to_s, remoto2)
PonteComandi.collega(49, remoto2)
$stdout = zitto
ospite_nome = "Ospite#{Process.pid}"
AltervistaClient.new(base).accetta_invito(gestore.azione("invito_crea", gruppo: remoto2)["codice"], ospite_nome)
Ponte.chiama(22, "POST", "/lista", { gruppo_id: remoto2, topic_id: 0, nome: "vino" })
piano_cena = PonteRiporto.piano(49, tabelle.call)
verifica("eccezione reale: il nuovo utente non ha Telegram", piano_cena[:solo_altervista] == [ospite_nome] && !piano_cena[:completo])
$stdout = StringIO.new
rifiuta = begin
  PonteComandi.riporta(49, esegui: true, scollega: true, elimina_remoto: true, client: gestore)
  false
rescue SystemExit
  true
end
$stdout = zitto
verifica("con eccezioni --elimina-remoto si rifiuta, senza scrivere", rifiuta && Ponte.esterno?(49) && DB.get_first_value("SELECT COUNT(*) FROM items WHERE gruppo_id = 49").zero?)
$stdout = StringIO.new
PonteComandi.riporta(49, esegui: true, scollega: true, client: gestore)
rapporto_cena = $stdout.string
$stdout = zitto
verifica("i dati tornano e il gruppo è locale", !Ponte.esterno?(49) && DB.get_first_value("SELECT COUNT(*) FROM items WHERE gruppo_id = 49 AND nome = 'vino'") == 1)
verifica("il gruppo resta su Altervista per chi non ha Telegram", gestore.azione("gestione")["gruppi"].any? { |g| g["id"] == remoto2 })
verifica("rapporto al creatore con le eccezioni", rapporto_cena.include?("resta anche su Altervista") && rapporto_cena.include?(ospite_nome))

# la lista dell'A51 ora è la sua, senza passare da Altervista
verifica("articoli nella lista locale", DataManager.prendi_tutto_ovunque(11).count { |i| i["gruppo_id"] == 48 } >= 1)
puts "ponte_riporto_test: ok"

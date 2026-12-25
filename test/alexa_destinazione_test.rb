# frozen_string_literal: true

require "json"
require "rack/mock"
require "tmpdir"

# Menu del creatore: sceglie in quale gruppo/topic entrano le voci della lista della spesa di Alexa.
Dir.mktmpdir("alexa-destinazione-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    def fallisci(msg) = (warn "FAIL: #{msg}"; exit 1)

    DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER NOT NULL, gruppo_id INTEGER NOT NULL)")
    DB.execute("INSERT INTO gruppi (id, nome, creato_da, chat_id) VALUES (?, ?, ?, ?)", [17, "SPESA", 42, -100])
    DB.execute("INSERT INTO gruppi (id, nome, creato_da, chat_id) VALUES (?, ?, ?, ?)", [18, "Casa", 42, -200])
    DB.execute("INSERT INTO topics (chat_id, topic_id, nome) VALUES (-200, 5, 'Giardino')")
    DB.execute("ALTER TABLE whitelist ADD COLUMN username TEXT")  # in produzione ci sono già
    DB.execute("ALTER TABLE whitelist ADD COLUMN full_name TEXT")
    Whitelist.add_user(42, "creatore", "Creatore")
    Whitelist.add_user(43, "altro", "Altro")
    ax = Ospiti.aggiungi("AX", 17, 42)[:user_id]

    app = Rack::MockRequest.new(Sinatra::Application)
    leggi = ->(uid) { app.get("/alexa/destinazione?user_id=#{uid}") }
    scrivi = ->(uid, **c) { app.post("/alexa/destinazione", input: { user_id: uid }.merge(c).to_json, "CONTENT_TYPE" => "application/json") }

    fallisci("un non creatore non legge") unless leggi.(43).status == 403
    fallisci("un non creatore non scrive") unless scrivi.(43, gruppo_id: 18, topic_id: 0).status == 403

    r = leggi.(42); fallisci("lettura #{r.status} #{r.body}") unless r.status == 200
    d = JSON.parse(r.body)
    fallisci("standard 17/0: #{d.inspect}") unless d["gruppo_id"] == 17 && d["topic_id"] == 0
    casa = d["gruppi"].find { |g| g["id"] == 18 }
    fallisci("topics di Casa: #{casa.inspect}") unless casa && casa["topics"].map { |t| t["topic_id"] }.sort == [0, 5]

    fallisci("topic inesistente") unless scrivi.(42, gruppo_id: 18, topic_id: 9).status == 422
    fallisci("gruppo inesistente") unless scrivi.(42, gruppo_id: 99, topic_id: 0).status == 422

    r = scrivi.(42, gruppo_id: 18, topic_id: 5); fallisci("scrittura #{r.status} #{r.body}") unless r.status == 200
    d = JSON.parse(leggi.(42).body)
    fallisci("salvato: #{d.inspect}") unless d["gruppo_id"] == 18 && d["topic_id"] == 5
    fallisci("AX deve poter scrivere nel gruppo scelto") unless DB.get_first_value("SELECT 1 FROM memberships WHERE user_id = ? AND gruppo_id = 18", [ax])
    fallisci("AX resta anche nel vecchio gruppo") unless DB.get_first_value("SELECT 1 FROM memberships WHERE user_id = ? AND gruppo_id = 17", [ax])

    puts "OK"
  end
end

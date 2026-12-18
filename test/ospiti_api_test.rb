# frozen_string_literal: true

# Endpoint /ospiti (elenco, aggiunta, pausa): solo il Creatore, con token personale.
require "json"
require "rack/mock"
require "tmpdir"

ENV.delete("SPESA_DB")

Dir.mktmpdir("ospiti-api-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    def verifica(nome, condizione) = condizione || raise("FALLITO: #{nome}")

    DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER, gruppo_id INTEGER, last_seen DATETIME DEFAULT CURRENT_TIMESTAMP, PRIMARY KEY (user_id, gruppo_id))")
    %w[username full_name].each { |c| DB.execute("ALTER TABLE whitelist ADD COLUMN #{c} TEXT") unless DB.execute("PRAGMA table_info(whitelist)").any? { |r| r["name"] == c } }
    DB.execute("INSERT INTO whitelist (user_id, added_at) VALUES (11, '2020-01-01'), (22, '2021-01-01')")
    DB.execute("INSERT INTO gruppi (id, nome, chat_id) VALUES (5, 'Natale', -1005)")
    DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('pwa_url', 'https://esempio.test/app/')")
    creatore = ApiToken.emetti(11, "pc")
    altro = ApiToken.emetti(22, "tel")
    app = Rack::MockRequest.new(Sinatra::Application)
    chiama = lambda do |verbo, percorso, token, corpo = nil|
      env = { "HTTP_AUTHORIZATION" => "Bearer #{token}" }
      env.merge!("CONTENT_TYPE" => "application/json", input: corpo.to_json) if corpo
      app.request(verbo, percorso, env)
    end

    verifica("non creatore: elenco 403", chiama.call("GET", "/ospiti?user_id=22", altro).status == 403)
    verifica("non creatore: aggiunta 403", chiama.call("POST", "/ospiti", altro, user_id: 22, gruppo_id: 5, nome: "Luca").status == 403)
    verifica("elenco vuoto", JSON.parse(chiama.call("GET", "/ospiti?user_id=11", creatore).body)["gruppi"].first["ospiti"].empty?)

    r = chiama.call("POST", "/ospiti", creatore, user_id: 11, gruppo_id: 5, nome: "Luca")
    verifica("aggiunta 200 #{r.status} #{r.body}", r.status == 200)
    j = JSON.parse(r.body)
    verifica("link col PIN", j["link"] == "https://esempio.test/app/#pin=#{j['pin']}" && j["nuovo"] == true && j["messaggio"].include?(j["link"]))
    verifica("nome non valido 422", chiama.call("POST", "/ospiti", creatore, user_id: 11, gruppo_id: 5, nome: "<b>").status == 422)
    verifica("gruppo inesistente 422", chiama.call("POST", "/ospiti", creatore, user_id: 11, gruppo_id: 99, nome: "Ugo").status == 422)

    e = JSON.parse(chiama.call("GET", "/ospiti?user_id=11", creatore).body)
    verifica("in elenco", e["gruppi"].first["ospiti"].map { |o| o["nome"] } == ["Luca"])

    verifica("pausa ok", JSON.parse(chiama.call("POST", "/ospiti/pausa", creatore, user_id: 11, gruppo_id: 5, nome: "Luca").body)["ok"] == true)
    e = JSON.parse(chiama.call("GET", "/ospiti?user_id=11", creatore).body)
    verifica("in pausa", e["gruppi"].first["ospiti"].empty? && e["in_pausa"].map { |o| o["nome"] } == ["Luca"])
    verifica("pausa su sconosciuto 422", chiama.call("POST", "/ospiti/pausa", creatore, user_id: 11, gruppo_id: 5, nome: "Nessuno").status == 422)

    r = chiama.call("POST", "/ospiti", creatore, user_id: 11, gruppo_id: 5, nome: "luca")
    verifica("riammesso", JSON.parse(r.body)["nuovo"] == false && JSON.parse(chiama.call("GET", "/ospiti?user_id=11", creatore).body)["gruppi"].first["ospiti"].size == 1)
    verifica("user_id altrui nel corpo 403", chiama.call("POST", "/ospiti", creatore, user_id: 22, gruppo_id: 5, nome: "Zoe").status == 403)

    # id Telegram reale (campo della PWA), foto consentite, eliminazione
    r = chiama.call("POST", "/ospiti", creatore, user_id: 11, gruppo_id: 5, nome: "Vera", telegram_id: "123456789")
    verifica("ospite con id Telegram 200", r.status == 200 && JSON.parse(r.body)["user_id"] == 123_456_789)
    verifica("id reale: foto non bloccate", !Ospiti.senza_telegram?(123_456_789) && Ospiti.ospite?(123_456_789))
    verifica("id sintetico: foto bloccate", Ospiti.senza_telegram?(Ospiti.trova("Luca")))
    verifica("id non numerico 422", chiama.call("POST", "/ospiti", creatore, user_id: 11, gruppo_id: 5, nome: "Zeno", telegram_id: "abc").status == 422)
    DB.execute("INSERT INTO whitelist (user_id, added_at) VALUES (7654321, '2022-01-01')")
    verifica("id di un utente del bot 422", chiama.call("POST", "/ospiti", creatore, user_id: 11, gruppo_id: 5, nome: "Zeno", telegram_id: "7654321").status == 422)
    e = JSON.parse(chiama.call("GET", "/ospiti?user_id=11", creatore).body)
    verifica("l'elenco dice chi ha id reale", e["gruppi"].first["ospiti"].find { |o| o["nome"] == "Vera" }["reale"] == true)

    verifica("elimina: non creatore 403", chiama.call("POST", "/ospiti/elimina", altro, user_id: 22, ospite_id: 123_456_789).status == 403)
    verifica("elimina: un utente normale non si cancella", chiama.call("POST", "/ospiti/elimina", creatore, user_id: 11, ospite_id: 22).status == 404 &&
                                                          !DB.get_first_value("SELECT 1 FROM whitelist WHERE user_id = 22").nil?)
    luca = Ospiti.trova("Luca")
    ApiToken.emetti(luca, "tel di Luca")
    verifica("elimina ospite", chiama.call("POST", "/ospiti/elimina", creatore, user_id: 11, ospite_id: luca).status == 200)
    verifica("tutto cancellato", %w[whitelist user_names memberships ospiti api_tokens].all? { |t| DB.get_first_value("SELECT COUNT(*) FROM #{t} WHERE user_id = ?", [luca]).zero? })
    verifica("l'altro ospite resta", Ospiti.ospite?(123_456_789))

    puts "ospiti_api_test: ok"
  end
end

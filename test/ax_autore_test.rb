# frozen_string_literal: true

require "json"
require "rack/mock"
require "tmpdir"

# Tap sulle iniziali AX: la voce di Alexa passa a chi tocca, un secondo tap la restituisce ad AX.
Dir.mktmpdir("ax-autore-test") do |directory|
  Dir.chdir(directory) do
    ENV["SPESA_DB"] = File.join(directory, "spesa.db")
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    def fallisci(msg) = (warn "FAIL: #{msg}"; exit 1)

    DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER NOT NULL, gruppo_id INTEGER NOT NULL)")
    DB.execute("INSERT INTO gruppi (id, nome, creato_da, chat_id) VALUES (?, ?, ?, ?)", [18, "Casa", 42, -200])
    DB.execute("ALTER TABLE whitelist ADD COLUMN username TEXT")  # in produzione ci sono già
    DB.execute("ALTER TABLE whitelist ADD COLUMN full_name TEXT")
    ax = Ospiti.aggiungi("AX", 18, 42)[:user_id]
    marco = Ospiti.aggiungi("Marco", 18, 42)[:user_id]
    anna = Ospiti.aggiungi("Anna", 18, 42)[:user_id]
    tokens = [marco, anna].to_h { |u| [u, ApiToken.emetti(u, "test")] }
    aggiungi = lambda do |nome, autore|
      DB.execute("INSERT INTO items (gruppo_id, topic_id, creato_da, nome, comprato) VALUES (18, 0, ?, ?, '')", [autore, nome])
      DB.last_insert_row_id
    end
    latte = aggiungi.("latte", ax)
    pane = aggiungi.("pane", anna)

    app = Rack::MockRequest.new(Sinatra::Application)
    auth = ->(u) { { "HTTP_AUTHORIZATION" => "Bearer #{tokens[u]}" } }
    tap_iniziali = lambda do |id, user, prendi|
      app.request("PATCH", "/lista/#{id}/autore", auth.(user).merge(input: { gruppo_id: 18, user_id: user, prendi: prendi }.to_json,
                                                                    "CONTENT_TYPE" => "application/json"))
    end
    stato = lambda do |id|
      voci = JSON.parse(app.get("/lista?gruppo_id=18&user_id=#{marco}", auth.(marco)).body)
      voci.find { |v| v["id"] == id }.values_at("creato_da", "ax")
    end

    fallisci("all'inizio libera #{stato.(latte)}") unless stato.(latte) == [ax, "libero"]
    fallisci("voce normale senza ax") unless stato.(pane) == [anna, nil]

    r = tap_iniziali.(latte, marco, true)
    fallisci("prendi #{r.status} #{r.body}") unless r.status == 200 && stato.(latte) == [marco, "preso"]

    r = tap_iniziali.(latte, anna, true)
    fallisci("secondo arrivato #{r.body}") unless JSON.parse(r.body)["gia_preso"] && stato.(latte) == [marco, "preso"]
    tap_iniziali.(latte, anna, false)
    fallisci("un altro non può restituirla") unless stato.(latte) == [marco, "preso"]

    r = tap_iniziali.(latte, marco, false)
    fallisci("restituisci #{r.status} #{r.body}") unless r.status == 200 && stato.(latte) == [ax, "libero"]

    r = tap_iniziali.(pane, marco, true)
    fallisci("voce non di Alexa #{r.status}") unless r.status == 422 && stato.(pane) == [anna, nil]

    puts "OK"
  end
end

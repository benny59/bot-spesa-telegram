# frozen_string_literal: true

require "json"
require "rack/mock"
require "tmpdir"

# Le due chiamate con cui il poller riporta da noi quello che è stato fatto su Alexa (token personale di AX).
Dir.mktmpdir("alexa-sync-api-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    def fallisci(msg) = (warn "FAIL: #{msg}"; exit 1)

    DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER NOT NULL, gruppo_id INTEGER NOT NULL)")
    DB.execute("INSERT INTO gruppi (id, nome, creato_da, chat_id) VALUES (?, ?, ?, ?)", [18, "Casa", 42, -200])
    DB.execute("ALTER TABLE whitelist ADD COLUMN username TEXT")  # in produzione ci sono già
    DB.execute("ALTER TABLE whitelist ADD COLUMN full_name TEXT")
    ax = Ospiti.aggiungi("AX", 18, 42)[:user_id]
    token = ApiToken.emetti(ax, "alexa-poller (AX)")
    aggiungi = lambda do |nome|
      DB.execute("INSERT INTO items (gruppo_id, topic_id, creato_da, nome, comprato) VALUES (18, 0, 42, ?, '')", [nome])
      DB.last_insert_row_id
    end
    latte = aggiungi.("latte")
    pane = aggiungi.("pane")

    app = Rack::MockRequest.new(Sinatra::Application)
    auth = { "HTTP_AUTHORIZATION" => "Bearer #{token}" }

    r = app.delete("/lista/#{latte}?gruppo_id=18&user_id=#{ax}", auth)
    fallisci("cancella #{r.status} #{r.body}") unless r.status == 200
    fallisci("latte va cancellato (annullabile)") unless DB.get_first_value("SELECT deleted FROM items WHERE id = ?", [latte]) == 1

    2.times do
      r = app.request("PATCH", "/lista/#{pane}/toggle", auth.merge(input: { gruppo_id: 18, user_id: ax, comprato: true }.to_json,
                                                                  "CONTENT_TYPE" => "application/json"))
      fallisci("comprato #{r.status} #{r.body}") unless r.status == 200
    end
    fallisci("pane resta comprato da AX") unless DB.get_first_value("SELECT comprato FROM items WHERE id = ?", [pane]).to_s == ax.to_s

    puts "OK"
  end
end

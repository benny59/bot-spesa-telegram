# frozen_string_literal: true

require "json"
require "rack/mock"
require "tmpdir"

# POST /lista con "avviso": testo al posto del solito messaggio al gruppo, "" = nessun messaggio
# (importazione automatica dalla lista Alexa). Senza il campo l'avviso parte come sempre.
Dir.mktmpdir("aggiunta-avviso-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    def fallisci(msg) = (warn "FAIL: #{msg}"; exit 1)

    $avvisi = []
    define_method(:notifica_gruppo) { |gruppo_id, topic_id, testo, force: false| $avvisi << [gruppo_id, topic_id, testo] }

    DB.execute("CREATE TABLE memberships (user_id INTEGER NOT NULL, gruppo_id INTEGER NOT NULL)")
    DB.execute("INSERT INTO gruppi (id, nome, creato_da, chat_id) VALUES (?, ?, ?, ?)", [7, "SPESA", 42, -100123])
    DB.execute("INSERT INTO memberships (user_id, gruppo_id) VALUES (?, ?)", [42, 7])

    def aggiungi(**body)
      risposta = Rack::MockRequest.new(Sinatra::Application)
                                  .post("/lista", input: { gruppo_id: 7, user_id: 42 }.merge(body).to_json, "CONTENT_TYPE" => "application/json")
      fallisci("POST /lista -> #{risposta.status} #{risposta.body}") unless risposta.status == 201
      JSON.parse(risposta.body)["item_ids"]
    end

    aggiungi(nome: "pane")
    fallisci("senza campo l'avviso standard deve partire: #{$avvisi.inspect}") unless $avvisi.size == 1 && $avvisi[0][2].include?("ha aggiunto: pane")

    $avvisi.clear
    ids = aggiungi(nome: "salame & Alexa", avviso: "Alexa ha inserito salame")
    fallisci("testo scelto: #{$avvisi.inspect}") unless $avvisi == [[7, 0, "Alexa ha inserito salame"]]
    fallisci("l'articolo deve essere stato aggiunto") unless ids.size == 1

    $avvisi.clear
    aggiungi(nome: "olio", avviso: "<b>x</b> & y")
    fallisci("il testo scelto va protetto dall'HTML: #{$avvisi.inspect}") unless $avvisi[0][2] == "&lt;b&gt;x&lt;/b&gt; &amp; y"

    $avvisi.clear
    ids = aggiungi(nome: "latte", avviso: "")
    fallisci("avviso vuoto: nessun messaggio, trovati #{$avvisi.inspect}") unless $avvisi.empty? && ids.size == 1

    $avvisi.clear
    aggiungi(nome: "uova", avviso: true)
    fallisci("un valore non testuale non cambia nulla: #{$avvisi.inspect}") unless $avvisi.size == 1 && $avvisi[0][2].include?("ha aggiunto")

    puts "OK"
  end
end

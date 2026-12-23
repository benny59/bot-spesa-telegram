# frozen_string_literal: true

require "tmpdir"

# Un articolo cancellato (deleted = 1) non deve "assorbire" un nuovo inserimento con lo stesso nome:
# prima il doppione veniva abbinato al cancellato e l'articolo non ricompariva mai in lista.
Dir.mktmpdir("riaggiunta-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)

    def fallisci(msg) = (warn "FAIL: #{msg}"; exit 1)

    DB.execute("INSERT INTO gruppi (id, nome, creato_da, chat_id) VALUES (?, ?, ?, ?)", [7, "SPESA", 42, -100123])

    primo = DataManager.aggiungi_articoli(gruppo_id: 7, user_id: 42, items_text: "earl grey")
    DB.execute("UPDATE items SET deleted = 1 WHERE id = ?", [primo[0]])

    secondo = DataManager.aggiungi_articoli(gruppo_id: 7, user_id: 99, items_text: "earl grey")
    fallisci("deve nascere un articolo nuovo: #{primo} / #{secondo}") if secondo[0] == primo[0]
    autore = DB.get_first_value("SELECT creato_da FROM items WHERE id = ?", [secondo[0]])
    fallisci("autore #{autore}") unless autore == 99

    terzo = DataManager.aggiungi_articoli(gruppo_id: 7, user_id: 99, items_text: "earl grey")
    fallisci("un articolo attivo resta un doppione: #{secondo} / #{terzo}") unless terzo[0] == secondo[0]

    puts "OK"
  end
end

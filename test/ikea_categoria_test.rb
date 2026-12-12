# frozen_string_literal: true

require "tmpdir"

# Un articolo aggiunto con un link IKEA va nella categoria IKEA, se non ne viene scelta un'altra.
Dir.mktmpdir("ikea-categoria-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)

    def fallisci(msg) = (warn "FAIL: #{msg}"; exit 1)

    DB.execute("INSERT INTO gruppi (id, nome, chat_id, creato_da) VALUES (1, 'Test', -1001, 42)")
    link = "https://www.ikea.com/it/it/p/smasporre-piumino-4-stagioni-00621839/"

    def aggiungi(nome, **extra)
      id = DataManager.aggiungi_articoli(gruppo_id: 1, user_id: 42, items_text: nome, **extra).first
      DB.get_first_row("SELECT i.nome, c.nome AS categoria FROM items i LEFT JOIN categorie c ON c.id = i.categoria_id WHERE i.id = ?", [id])
    end

    # nessuna categoria IKEA: effimera (il bot la mostra come "Ikea")
    r = aggiungi("Piumino", link_url: link)
    fallisci("effimera: #{r.inspect}") unless r["nome"] == "Piumino & IKEA" && r["categoria"].nil?

    r = aggiungi("Cuscino & Casa", link_url: link)
    fallisci("categoria scritta a mano: #{r.inspect}") unless r["nome"] == "Cuscino & Casa"

    r = aggiungi("Pane", link_url: "https://www.tigros.it/product/pane")
    fallisci("link di un altro negozio: #{r.inspect}") unless r["nome"] == "Pane"

    r = aggiungi("Maglia", link_url: "https://www.decathlon.it/p/maglia-termica/302806/c335m8807917")
    fallisci("Decathlon: #{r.inspect}") unless r["nome"] == "Maglia & Decathlon"

    DB.execute("INSERT INTO categorie (gruppo_id, topic_id, nome) VALUES (0, 0, 'Bagno')")
    bagno = DB.last_insert_row_id
    r = aggiungi("Tappetino", link_url: link, categoria_id: bagno)
    fallisci("categoria scelta: #{r.inspect}") unless r["nome"] == "Tappetino" && r["categoria"] == "Bagno"

    DB.execute("INSERT INTO categorie (gruppo_id, topic_id, nome) VALUES (0, 0, 'IKEA')")
    r = aggiungi("Lampada", link_url: link)
    fallisci("categoria fissa: #{r.inspect}") unless r["nome"] == "Lampada" && r["categoria"] == "Ikea"

    puts "OK"
  end
end

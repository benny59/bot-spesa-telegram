# frozen_string_literal: true

require "tmpdir"

Dir.mktmpdir("carte-visibili-test") do |directory|
  Dir.chdir(directory) do
    ENV.delete("SPESA_DB")
    require File.expand_path("../db", __dir__)

    DB.execute("CREATE TABLE IF NOT EXISTS memberships (user_id INTEGER, gruppo_id INTEGER, PRIMARY KEY (user_id, gruppo_id))")
    DB.execute("INSERT INTO memberships (user_id, gruppo_id) VALUES (1, 10), (1, 20), (2, 10), (2, 20), (2, 30)")
    DB.execute("INSERT INTO carte_fedelta (id, user_id, nome, codice) VALUES
      (1, 1, 'mia-privata', 'a'), (2, 1, 'mia-in-10', 'b'), (3, 1, 'mia-in-20', 'c'),
      (4, 2, 'sua-in-10', 'd'), (5, 2, 'sua-in-20', 'e'), (6, 2, 'sua-in-30', 'f'), (7, 2, 'sua-privata', 'g')")
    DB.execute("INSERT INTO gruppo_carte_collegamenti (gruppo_id, carta_id, added_by) VALUES
      (10, 2, 1), (20, 3, 1), (10, 4, 2), (20, 5, 2), (30, 6, 2)")

    colori = lambda do |user, gruppo = 0|
      DataManager.carte_visibili(user, gruppo).to_h do |c|
        [c["id"], c["is_mia"] == 0 ? "blu" : (c["is_condivisa"] == 1 ? "verde" : "giallo")]
      end
    end
    atteso = lambda do |ottenuto, previsto, caso|
      raise "#{caso}: #{ottenuto} invece di #{previsto}" unless ottenuto == previsto
    end

    atteso.call(colori.call(1, 10), { 1 => "giallo", 2 => "verde", 3 => "giallo", 4 => "blu" }, "nel gruppo")
    atteso.call(colori.call(1), { 1 => "giallo", 2 => "giallo", 3 => "giallo", 4 => "blu", 5 => "blu" }, "senza gruppo")
    atteso.call(DataManager.carte_visibili(nil, 10).map { |c| c["id"] }.sort, [2, 4], "chat di gruppo")
    atteso.call(DataManager.carte_visibili(1).find { |c| c["id"] == 5 }["gruppi"], [20], "solo i miei gruppi")

    # "LE MIE CARTE" segue il gruppo attivo in privato
    require "telegram/bot"
    require File.expand_path("../models/carte_fedelta_gruppo", __dir__)
    DB.execute("INSERT INTO gruppi (id, nome, chat_id) VALUES (10, 'Natale', -10), (20, 'Altro', -20)")
    DataManager.salva_config_utente(1, { "db_id" => 10 })
    tasti = nil
    api = Object.new
    api.define_singleton_method(:send_message) { |**a| tasti = a[:reply_markup].inline_keyboard.flatten.map(&:text) }
    bot = Struct.new(:api).new(api)
    CarteFedeltaGruppo.show_group_cards(bot, nil, 1, 1)
    atteso.call(tasti.grep(/🟢/), ["🟢 mia-in-10"], "in privato, gruppo attivo")
    CarteFedeltaGruppo.show_group_cards(bot, 20, 1, 1)
    atteso.call(tasti.grep(/🟢/), ["🟢 mia-in-20"], "il gruppo del tasto vince su quello attivo")
    DataManager.salva_config_utente(1, { "db_id" => 20 })
    CarteFedeltaGruppo.show_group_cards(bot, nil, -10, 1)
    atteso.call(tasti.grep(/-in-/), ["mia-in-10", "sua-in-10"], "in chat di gruppo conta la chat")

    puts "carte_visibili_test OK"
  end
end

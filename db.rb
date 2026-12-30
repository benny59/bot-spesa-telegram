# db.rb
require "sqlite3"
require "json"
require "time"
require "set"
require_relative "models/ikea_client"
require_relative "models/decathlon_client"
require_relative "models/amazon_client"
require_relative "models/gtin"
# Negozi i cui link, senza una categoria scelta, hanno la propria (CATEGORIA)
NEGOZI_CON_CATEGORIA = [IkeaClient, DecathlonClient, AmazonClient].freeze
DB_PATH = ENV["SPESA_DB"].to_s.empty? ? "spesa.db" : ENV["SPESA_DB"]

# ==============================================================================
# INIZIALIZZAZIONE SCHEMA (STRUTTURA ESISTENTE - NON TOCCARE)
# ==============================================================================
def init_db
  db = SQLite3::Database.new(DB_PATH)
  db.results_as_hash = true

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS config (
      key TEXT PRIMARY KEY,
      value TEXT
    );
  SQL
  # Aggiungi questo dentro init_db in db.rb, prima della chiusura del metodo
  db.execute <<-SQL
  CREATE TABLE IF NOT EXISTS item_images (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    item_id INTEGER,
    file_id TEXT,
    file_unique_id TEXT,
    creato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (item_id) REFERENCES items (id) ON DELETE CASCADE
  );
SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS gruppi (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      nome TEXT,
      creato_da INTEGER,
      chat_id INTEGER UNIQUE,
      notifiche_operazioni INTEGER NOT NULL DEFAULT 1,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL

  gruppi_columns = db.execute("PRAGMA table_info(gruppi)").map { |row| row["name"] }
  unless gruppi_columns.include?("notifiche_operazioni")
    db.execute("ALTER TABLE gruppi ADD COLUMN notifiche_operazioni INTEGER NOT NULL DEFAULT 1")
  end

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS topics (
      chat_id INTEGER,
      topic_id INTEGER,
      nome TEXT,
      PRIMARY KEY (chat_id, topic_id)
    );
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS categorie (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      gruppo_id INTEGER,
      topic_id INTEGER DEFAULT 0,
      nome TEXT NOT NULL,
      creato_da INTEGER,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
      UNIQUE(gruppo_id, topic_id, nome)
    );
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS user_names (
      user_id INTEGER PRIMARY KEY,
      first_name TEXT,
      last_name TEXT,
      initials TEXT,
      aggiornato_il DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS items (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      gruppo_id INTEGER,
      topic_id INTEGER DEFAULT 0,
      creato_da INTEGER,
      nome TEXT,
      gtin TEXT,
      link_url TEXT,
      categoria_id INTEGER,
      comprato TEXT DEFAULT '',
      deleted INTEGER NOT NULL DEFAULT 0,
      disponibile INTEGER NOT NULL DEFAULT 1,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
      FOREIGN KEY (gruppo_id) REFERENCES gruppi (id),
      FOREIGN KEY (categoria_id) REFERENCES categorie (id)
    );
  SQL

  columns = db.execute("PRAGMA table_info(items)").map { |row| row["name"] }
  unless columns.include?("categoria_id")
    db.execute("ALTER TABLE items ADD COLUMN categoria_id INTEGER")
  end
  unless columns.include?("disponibile")
    db.execute("ALTER TABLE items ADD COLUMN disponibile INTEGER NOT NULL DEFAULT 1")
  end
  unless columns.include?("link_url")
    db.execute("ALTER TABLE items ADD COLUMN link_url TEXT")
  end
  unless columns.include?("gtin")
    db.execute("ALTER TABLE items ADD COLUMN gtin TEXT")
  end
  # Voce di Alexa presa in carico da una persona: qui resta l'id di AX, per potergliela restituire
  unless columns.include?("ax_id")
    db.execute("ALTER TABLE items ADD COLUMN ax_id INTEGER")
  end

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS prodotti (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      gtin TEXT NOT NULL UNIQUE,
      descrizione TEXT,
      metadata_json TEXT,
      fonte TEXT,
      ultimo_controllo DATETIME,
      ultimo_aggiornamento DATETIME
    );
  SQL

  prodotti_columns = db.execute("PRAGMA table_info(prodotti)").map { |row| row["name"] }
  {
    "metadata_json" => "TEXT",
    "fonte" => "TEXT",
    "ultimo_controllo" => "DATETIME",
    "ultimo_aggiornamento" => "DATETIME",
    "descrizione_origine" => "TEXT",   # preferito > storico > scontrino (vedi DataManager.imposta_descrizione)
    "creato_il" => "DATETIME"          # quando il prodotto è entrato nel catalogo (per la pulizia dei non usati)
  }.each do |name, type|
    db.execute("ALTER TABLE prodotti ADD COLUMN #{name} #{type}") unless prodotti_columns.include?(name)
  end
  # I prodotti già presenti partono dal giorno della migrazione; i nuovi prendono la data dal trigger.
  db.execute("UPDATE prodotti SET creato_il = datetime('now') WHERE creato_il IS NULL")
  db.execute <<-SQL
    CREATE TRIGGER IF NOT EXISTS trg_prodotti_creato_il AFTER INSERT ON prodotti
    WHEN NEW.creato_il IS NULL
    BEGIN
      UPDATE prodotti SET creato_il = datetime('now') WHERE id = NEW.id;
    END;
  SQL

  # Recupera l'identità solo quando il valore storico individua un utente senza ambiguità.
  db.execute <<-SQL
    UPDATE items
    SET comprato = CAST((
      SELECT MIN(u.user_id)
      FROM user_names u
      WHERE UPPER(TRIM(u.initials)) = UPPER(TRIM(items.comprato))
      HAVING COUNT(*) = 1
    ) AS TEXT)
    WHERE COALESCE(TRIM(comprato), '') != ''
      AND TRIM(comprato) GLOB '*[^0-9]*'
      AND (
        SELECT COUNT(*)
        FROM user_names u
        WHERE UPPER(TRIM(u.initials)) = UPPER(TRIM(items.comprato))
      ) = 1;
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS pending_actions (
      chat_id INTEGER,
      topic_id INTEGER DEFAULT 0,
      action TEXT,
      gruppo_id INTEGER DEFAULT 0,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
      PRIMARY KEY (chat_id, topic_id)
    );
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS whitelist (
      user_id INTEGER PRIMARY KEY,
      added_by INTEGER,
      added_at DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS carte_fedelta (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      user_id INTEGER,
      nome TEXT,
      codice TEXT,
      formato TEXT,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL

  db.execute <<-SQL
  CREATE TABLE IF NOT EXISTS storico_articoli (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    gruppo_id INTEGER,
    topic_id INTEGER DEFAULT 0,
    nome TEXT,
    link_url TEXT,
    conteggio INTEGER DEFAULT 0,
    creato_da INTEGER,
    comprato_da INTEGER,
    last_categoria_id INTEGER,
    ultima_aggiunta DATETIME,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    updated_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(nome, gruppo_id, topic_id),
    FOREIGN KEY (gruppo_id) REFERENCES gruppi(id) ON DELETE CASCADE,
    FOREIGN KEY (last_categoria_id) REFERENCES categorie(id)
  );
SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS categoria_stats (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      gruppo_id INTEGER NOT NULL,
      topic_id INTEGER NOT NULL DEFAULT 0,
      categoria_id INTEGER,
      categoria_nome TEXT,
      tipo TEXT NOT NULL CHECK(tipo IN ('canonica', 'effimera')),
      conteggio INTEGER NOT NULL DEFAULT 0,
      ultima_aggiunta DATETIME,
      created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
      updated_at DATETIME DEFAULT CURRENT_TIMESTAMP,
      UNIQUE(gruppo_id, topic_id, categoria_id, tipo),
      UNIQUE(gruppo_id, topic_id, categoria_nome, tipo)
    );
  SQL

  storico_columns = db.execute("PRAGMA table_info(storico_articoli)").map { |row| row["name"] }
  unless storico_columns.include?("creato_da")
    db.execute("ALTER TABLE storico_articoli ADD COLUMN creato_da INTEGER")
  end
  unless storico_columns.include?("comprato_da")
    db.execute("ALTER TABLE storico_articoli ADD COLUMN comprato_da INTEGER")
  end

  db.execute <<-SQL
    UPDATE storico_articoli
    SET comprato_da = (
      SELECT MIN(u.user_id)
      FROM user_names u
      WHERE UPPER(TRIM(u.initials)) = UPPER(TRIM(storico_articoli.comprato_da))
      HAVING COUNT(*) = 1
    )
    WHERE COALESCE(TRIM(comprato_da), '') != ''
      AND CAST(comprato_da AS TEXT) GLOB '*[^0-9]*'
      AND (
        SELECT COUNT(*)
        FROM user_names u
        WHERE UPPER(TRIM(u.initials)) = UPPER(TRIM(storico_articoli.comprato_da))
      ) = 1;
  SQL

  storico_columns = db.execute("PRAGMA table_info(storico_articoli)").map { |row| row["name"] }
  unless storico_columns.include?("link_url")
    db.execute("ALTER TABLE storico_articoli ADD COLUMN link_url TEXT")
  end
  unless storico_columns.include?("last_categoria_id")
    db.execute("ALTER TABLE storico_articoli ADD COLUMN last_categoria_id INTEGER")
  end
  unless storico_columns.include?("last_file_id")
    db.execute("ALTER TABLE storico_articoli ADD COLUMN last_file_id TEXT")
  end
  unless storico_columns.include?("last_file_unique_id")
    db.execute("ALTER TABLE storico_articoli ADD COLUMN last_file_unique_id TEXT")
  end
  unless storico_columns.include?("metadata_json")
    db.execute("ALTER TABLE storico_articoli ADD COLUMN metadata_json TEXT")
  end

  # Alias: altre denominazioni dello stesso prodotto (descrizioni da scontrino, nomi liberi degli utenti).
  # Testo normalizzato (senza accenti/maiuscole), un solo record per (gtin, negozio, alias): il DB resta compatto.
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS prodotto_alias (
      gtin TEXT NOT NULL,
      alias TEXT NOT NULL,
      negozio TEXT NOT NULL DEFAULT '',
      fonte TEXT,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
      PRIMARY KEY (gtin, negozio, alias),
      FOREIGN KEY (gtin) REFERENCES prodotti(gtin) ON DELETE CASCADE
    );
  SQL
  db.execute "CREATE INDEX IF NOT EXISTS idx_prodotto_alias_alias ON prodotto_alias (alias);"

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS storico_articolo_prodotti (
      storico_articolo_id INTEGER NOT NULL,
      gtin TEXT NOT NULL,
      utilizzi INTEGER NOT NULL DEFAULT 0,
      acquisti_confermati INTEGER NOT NULL DEFAULT 0,
      ultimo_utilizzo DATETIME,
      ultimo_acquisto DATETIME,
      PRIMARY KEY (storico_articolo_id, gtin),
      FOREIGN KEY (storico_articolo_id) REFERENCES storico_articoli(id) ON DELETE CASCADE,
      FOREIGN KEY (gtin) REFERENCES prodotti(gtin)
    );
  SQL

  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS gruppo_carte_collegamenti (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      gruppo_id INTEGER NOT NULL,
      carta_id INTEGER NOT NULL,
      added_by INTEGER NOT NULL,
      created_at TEXT DEFAULT CURRENT_TIMESTAMP,
      FOREIGN KEY (gruppo_id) REFERENCES gruppi(id) ON DELETE CASCADE,
      FOREIGN KEY (carta_id) REFERENCES carte_fedelta(id) ON DELETE CASCADE,
      UNIQUE(gruppo_id, carta_id)
    );
  SQL

  # Indici per performance
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS link_pins (
      pin TEXT PRIMARY KEY,
      user_id INTEGER NOT NULL,
      first_name TEXT NOT NULL,
      created_at DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL

  # Token personali dell'API: uno per dispositivo di ogni utente. Si salva solo l'impronta SHA-256.
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS api_tokens (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      user_id INTEGER NOT NULL,
      dispositivo TEXT NOT NULL DEFAULT '',
      impronta TEXT NOT NULL UNIQUE,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
      ultimo_uso DATETIME,
      revocato INTEGER NOT NULL DEFAULT 0
    );
  SQL

  # Ospiti: persone senza Telegram aggiunte dal Creatore a un gruppo (id sintetici, vedi models/ospiti.rb).
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS ospiti (
      user_id INTEGER PRIMARY KEY,
      nome TEXT NOT NULL,
      creato_da INTEGER,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL
  # reale = 1: l'ospite ha il suo vero id Telegram (inserito dal Creatore); 0: id sintetico, senza Telegram
  unless db.execute("PRAGMA table_info(ospiti)").any? { |r| r["name"] == "reale" }
    db.execute("ALTER TABLE ospiti ADD COLUMN reale INTEGER NOT NULL DEFAULT 0")
  end

  # Registro degli accessi senza token personale: chi usa ancora il token unico (o quello del bot)
  # e chi bussa con un token sbagliato. Serve a sapere quando si può chiudere il token unico.
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS api_accessi (
      tipo TEXT NOT NULL,            -- 'unico' | 'bot' | 'rifiutato'
      user_id INTEGER NOT NULL DEFAULT 0,  -- dichiarato dal client (non verificato); 0 se assente
      agente TEXT NOT NULL DEFAULT '',     -- User-Agent per unico/bot, indirizzo per rifiutato
      ultimo_ip TEXT NOT NULL DEFAULT '',
      primo_uso DATETIME DEFAULT CURRENT_TIMESTAMP,
      ultimo_uso DATETIME DEFAULT CURRENT_TIMESTAMP,
      conteggio INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (tipo, user_id, agente)
    );
  SQL

  # "Oggi" = item urgenti per la giornata: flag condiviso nel gruppo, senza toccare items.
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS oggi (
      item_id INTEGER PRIMARY KEY,
      impostato_da INTEGER,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL
  # Qualunque cancellazione di un item (scopetta, undo, cleanup) toglie anche il marcatore.
  db.execute <<-SQL
    CREATE TRIGGER IF NOT EXISTS trg_items_delete_oggi AFTER DELETE ON items
    BEGIN
      DELETE FROM oggi WHERE item_id = OLD.id;
    END;
  SQL

  db.execute "CREATE INDEX IF NOT EXISTS idx_items_gruppo_topic ON items (gruppo_id, topic_id);"
  db.execute "CREATE INDEX IF NOT EXISTS idx_items_categoria ON items (categoria_id);"
  db.execute "CREATE INDEX IF NOT EXISTS idx_items_gtin ON items (gtin);"
  db.execute "CREATE INDEX IF NOT EXISTS idx_categorie_gruppo_topic ON categorie (gruppo_id, topic_id, nome);"
  db.execute "CREATE INDEX IF NOT EXISTS idx_categoria_stats_group_topic ON categoria_stats (gruppo_id, topic_id, tipo, categoria_id, categoria_nome);"
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS liste_modello (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      gruppo_id INTEGER NOT NULL DEFAULT 0,
      topic_id INTEGER NOT NULL DEFAULT 0,
      nome TEXT NOT NULL,
      items_raw TEXT NOT NULL,
      creato_da INTEGER,
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
      aggiornato_il DATETIME DEFAULT CURRENT_TIMESTAMP,
      UNIQUE(gruppo_id, topic_id, nome)
    );
  SQL
  db.execute "CREATE INDEX IF NOT EXISTS idx_liste_modello_gruppo_topic ON liste_modello (gruppo_id, topic_id);"

  db.execute "CREATE INDEX IF NOT EXISTS idx_pending_actions_chat_topic ON pending_actions (chat_id, topic_id);"
  db.execute "CREATE INDEX IF NOT EXISTS idx_storico_gruppo_topic ON storico_articoli (gruppo_id, topic_id, conteggio DESC, ultima_aggiunta DESC);"
  db.execute "CREATE INDEX IF NOT EXISTS idx_storico_nome_gruppo ON storico_articoli (nome, gruppo_id, topic_id);"
  db.execute "CREATE INDEX IF NOT EXISTS idx_storico_last_categoria ON storico_articoli (gruppo_id, topic_id, LOWER(nome), last_categoria_id);"

  # Album foto aperti da 📸 (per poterli chiudere/riaprire senza lasciare messaggi)
  db.execute <<-SQL
    CREATE TABLE IF NOT EXISTS photo_albums (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      chat_id INTEGER NOT NULL,
      thread_id INTEGER NOT NULL DEFAULT 0,
      gruppo_id INTEGER,
      topic_id INTEGER,
      tutti INTEGER NOT NULL DEFAULT 0,
      message_ids TEXT NOT NULL DEFAULT '[]',
      creato_il DATETIME DEFAULT CURRENT_TIMESTAMP
    );
  SQL

  puts "✅ [DB] Database inizializzato correttamente."
  db
end

# Oggetto globale accessibile da tutta l'applicazione
DB = init_db

# ==============================================================================
# CLASSE DATA_MANAGER (MONITOR ARCHITETTURALE)
# ==============================================================================
class DataManager
  CONFIG_PREFERITI_PREFISSO = '__botspesa_favorites_backup__'.freeze
  CONFIG_PREFERITI_NOME = "#{CONFIG_PREFERITI_PREFISSO} & config".freeze

  def self.config_preferiti?(nome)
    nome.to_s.start_with?(CONFIG_PREFERITI_PREFISSO)
  end

  def self.backup_database
    require 'fileutils'
    backup_dir = "data/backups"
    FileUtils.mkdir_p(backup_dir)
    
    timestamp = Time.now.strftime("%Y%m%d_%H%M%S")
    backup_file = File.join(backup_dir, "spesa_#{timestamp}.db")
    
    if File.exist?(DB_PATH)
      FileUtils.cp(DB_PATH, backup_file)
      puts "✅ [DB] Backup creato con successo: #{backup_file}"
      return backup_file
    else
      puts "❌ [DB] File database non trovato, impossibile creare il backup"
      return nil
    end
  end

  def self.setup_database
    puts "[DATA_MONITOR] 🔍 Verifica integrità database..."
    # Chiamiamo la funzione init_db che abbiamo già nel file
    init_db
  end

  # ----------------------------------------------------------------------------
  # GESTIONE CARRELLO (Soluzione B)
  # ----------------------------------------------------------------------------

  # Spunta un articolo (mette nel carrello)
  def self.spunta_articolo(item_id, user_id)
    initials = DB.get_first_value("SELECT initials FROM user_names WHERE user_id = ?", [user_id]).to_s.strip
    initials = "U" if initials.empty?
    puts "[DATA_MONITOR] 🛒 Articolo #{item_id} messo nel carrello da #{user_id} (#{initials})"
    DB.execute("UPDATE items SET comprato = ? WHERE id = ?", [user_id, item_id])
    initials
  end

  # Ripristina un articolo (toglie dal carrello)
  def self.despunta_articolo(item_id)
    puts "[DATA_MONITOR] 🔄 Articolo #{item_id} rimosso dal carrello"
    DB.execute("UPDATE items SET comprato = '' WHERE id = ?", [item_id])
  end

  def self.comprato?(item_id)
    res = DB.get_first_value("SELECT comprato FROM items WHERE id = ?", [item_id])
    res && res != ""
  end

  def self.item_deleted?(item_id)
    DB.get_first_value("SELECT deleted FROM items WHERE id = ?", [item_id]).to_i == 1
  end

  def self.item_unavailable?(item_id)
    DB.get_first_value("SELECT COALESCE(disponibile, 1) FROM items WHERE id = ?", [item_id]).to_i == 0
  end

  def self.build_item_action_message(actor, item_name, action)
    ItemActionMessage.text_for(actor, item_name, action)
  end

  def self.build_item_edit_message(actor, item_name, previous_name, new_name, previous_category = nil, new_category = nil)
    ItemActionMessage.edit_text_for(actor, item_name, previous_name, new_name, previous_category, new_category)
  end

  def self.set_disponibile(item_id, disponibile)
    item_id = item_id.to_i
    return false if item_id <= 0

    available = (disponibile == true || disponibile == 1 || disponibile.to_s == "true") ? 1 : 0
    DB.execute("UPDATE items SET disponibile = ? WHERE id = ?", [available, item_id])
    DB.changes > 0
  end

  def self.set_oggi(item_id, oggi, user_id = nil)
    item_id = item_id.to_i
    return false if item_id <= 0

    if oggi == true || oggi == 1 || oggi.to_s == "true"
      DB.execute("INSERT OR IGNORE INTO oggi (item_id, impostato_da) VALUES (?, ?)", [item_id, user_id])
    else
      DB.execute("DELETE FROM oggi WHERE item_id = ?", [item_id])
    end
    true
  end

  # Valorizza row['oggi'] (1/0) sugli item già caricati, con una sola query.
  def self.annota_oggi(items)
    ids = items.map { |i| i['id'] }.compact
    marcati = ids.empty? ? [] : DB.execute("SELECT item_id FROM oggi WHERE item_id IN (#{ids.map { '?' }.join(',')})", ids).map { |r| r['item_id'] }
    items.each { |i| i['oggi'] = marcati.include?(i['id']) ? 1 : 0 }
    items
  end

  def self.toggle_disponibile(item_id)
    item_id = item_id.to_i
    return false if item_id <= 0

    current = DB.get_first_value("SELECT COALESCE(disponibile, 1) FROM items WHERE id = ?", [item_id]).to_i
    set_disponibile(item_id, current == 0)
  end

  # In db.rb (classe DataManager)
  def self.recupera_nomi_contesto(g_id, t_id)
    return { nome: "Privata", topic: "Lista Personale" } if g_id == 0

    # Recupero info Gruppo
    gruppo = DB.get_first_row("SELECT nome, chat_id FROM gruppi WHERE id = ?", [g_id])
    return { nome: "Gruppo #{g_id}", topic: "" } unless gruppo

    g_nome = gruppo["nome"]
    c_id = gruppo["chat_id"]

    # Recupero nome Topic (anche per 0)
    t_nome = DB.get_first_value("SELECT nome FROM topics WHERE chat_id = ? AND topic_id = ?", [c_id, t_id])

    { nome: g_nome, topic: t_nome || (t_id == 0 ? "Generale" : t_id.to_s) }
  end

  def self.cleanup_categoria_temporanea_se_orfana(categoria_id)
    categoria_id = categoria_id.to_i
    return false if categoria_id <= 0

    categoria = DB.get_first_row("SELECT id, nome FROM categorie WHERE id = ?", [categoria_id])
    return false unless categoria

    nome = categoria["nome"].to_s.strip
    return false if nome.empty?
    return false if nome == self.categoria_nome_canonica(nome)
    return false if DB.get_first_value("SELECT COUNT(*) FROM items WHERE categoria_id = ?", [categoria_id]).to_i > 0

    DB.execute("DELETE FROM categorie WHERE id = ?", [categoria_id])
    true
  end

  def self.soft_delete_item(item_id)
    item_id = item_id.to_i
    return false if item_id <= 0
    nome = DB.get_first_value("SELECT nome FROM items WHERE id = ?", [item_id])
    return false if config_preferiti?(nome)

    DB.execute("UPDATE items SET deleted = 1 WHERE id = ?", [item_id])
    DB.changes > 0
  end

  # ---- Unione di articoli doppi (stesso prodotto inserito più volte con nomi/link diversi) ----
  # Si tiene il più completo e gli si aggiunge ciò che manca agli altri; gli altri si cancellano con la
  # cancellazione normale (annullabile). Con GTIN diversi sono prodotti diversi: non si unisce.
  # applica: false restituisce solo l'anteprima del risultato.
  class UnioneError < StandardError; end

  MAX_ARTICOLI_UNIONE = 10

  def self.unisci_articoli(ids, tieni_id: nil, nome: nil, applica: true)
    ids = Array(ids).map(&:to_i).uniq
    raise UnioneError, "servono almeno due articoli (al massimo #{MAX_ARTICOLI_UNIONE})" unless ids.size.between?(2, MAX_ARTICOLI_UNIONE)

    righe = ids.map { |id| DB.get_first_row("SELECT * FROM items WHERE id = ?", [id]) }
    raise UnioneError, "articolo non trovato" if righe.any?(&:nil?)
    raise UnioneError, "gli articoli devono essere nella stessa lista" unless righe.map { |r| [r["gruppo_id"], r["topic_id"].to_i] }.uniq.size == 1
    raise UnioneError, "articolo non unibile" if righe.any? { |r| config_preferiti?(r["nome"]) }
    raise UnioneError, "GTIN diversi: sono prodotti diversi" if righe.filter_map { |r| normalizza_gtin(r["gtin"]) }.uniq.size > 1

    ha_foto = ->(id) { DB.get_first_value("SELECT 1 FROM item_images WHERE item_id = ? LIMIT 1", [id]) ? true : false }
    ricchezza = lambda do |r|
      [normalizza_gtin(r["gtin"]), r["link_url"].to_s.strip, r["categoria_id"], r["nome"].to_s.include?("&") ? "c" : nil,
       ha_foto.call(r["id"]) ? "f" : nil].count { |v| v && !v.to_s.empty? }
    end
    tieni = righe.find { |r| r["id"] == tieni_id.to_i } || righe.max_by { |r| [ricchezza.call(r), -r["id"]] }
    altri = righe - [tieni]
    tutti = [tieni] + altri

    link = tutti.map { |r| r["link_url"].to_s.strip }.find { |l| link_yuka?(l) } || tutti.map { |r| r["link_url"].to_s.strip }.find { |l| !l.empty? }
    nome_finale = nome.to_s.strip.empty? ? tieni["nome"].to_s : nome.to_s.strip
    categoria_id = tutti.map { |r| r["categoria_id"] }.compact.first
    # categoria effimera ("nome & categoria") di un altro articolo, se quello tenuto non ne ha nessuna
    suffisso = altri.map { |r| r["nome"].to_s.include?("&") ? r["nome"].split("&", 2).last.strip : nil }.compact.find { |x| !x.empty? }
    nome_finale = "#{nome_finale} & #{suffisso}" if suffisso && categoria_id.nil? && !nome_finale.include?("&")
    gtin = tutti.filter_map { |r| normalizza_gtin(r["gtin"]) }.first
    risultato = {
      tieni_id: tieni["id"], elimina_ids: altri.map { |r| r["id"] }, nome: nome_finale, gtin: gtin.to_s,
      link_url: link.to_s, categoria_id: categoria_id, foto: tutti.any? { |r| ha_foto.call(r["id"]) }
    }
    return risultato unless applica

    DB.transaction do
      DB.execute("UPDATE items SET nome = ?, gtin = ?, link_url = ?, categoria_id = ? WHERE id = ?",
                 [nome_finale, gtin, link, categoria_id, tieni["id"]])
      # la foto passa all'articolo tenuto solo se questo non ne ha già una
      unless ha_foto.call(tieni["id"])
        con_foto = altri.find { |r| ha_foto.call(r["id"]) }
        DB.execute("UPDATE item_images SET item_id = ? WHERE item_id = ?", [tieni["id"], con_foto["id"]]) if con_foto
      end
      unisci_storico(tieni["gruppo_id"], tieni["topic_id"].to_i, tutti.map { |r| r["nome"] }, nome_finale)
      altri.each { |r| soft_delete_item(r["id"]) }
      upsert_prodotto(gtin, nome_finale.split("&", 2).first.strip) if gtin
    end
    risultato
  end

  # Le voci d'archivio dei nomi uniti diventano una: conteggio sommato, GTIN e link conservati.
  def self.unisci_storico(gruppo_id, topic_id, nomi, nome_finale)
    nome_pulito = ->(n) { n.to_s.split("&", 2).first.to_s.strip.downcase }
    voci = nomi.map(&:to_s).uniq.filter_map do |n|
      DB.get_first_row("SELECT * FROM storico_articoli WHERE gruppo_id = ? AND COALESCE(topic_id, 0) = ? AND LOWER(nome) = ?",
                       [gruppo_id, topic_id, nome_pulito.call(n)])
    end.uniq { |v| v["id"] }
    return if voci.size < 2

    finale = nome_pulito.call(nome_finale)
    base = voci.find { |v| v["nome"].to_s.downcase == finale } || voci.first
    (voci - [base]).each do |altra|
      DB.execute("UPDATE OR IGNORE storico_articolo_prodotti SET storico_articolo_id = ? WHERE storico_articolo_id = ?", [base["id"], altra["id"]])
      DB.execute("UPDATE storico_articoli SET conteggio = COALESCE(conteggio, 0) + ?, link_url = COALESCE(NULLIF(TRIM(link_url), ''), ?) WHERE id = ?",
                 [altra["conteggio"].to_i, altra["link_url"], base["id"]])
      DB.execute("DELETE FROM storico_articolo_prodotti WHERE storico_articolo_id = ?", [altra["id"]])
      DB.execute("DELETE FROM storico_articoli WHERE id = ?", [altra["id"]])
    end
  end

  # Una tantum (idempotente, all'avvio): i GTIN già salvati in una forma non canonica (EAN-8 con zeri davanti)
  # passano alla forma canonica. Se esiste già il prodotto canonico, quello duplicato si fonde con esso.
  def self.canonicalizza_gtin_esistenti
    cambiati = 0
    DB.execute("SELECT gtin FROM prodotti").map { |r| r["gtin"] }.each do |vecchio|
      nuovo = normalizza_gtin(vecchio)
      next if nuovo.nil? || nuovo == vecchio

      DB.transaction do
        if DB.get_first_value("SELECT 1 FROM prodotti WHERE gtin = ?", [nuovo])
          # la descrizione del duplicato resta ricercabile come alias del prodotto canonico
          vecchia = DB.get_first_value("SELECT descrizione FROM prodotti WHERE gtin = ?", [vecchio]).to_s.strip
          registra_alias_prodotto(nuovo, vecchia, fonte: "unione") unless vecchia.empty?
          DB.execute("UPDATE OR IGNORE storico_articolo_prodotti SET gtin = ? WHERE gtin = ?", [nuovo, vecchio])
          DB.execute("DELETE FROM storico_articolo_prodotti WHERE gtin = ?", [vecchio])
          DB.execute("UPDATE OR IGNORE prodotto_alias SET gtin = ? WHERE gtin = ?", [nuovo, vecchio])
          DB.execute("DELETE FROM prodotto_alias WHERE gtin = ?", [vecchio])
          DB.execute("DELETE FROM prodotti WHERE gtin = ?", [vecchio])
        else
          DB.execute("UPDATE prodotti SET gtin = ? WHERE gtin = ?", [nuovo, vecchio])
          DB.execute("UPDATE storico_articolo_prodotti SET gtin = ? WHERE gtin = ?", [nuovo, vecchio])
          DB.execute("UPDATE prodotto_alias SET gtin = ? WHERE gtin = ?", [nuovo, vecchio])
        end
      end
      cambiati += 1
    end
    DB.execute("SELECT DISTINCT gtin FROM items WHERE gtin IS NOT NULL AND gtin != ''").map { |r| r["gtin"] }.each do |vecchio|
      nuovo = normalizza_gtin(vecchio)
      next if nuovo.nil? || nuovo == vecchio

      DB.execute("UPDATE items SET gtin = ? WHERE gtin = ?", [nuovo, vecchio])
      cambiati += 1
    end
    puts "🔧 [DB] GTIN riportati alla forma canonica: #{cambiati}" if cambiati.positive?
    cambiati
  end

  def self.undo_delete_item(item_id)
    item_id = item_id.to_i
    return false if item_id <= 0

    DB.execute("UPDATE items SET deleted = 0 WHERE id = ?", [item_id])
    DB.changes > 0
  end

  def self.rimuovi_item_diretto(item_id)
    puts "[DATA_MONITOR] 🗑️ Rimozione forzata item ID: #{item_id} (inclusa pulizia foto)"

    item_id = item_id.to_i
    return false if item_id <= 0

    item = DB.get_first_row("SELECT categoria_id FROM items WHERE id = ?", [item_id])
    DB.execute("DELETE FROM item_images WHERE item_id = ?", [item_id])
    DB.execute("DELETE FROM items WHERE id = ?", [item_id])
    cleanup_categoria_temporanea_se_orfana(item["categoria_id"]) if item && item["categoria_id"]
    DB.changes > 0
  end

  def self.get_topic_name(g_id, t_id)
    return "Personale" if g_id.to_i == 0
    return "Generale" if t_id.to_i == 0

    # Dobbiamo usare l'ID database per trovare il chat_id reale
    real_chat_id = DB.get_first_value("SELECT chat_id FROM gruppi WHERE id = ?", [g_id])

    if real_chat_id
      row = DB.get_first_row("SELECT nome FROM topics WHERE chat_id = ? AND topic_id = ?", [real_chat_id, t_id])
      return row["nome"].to_s if row && row["nome"] && !row["nome"].to_s.strip.empty?
    end

    "#{t_id}" # Torna 'sperimentale' se lo trova, altrimenti '2'
  end

  def self.serializza_storico_metadata(nome, gruppo_id, topic_id, categoria_id = nil, link_url = nil, file_id = nil, file_unique_id = nil)
    parsed = self.parse_nome_categoria(nome, nil, nil, gruppo_id, topic_id)
    categoria_id = categoria_id.to_i if categoria_id
    categoria_id = nil if categoria_id && categoria_id <= 0
    categoria = if categoria_id
      categoria_nome = DB.get_first_value("SELECT nome FROM categorie WHERE id = ?", [categoria_id]).to_s.strip
      { "tipo" => "canonica", "id" => categoria_id, "nome" => categoria_nome }
    elsif parsed[:categoria_nome].to_s.strip != ""
      { "tipo" => "effimera", "id" => nil, "nome" => parsed[:categoria_nome].to_s.strip }
    end

    {
      "nome" => parsed[:nome].to_s.strip.empty? ? nome.to_s.strip : parsed[:nome].to_s.strip,
      "categoria" => categoria,
      "link_url" => link_url.to_s.strip.empty? ? nil : link_url.to_s.strip,
      "foto" => file_id.to_s.strip.empty? ? nil : {
        "file_id" => file_id.to_s,
        "file_unique_id" => file_unique_id.to_s.strip.empty? ? nil : file_unique_id.to_s
      }
    }.to_json
  end

  def self.deserializza_storico_metadata(row, gruppo_id = nil, topic_id = 0)
    metadata = begin
      JSON.parse(row["metadata_json"].to_s) unless row["metadata_json"].to_s.strip.empty?
    rescue JSON::ParserError
      nil
    end
    return metadata if metadata.is_a?(Hash)

    nome = row["nome"].to_s
    categoria_id = row["last_categoria_id"].to_i
    parsed = self.parse_nome_categoria(nome, nil, nil, gruppo_id, topic_id)
    categoria = if categoria_id > 0
      categoria_nome = DB.get_first_value("SELECT nome FROM categorie WHERE id = ?", [categoria_id]).to_s.strip
      { "tipo" => "canonica", "id" => categoria_id, "nome" => categoria_nome }
    elsif parsed[:categoria_nome].to_s.strip != ""
      { "tipo" => "effimera", "id" => nil, "nome" => parsed[:categoria_nome].to_s.strip }
    end

    {
      "nome" => parsed[:nome].to_s.strip.empty? ? nome : parsed[:nome].to_s.strip,
      "categoria" => categoria,
      "link_url" => row["link_url"].to_s.strip.empty? ? nil : row["link_url"].to_s.strip,
      "foto" => row["last_file_id"].to_s.strip.empty? ? nil : {
        "file_id" => row["last_file_id"].to_s,
        "file_unique_id" => row["last_file_unique_id"].to_s.strip.empty? ? nil : row["last_file_unique_id"].to_s
      }
    }
  end

  def self.fondi_storico_metadata(precedente, nuovo)
    risultato = precedente.is_a?(Hash) ? precedente.dup : {}
    risultato["nome"] = nuovo["nome"] if nuovo["nome"].to_s.strip != ""
    risultato["categoria"] = nuovo["categoria"] if nuovo["categoria"].is_a?(Hash)
    risultato["link_url"] = nuovo["link_url"] unless nuovo["link_url"].nil?
    risultato["foto"] = nuovo["foto"] unless nuovo["foto"].nil?
    risultato
  end

  def self.normalizza_gtin(value) = Gtin.normalizza(value)

  def self.upsert_prodotto(gtin, descrizione = nil)
    gtin = normalizza_gtin(gtin)
    return nil unless gtin

    descrizione = descrizione.to_s.strip
    DB.execute(
      "INSERT INTO prodotti (gtin, descrizione, descrizione_origine) VALUES (?, ?, ?)
       ON CONFLICT(gtin) DO UPDATE SET
         descrizione_origine = CASE
           WHEN TRIM(COALESCE(prodotti.descrizione, '')) = '' THEN excluded.descrizione_origine
           ELSE prodotti.descrizione_origine
         END,
         descrizione = CASE
           WHEN TRIM(COALESCE(prodotti.descrizione, '')) = '' THEN excluded.descrizione
           ELSE prodotti.descrizione
         END",
      [gtin, descrizione.empty? ? nil : descrizione, descrizione.empty? ? nil : "storico"]
    )
    DB.get_first_row("SELECT id, gtin, descrizione FROM prodotti WHERE gtin = ?", [gtin])
  end

  MAX_ALIAS_PER_PRODOTTO = 12

  def self.normalizza_alias(value)
    value.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, "").downcase.scan(/[[:alnum:]]+/).join(" ")
  end

  # Registra un alias per un GTIN già in `prodotti`. Ritorna :nuovo, :esistente o nil (scartato).
  # Scarta alias troppo corti o uguali alla descrizione del prodotto; oltre il tetto non cresce.
  def self.registra_alias_prodotto(gtin, alias_testo, negozio: "", fonte: nil)
    gtin = normalizza_gtin(gtin)
    return nil unless gtin
    alias_norm = normalizza_alias(alias_testo)
    return nil if alias_norm.length < 3
    return nil unless DB.get_first_value("SELECT 1 FROM prodotti WHERE gtin = ?", [gtin])
    return nil if normalizza_alias(DB.get_first_value("SELECT descrizione FROM prodotti WHERE gtin = ?", [gtin])) == alias_norm

    negozio = normalizza_alias(negozio)
    return :esistente if DB.get_first_value("SELECT 1 FROM prodotto_alias WHERE gtin = ? AND negozio = ? AND alias = ?", [gtin, negozio, alias_norm])
    return nil if DB.get_first_value("SELECT COUNT(*) FROM prodotto_alias WHERE gtin = ?", [gtin]).to_i >= MAX_ALIAS_PER_PRODOTTO

    DB.execute("INSERT INTO prodotto_alias (gtin, alias, negozio, fonte) VALUES (?, ?, ?, ?)", [gtin, alias_norm, negozio, fonte])
    :nuovo
  end

  # ---- Helper condivisi da server e script di manutenzione ----

  def self.link_yuka?(valore)
    valore.to_s.match?(%r{\Ahttps://app\.yuka\.io/}i)
  end

  def self.token_telegram_attivo
    env = DB.get_first_value("SELECT value FROM config WHERE key = 'environment'") || "production"
    chiave = env == "production" ? "token" : "token_dev"
    DB.get_first_value("SELECT value FROM config WHERE key = ?", [chiave]) || ENV["TELEGRAM_BOT_TOKEN"]
  end

  def self.user_agent_openfood
    DB.get_first_value("SELECT value FROM config WHERE key = 'open_food_facts_user_agent'").to_s.strip
  end

  class Simulazione < StandardError; end

  # Esegue il blocco in transazione; con applica: false annulla tutto (dry-run) e ritorna nil.
  def self.transazione(applica:)
    DB.transaction do
      risultato = yield
      raise Simulazione unless applica
      risultato
    end
  rescue Simulazione
    nil
  end

  # Elenco dei preferiti contenuto nel JSON di un backup (vuoto se il JSON non è valido).
  def self.preferiti_da_backup(link_url)
    Array(JSON.parse(link_url.to_s)["favorites"])
  rescue JSON::ParserError, NoMethodError, TypeError
    []
  end

  # Tutti i preferiti di tutti gli utenti (Hash del backup), dal backup più recente.
  def self.preferiti_di_tutti
    DB.execute("SELECT link_url FROM items WHERE nome LIKE ? AND deleted = 0 ORDER BY id DESC", ["#{CONFIG_PREFERITI_PREFISSO}%"])
      .flat_map { |riga| preferiti_da_backup(riga["link_url"]) }
  end

  # Preferiti dell'utente (ultimo backup salvato sul server), come elenco di hash del JSON.
  def self.preferiti_utente(user_id)
    return [] if user_id.to_i.zero?

    riga = DB.get_first_row(
      "SELECT link_url FROM items WHERE gruppo_id = 0 AND topic_id = 0 AND creato_da = ? AND (nome = ? OR nome LIKE ?) AND deleted = 0 ORDER BY id DESC LIMIT 1",
      [user_id, CONFIG_PREFERITI_NOME, "#{CONFIG_PREFERITI_NOME} & %"]
    )
    riga ? preferiti_da_backup(riga["link_url"]) : []
  end

  # Nome e categoria con cui mettere in lista un prodotto, per GTIN ESATTO (nessuna somiglianza). La tabella
  # prodotti non si tocca: fa da modello. Per ciascun campo vince il preferito dell'utente, poi l'archivio
  # del gruppo/topic di destinazione. Restituisce { gtin => { nome:, categoria_id:, categoria_nome:, categoria_effimera: } }
  # solo per i GTIN con almeno una proposta.
  # Nome e categoria di un preferito (voce del backup) nel formato delle proposte.
  def self.proposta_da_preferito(f)
    nome_cat = f["categoryName"].to_s.strip
    effimera = f["categoryEphemeral"] == true && !nome_cat.empty?
    id = f["categoryId"].to_i
    {
      nome: f["description"].to_s.strip,
      categoria_id: id.positive? && !effimera ? id : nil,
      categoria_nome: id.positive? || effimera ? nome_cat : "",
      categoria_effimera: effimera
    }
  end

  # Voci della ricerca catalogo che non vengono da `prodotti`: i preferiti dell'utente e l'archivio del gruppo/topic
  # (anche senza GTIN). Ogni voce: { fonte:, gtin: ("" se manca), nome:, categoria_*, yuka_url: }.
  def self.voci_catalogo(tokens, user_id:, gruppo_id:, topic_id: 0)
    trovato = ->(nome) { testo = normalizza_alias(nome); tokens.all? { |t| testo.include?(t) } }

    voci = preferiti_utente(user_id).filter_map do |f|
      proposta = proposta_da_preferito(f)
      next unless trovato.call(proposta[:nome])

      proposta.merge(fonte: :preferito, gtin: normalizza_gtin(f["gtin"]).to_s, yuka_url: f["yukaLink"].to_s)
    end

    gtin_per_storico = DB.execute(<<~SQL, [gruppo_id.to_i, topic_id.to_i]).group_by { |r| r["storico_articolo_id"] }
      SELECT sap.storico_articolo_id, sap.gtin
      FROM storico_articolo_prodotti sap JOIN storico_articoli sa ON sa.id = sap.storico_articolo_id
      WHERE sa.gruppo_id = ? AND sa.topic_id = ?
      ORDER BY sap.ultimo_acquisto DESC, sap.acquisti_confermati DESC, sap.utilizzi DESC
    SQL
    DB.execute("SELECT * FROM storico_articoli WHERE gruppo_id = ? AND topic_id = ?", [gruppo_id.to_i, topic_id.to_i]).each do |riga|
      cat = categoria_da_storico(riga, gruppo_id, topic_id)
      next unless trovato.call(cat[:nome])

      voci << {
        fonte: :archivio, gtin: gtin_per_storico[riga["id"]]&.first&.dig("gtin").to_s, nome: cat[:nome],
        categoria_id: cat[:categoria_id].positive? ? cat[:categoria_id] : nil,
        categoria_nome: cat[:categoria_nome], categoria_effimera: cat[:effimera], yuka_url: riga["link_url"].to_s
      }
    end
    voci
  end

  def self.proposte_per_gtin(gtins, user_id:, gruppo_id:, topic_id: 0)
    gtins = gtins.filter_map { |g| normalizza_gtin(g) }.uniq
    return {} if gtins.empty?

    da_preferiti = {}
    preferiti_utente(user_id).each do |f|
      gtin = normalizza_gtin(f["gtin"])
      next unless gtin && gtins.include?(gtin) && !da_preferiti.key?(gtin)

      da_preferiti[gtin] = proposta_da_preferito(f)
    end

    da_archivio = {}
    DB.execute(<<~SQL, [gruppo_id.to_i, topic_id.to_i, *gtins]).each do |riga|
      SELECT sap.gtin, sa.*
      FROM storico_articolo_prodotti sap
      JOIN storico_articoli sa ON sa.id = sap.storico_articolo_id
      WHERE sa.gruppo_id = ? AND sa.topic_id = ? AND sap.gtin IN (#{gtins.map { '?' }.join(',')})
      ORDER BY sap.ultimo_acquisto DESC, sap.acquisti_confermati DESC, sap.utilizzi DESC
    SQL
      next if da_archivio.key?(riga["gtin"])

      cat = categoria_da_storico(riga, gruppo_id, topic_id)
      da_archivio[riga["gtin"]] = {
        nome: cat[:nome],
        categoria_id: cat[:categoria_id].positive? ? cat[:categoria_id] : nil,
        categoria_nome: cat[:categoria_nome],
        categoria_effimera: cat[:effimera]
      }
    end

    (da_preferiti.keys | da_archivio.keys).to_h do |gtin|
      pref = da_preferiti[gtin] || {}
      arch = da_archivio[gtin] || {}
      con_categoria = pref[:categoria_nome].to_s.empty? ? arch : pref
      [gtin, {
        nome: pref[:nome].to_s.empty? ? arch[:nome].to_s : pref[:nome],
        categoria_id: con_categoria[:categoria_id],
        categoria_nome: con_categoria[:categoria_nome].to_s,
        categoria_effimera: con_categoria[:categoria_effimera] == true
      }]
    end
  end

  # ---- Pulizia del catalogo prodotti ----
  # Il catalogo serve a mettere un prodotto in lista (ricerca /prodotti), anche senza che sia un preferito,
  # e a ricordare dopo un po' un prodotto già comprato. Si toglie solo ciò che non è mai servito davvero.
  GIORNI_CATALOGO_INUTILIZZATO = 365

  # UN solo criterio, usato da anteprima, riepilogo e cancellazione. Un prodotto è da togliere se TUTTO questo è vero:
  # esiste da più di `giorni` giorni; ha al massimo un uso (storico + articoli in lista); l'ultimo uso (messa in lista,
  # acquisto, scansione/controllo) è più vecchio di `giorni`; non è un preferito di nessuno; non è in un articolo ancora in lista.
  def self.prodotti_catalogo_scaduti(giorni: GIORNI_CATALOGO_INUTILIZZATO)
    limite = "-#{giorni.to_i} days"
    in_preferiti = preferiti_di_tutti.filter_map { |f| normalizza_gtin(f["gtin"]) }.to_set
    DB.execute(<<~SQL, [limite, limite]).reject { |r| in_preferiti.include?(r["gtin"]) }
      SELECT * FROM (
        SELECT p.gtin, p.descrizione, p.creato_il,
          COALESCE((SELECT SUM(utilizzi) FROM storico_articolo_prodotti WHERE gtin = p.gtin), 0)
            + (SELECT COUNT(*) FROM items WHERE gtin = p.gtin) AS utilizzi,
          MAX(p.creato_il, COALESCE(p.ultimo_controllo, ''), COALESCE(p.ultimo_aggiornamento, ''),
              COALESCE((SELECT MAX(ultimo_utilizzo) FROM storico_articolo_prodotti WHERE gtin = p.gtin), ''),
              COALESCE((SELECT MAX(ultimo_acquisto) FROM storico_articolo_prodotti WHERE gtin = p.gtin), ''),
              COALESCE((SELECT MAX(creato_il) FROM items WHERE gtin = p.gtin), '')) AS ultimo_uso
        FROM prodotti p
        WHERE p.creato_il < datetime('now', ?)
          AND NOT EXISTS (SELECT 1 FROM items i WHERE i.gtin = p.gtin AND i.deleted = 0 AND COALESCE(i.comprato, '') = '')
      ) WHERE utilizzi <= 1 AND ultimo_uso < datetime('now', ?)
      ORDER BY descrizione
    SQL
  end

  # Toglie i prodotti con i loro alias e le loro righe di storico (le chiavi esterne non sono attive: si fa a mano).
  def self.elimina_prodotti(gtins)
    gtins = Array(gtins)
    return 0 if gtins.empty?

    marcatori = gtins.map { "?" }.join(",")
    DB.transaction do
      DB.execute("DELETE FROM prodotto_alias WHERE gtin IN (#{marcatori})", gtins)
      DB.execute("DELETE FROM storico_articolo_prodotti WHERE gtin IN (#{marcatori})", gtins)
      DB.execute("DELETE FROM prodotti WHERE gtin IN (#{marcatori})", gtins)
    end
    gtins.size
  end

  # Righe di storico_articolo_prodotti rimaste senza la voce di storico (cancellata dal cleanup dello storico).
  def self.pulisci_righe_storico_prodotti_orfane
    n = DB.get_first_value("SELECT COUNT(*) FROM storico_articolo_prodotti WHERE storico_articolo_id NOT IN (SELECT id FROM storico_articoli)").to_i
    DB.execute("DELETE FROM storico_articolo_prodotti WHERE storico_articolo_id NOT IN (SELECT id FROM storico_articoli)") if n.positive?
    n
  end

  # Priorità del nome di un prodotto: preferiti > storico > scontrino (o nome di origine ignota/Open Food Facts).
  DESCRIZIONE_PRIORITA = { "preferito" => 3, "storico" => 2, "scontrino" => 1 }.freeze

  # Imposta la descrizione solo se la nuova origine ha priorità STRETTAMENTE maggiore di quella attuale
  # (o se la descrizione è vuota). Il nome sostituito resta come alias, così la ricerca non lo perde.
  # Ritorna true se ha scritto.
  def self.imposta_descrizione(gtin, testo, origine)
    gtin = normalizza_gtin(gtin)
    testo = testo.to_s.strip
    nuova = DESCRIZIONE_PRIORITA[origine.to_s]
    return false unless gtin && nuova && !testo.empty?

    riga = DB.get_first_row("SELECT descrizione, descrizione_origine FROM prodotti WHERE gtin = ?", [gtin])
    return false unless riga

    attuale = riga["descrizione"].to_s.strip
    unless attuale.empty?
      return false if normalizza_alias(attuale) == normalizza_alias(testo)
      return false unless nuova > (DESCRIZIONE_PRIORITA[riga["descrizione_origine"].to_s] || 1)
    end

    DB.execute("UPDATE prodotti SET descrizione = ?, descrizione_origine = ? WHERE gtin = ?", [testo, origine.to_s, gtin])
    registra_alias_prodotto(gtin, attuale, fonte: "descrizione_precedente") unless attuale.empty?
    true
  end

  # Miglior nome noto per un GTIN dalle fonti dell'app: [testo, origine] o nil.
  # 1) preferito (backup dei preferiti di qualunque utente), 2) storico (nome più usato/acquistato).
  def self.descrizione_da_fonti(gtin)
    gtin = normalizza_gtin(gtin)
    return nil unless gtin

    preferiti_di_tutti.each do |fav|
      nome = fav["description"].to_s.strip
      return [nome, "preferito"] if !nome.empty? && normalizza_gtin(fav["gtin"]) == gtin
    end

    nome = DB.get_first_value(<<~SQL, [gtin])
      SELECT sa.nome FROM storico_articolo_prodotti sap
      JOIN storico_articoli sa ON sa.id = sap.storico_articolo_id
      WHERE sap.gtin = ? AND TRIM(COALESCE(sa.nome, '')) != ''
      ORDER BY sap.acquisti_confermati DESC, sap.utilizzi DESC, sa.conteggio DESC LIMIT 1
    SQL
    nome ? [nome.to_s.strip, "storico"] : nil
  end

  # Applica a un prodotto il miglior nome disponibile dalle fonti. Ritorna l'origine applicata o nil.
  def self.riallinea_descrizione(gtin)
    nome, origine = descrizione_da_fonti(gtin)
    nome && imposta_descrizione(gtin, nome, origine) ? origine : nil
  end

  # ---- Integrazione dei preferiti con le conoscenze del server (GTIN, link Yuka) ----

  # GTIN noto per un link Yuka (item o storico che portano lo stesso link). Match sicuro.
  def self.gtin_da_link_yuka(link)
    link = link.to_s.strip
    return nil unless link_yuka?(link)

    gtin = DB.get_first_value("SELECT gtin FROM items WHERE link_url = ? AND TRIM(COALESCE(gtin, '')) != '' ORDER BY id DESC LIMIT 1", [link])
    gtin ||= DB.get_first_value(<<~SQL, [link])
      SELECT sap.gtin FROM storico_articolo_prodotti sap
      JOIN storico_articoli sa ON sa.id = sap.storico_articolo_id
      WHERE sa.link_url = ? ORDER BY sap.ultimo_acquisto DESC LIMIT 1
    SQL
    normalizza_gtin(gtin)
  end

  # Link Yuka noto per un GTIN (item recenti, poi storico).
  def self.link_yuka_da_gtin(gtin)
    gtin = normalizza_gtin(gtin)
    return nil unless gtin

    trovati = DB.execute("SELECT link_url FROM items WHERE gtin = ? AND TRIM(COALESCE(link_url, '')) != '' ORDER BY id DESC", [gtin]).map { |r| r["link_url"] }
    trovati += DB.execute(<<~SQL, [gtin]).map { |r| r["link_url"] }
      SELECT sa.link_url FROM storico_articolo_prodotti sap
      JOIN storico_articoli sa ON sa.id = sap.storico_articolo_id
      WHERE sap.gtin = ? AND TRIM(COALESCE(sa.link_url, '')) != '' ORDER BY sap.ultimo_acquisto DESC
    SQL
    trovati.find { |l| link_yuka?(l) }
  end

  # Un nome libero che coincide ESATTAMENTE (normalizzato) con la descrizione o un alias di UN SOLO prodotto.
  # Ritorna il GTIN, oppure nil se non c'è o è ambiguo.
  def self.gtin_da_nome_esatto(nome)
    chiave = normalizza_alias(nome)
    return nil if chiave.length < 3

    # Le descrizioni scelte da un preferito non contano: sarebbe circolare (un altro preferito con lo stesso nome
    # ma un altro link Yuka si aggancerebbe al prodotto del primo).
    gtins = DB.execute("SELECT gtin, descrizione FROM prodotti WHERE COALESCE(descrizione_origine, '') != 'preferito'")
              .select { |r| normalizza_alias(r["descrizione"]) == chiave }.map { |r| r["gtin"] }
    gtins += DB.execute("SELECT DISTINCT gtin FROM prodotto_alias WHERE alias = ?", [chiave]).map { |r| r["gtin"] }
    gtins.uniq.size == 1 ? gtins.first : nil
  end

  # Prodotti che contengono tutte le parole del nome: solo SEGNALAZIONE, mai applicati in automatico.
  def self.gtin_simili_al_nome(nome, limite: 3)
    parole = normalizza_alias(nome).split.reject { |p| p.length < 3 }
    return [] if parole.empty?

    DB.execute("SELECT gtin, descrizione FROM prodotti").select do |r|
      testo = normalizza_alias(r["descrizione"]) + " " + DB.execute("SELECT alias FROM prodotto_alias WHERE gtin = ?", [r["gtin"]]).map { |a| a["alias"] }.join(" ")
      parole.all? { |p| testo.include?(p) }
    end.first(limite).map { |r| [r["gtin"], r["descrizione"]] }
  end

  # Metadati di una scheda OpenFood (Hash) se il prodotto è stato trovato e ha un nome; altrimenti nil.
  def self.metadati_openfood(metadata_json)
    meta = JSON.parse(metadata_json.to_s)
    meta.is_a?(Hash) && meta["found"] && !meta["name"].to_s.strip.empty? ? meta : nil
  rescue JSON::ParserError
    nil
  end

  # GTIN il cui nome OpenFood coincide ESATTAMENTE (normalizzato) con `nome`, solo se è uno solo nel catalogo.
  # Ritorna [gtin, marca] o nil (nessuno, oppure ambiguo: stesso nome OpenFood su più prodotti).
  def self.gtin_da_nome_openfood(nome)
    chiave = normalizza_alias(nome)
    return nil if chiave.length < 3

    trovati = DB.execute("SELECT gtin, metadata_json FROM prodotti WHERE metadata_json IS NOT NULL AND metadata_json != ''").filter_map do |r|
      meta = metadati_openfood(r["metadata_json"])
      [r["gtin"], meta["brand"].to_s] if meta && normalizza_alias(meta["name"]) == chiave
    end
    trovati.size == 1 ? trovati.first : nil
  end

  # GTIN di un preferito SPECIFICO (ha un link Yuka) e il motivo, oppure nil. Un preferito generico (senza link)
  # resta generico: un nome uguale non basta a farlo diventare un prodotto preciso.
  # Ordine: stesso link Yuka già noto, nome identico a un prodotto/alias, nome OpenFood identico (sempre univoci).
  def self.gtin_per_preferito(link, nome)
    return nil unless link_yuka?(link)

    if (gtin = gtin_da_link_yuka(link))
      [gtin, "GTIN da link Yuka"]
    elsif (gtin = gtin_da_nome_esatto(nome))
      [gtin, "GTIN da nome identico"]
    elsif (gtin, marca = gtin_da_nome_openfood(nome))
      [gtin, "GTIN da nome OpenFood identico (#{gtin}#{marca.to_s.empty? ? '' : ' ' + marca})"]
    end
  end

  # Integra UN preferito (Hash del backup). Non cambia mai nome, categoria o foto: completa solo i campi vuoti.
  # Ritorna [preferito_integrato, modifiche, simili] dove modifiche = ["gtin da link", "link Yuka", ...].
  def self.integra_preferito(fav, applica: true)
    fav = fav.dup
    modifiche = []
    gtin = normalizza_gtin(fav["gtin"])

    if gtin.nil? && (trovato = gtin_per_preferito(fav["yukaLink"], fav["description"]))
      gtin, motivo = trovato
      fav["gtin"] = gtin
      modifiche << motivo
    end

    simili = gtin ? [] : gtin_simili_al_nome(fav["description"])
    if gtin
      if fav["yukaLink"].to_s.strip.empty? && (link = link_yuka_da_gtin(gtin))
        fav["yukaLink"] = link
        modifiche << "link Yuka"
      end
      if applica
        upsert_prodotto(gtin, fav["description"])
        imposta_descrizione(gtin, fav["description"], "preferito")
      end
    end
    [fav, modifiche, simili]
  end

  # Gruppi di preferiti che sembrano lo stesso prodotto: stesso GTIN, stesso link Yuka o stesso nome normalizzato.
  # Ritorna array di array di descrizioni (solo gruppi con almeno 2 preferiti).
  def self.duplicati_preferiti(favorites)
    favs = Array(favorites)
    padre = (0...favs.size).to_a
    trova = ->(i) { padre[i] == i ? i : (padre[i] = trova.call(padre[i])) }
    conflitto = lambda do |a, b|
      ga, gb = normalizza_gtin(a["gtin"]), normalizza_gtin(b["gtin"])
      la, lb = a["yukaLink"].to_s.strip, b["yukaLink"].to_s.strip
      (ga && gb && ga != gb) || (!la.empty? && !lb.empty? && la != lb)
    end
    [
      [->(f) { normalizza_gtin(f["gtin"]) }, false],
      [->(f) { l = f["yukaLink"].to_s.strip; link_yuka?(l) ? l : nil }, false],
      # stesso nome: duplicato solo se non ci sono prodotti diversi (GTIN o link in conflitto)
      [->(f) { n = normalizza_alias(f["description"]); n.length >= 3 ? n : nil }, true]
    ].each do |chiave, controlla_conflitto|
      visti = Hash.new { |h, k| h[k] = [] }
      favs.each_with_index do |f, i|
        k = chiave.call(f)
        next unless k
        simile = visti[k].find { |x| !controlla_conflitto || !conflitto.call(favs[x], f) }
        padre[trova.call(i)] = trova.call(simile) if simile
        visti[k] << i
      end
    end
    (0...favs.size).group_by { |i| trova.call(i) }.values.select { |g| g.size > 1 }
                   .map { |g| g.sort_by { |i| [-ricchezza_preferito(favs[i]), i] }.map { |i| favs[i]["description"].to_s } }
  end

  # Quante informazioni porta un preferito: serve a indicare quale duplicato tenere (il più ricco).
  def self.ricchezza_preferito(fav)
    [normalizza_gtin(fav["gtin"]), fav["yukaLink"].to_s.strip, fav["telegramPhotoId"].to_s.strip,
     fav["categoryId"].to_i.positive? ? "c" : nil].count { |v| v && !v.to_s.empty? }
  end

  # Salvataggio del backup dall'app: la lista in arrivo è la verità (aggiunte, modifiche, cancellazioni),
  # ma i campi vuoti vengono completati da ciò che il server già aveva per lo stesso preferito (stesso id),
  # poi si integra con GTIN/link noti. Così "Backup" non cancella mai un'integrazione già fatta.
  # Ritorna [backup, numero_di_preferiti_completati].
  def self.integra_backup_preferiti(in_arrivo, salvato)
    precedenti = Array(salvato && salvato["favorites"]).to_h { |f| [f["id"], f] }
    completati = 0
    favoriti = Array(in_arrivo["favorites"]).map do |fav|
      prima = precedenti[fav["id"]]
      fav = fav.dup
      cambiato = false
      %w[gtin yukaLink].each do |campo|
        if fav[campo].to_s.strip.empty? && prima && !prima[campo].to_s.strip.empty?
          fav[campo] = prima[campo]
          cambiato = true
        end
      end
      fav, modifiche, = integra_preferito(fav)
      completati += 1 if cambiato || !modifiche.empty?
      fav
    end
    [in_arrivo.merge("favorites" => favoriti), completati]
  end

  def self.scheda_prodotto(gtin)
    gtin = normalizza_gtin(gtin)
    return nil unless gtin

    row = DB.get_first_row(
      "SELECT gtin, descrizione, metadata_json, fonte, ultimo_controllo, ultimo_aggiornamento FROM prodotti WHERE gtin = ?",
      [gtin]
    )
    return nil unless row

    metadata = JSON.parse(row["metadata_json"].to_s, symbolize_names: true)
    metadata[:cache] = {
      source: row["fonte"].to_s,
      checked_at: row["ultimo_controllo"],
      updated_at: row["ultimo_aggiornamento"]
    }
    metadata
  rescue JSON::ParserError
    nil
  end

  def self.scheda_prodotto_scaduta?(gtin, now: Time.now)
    row = DB.get_first_row("SELECT metadata_json, ultimo_controllo FROM prodotti WHERE gtin = ?", [normalizza_gtin(gtin)])
    return true unless row && !row["metadata_json"].to_s.empty? && row["ultimo_controllo"]

    metadata = JSON.parse(row["metadata_json"], symbolize_names: true)
    completeness = metadata[:completeness]
    max_age = if completeness.nil? || completeness.to_f < 0.6
      86_400
    elsif completeness.to_f <= 0.9
      7 * 86_400
    else
      30 * 86_400
    end
    Time.parse(row["ultimo_controllo"].to_s) < now - max_age
  rescue JSON::ParserError, ArgumentError
    true
  end

  def self.salva_scheda_prodotto(product, fonte: "open_food_facts")
    gtin = normalizza_gtin(product[:barcode] || product["barcode"])
    return nil unless gtin

    normalized = product.transform_keys(&:to_sym).merge(barcode: gtin)
    descrizione = [normalized[:name], normalized[:brand], normalized[:quantity]]
      .map(&:to_s).reject(&:empty?).join(" ")
    payload = JSON.generate(normalized)
    precedente = DB.get_first_value("SELECT metadata_json FROM prodotti WHERE gtin = ?", [gtin]).to_s
    cambiato = precedente != payload
    DB.execute(
      "INSERT INTO prodotti
         (gtin, descrizione, metadata_json, fonte, ultimo_controllo, ultimo_aggiornamento)
       VALUES (?, ?, ?, ?, datetime('now'), datetime('now'))
       ON CONFLICT(gtin) DO UPDATE SET
         descrizione_origine = CASE
           WHEN prodotti.descrizione_origine IN ('preferito', 'storico') AND TRIM(COALESCE(prodotti.descrizione, '')) != ''
             THEN prodotti.descrizione_origine
           WHEN excluded.descrizione != '' THEN NULL
           ELSE prodotti.descrizione_origine
         END,
         descrizione = CASE
           WHEN prodotti.descrizione_origine IN ('preferito', 'storico') AND TRIM(COALESCE(prodotti.descrizione, '')) != ''
             THEN prodotti.descrizione
           WHEN excluded.descrizione != '' THEN excluded.descrizione
           ELSE prodotti.descrizione
         END,
         metadata_json = excluded.metadata_json,
         fonte = excluded.fonte,
         ultimo_controllo = datetime('now'),
         ultimo_aggiornamento = CASE WHEN ? = 1 THEN datetime('now') ELSE prodotti.ultimo_aggiornamento END",
      [gtin, descrizione, payload, fonte, cambiato ? 1 : 0]
    )
    scheda_prodotto(gtin)
  end

  def self.registra_controllo_prodotto(gtin)
    gtin = normalizza_gtin(gtin)
    DB.execute("UPDATE prodotti SET ultimo_controllo = datetime('now') WHERE gtin = ?", [gtin]) if gtin
  end

  def self.registra_prodotto_storico(storico_articolo_id, gtin, acquistato:)
    prodotto = upsert_prodotto(gtin)
    return false unless prodotto

    DB.execute(
      "INSERT INTO storico_articolo_prodotti
         (storico_articolo_id, gtin, utilizzi, acquisti_confermati, ultimo_utilizzo, ultimo_acquisto)
       VALUES (?, ?, 1, ?, datetime('now'), CASE WHEN ? = 1 THEN datetime('now') END)
       ON CONFLICT(storico_articolo_id, gtin) DO UPDATE SET
         utilizzi = utilizzi + 1,
         acquisti_confermati = acquisti_confermati + excluded.acquisti_confermati,
         ultimo_utilizzo = datetime('now'),
         ultimo_acquisto = CASE WHEN excluded.acquisti_confermati = 1 THEN datetime('now') ELSE ultimo_acquisto END",
      [storico_articolo_id, prodotto["gtin"], acquistato ? 1 : 0, acquistato ? 1 : 0]
    )
    true
  end

  # Helper DRY per UPSERT storico_articoli (consolidato da esegui_scopetta e storico_manager)
  # Parametri creato_da_id e comprato_da_id sono opzionali (usati da esegui_scopetta, nil da storico_manager)
  def self.upsert_storico_articolo(gruppo_id, topic_id, nome, creato_da_id = nil, comprato_da_id = nil, link_url = nil, file_id = nil, file_unique_id = nil, categoria_id = nil)
    cleaned = self.pulisci_nome_e_link(nome, link_url)
    nome = cleaned[:nome]
    link_pulito = cleaned[:link_url]

    # Normalizza il nome: case-insensitive (Insalata = insalata)
    nome_normalizzato = nome.to_s.strip.downcase
    nome_formattato = nome_normalizzato.capitalize
    link_pulito = nil if link_pulito.to_s.strip.empty?
    file_id = nil if file_id.to_s.strip.empty?
    file_unique_id = nil if file_unique_id.to_s.strip.empty?
    metadata_json = self.serializza_storico_metadata(nome, gruppo_id, topic_id, categoria_id, link_pulito, file_id, file_unique_id)

    puts "  📝 [UPSERT] Elaborazione: '#{nome_formattato}' (G:#{gruppo_id}, T:#{topic_id})"

    # Consolida soltanto i duplicati dello stesso gruppo e topic.
    duplicati = DB.execute(
      "SELECT id, conteggio, topic_id, link_url FROM storico_articoli WHERE LOWER(nome) = ? AND gruppo_id = ? AND COALESCE(topic_id, 0) = ? ORDER BY id ASC",
      [nome_normalizzato, gruppo_id, topic_id.to_i]
    )

    puts "  📊 [UPSERT] Trovati #{duplicati.size} record pre-esistenti per il nome"

    if duplicati.size > 1
      # Manteniamo il primo (ID più basso), consolidando gli altri
      keep_id = duplicati[0]["id"]
      total_count = duplicati.reduce(0) { |sum, rec| sum + rec["conteggio"].to_i }
      to_delete_ids = duplicati[1..-1].map { |rec| rec["id"] }

      puts "  ⚠️ [CONSOLIDAMENTO PRE-UPSERT] Mantenimento ID=#{keep_id}, Eliminazione IDs=#{to_delete_ids.inspect}"

      # Recupera le date più recenti
      max_dates = DB.execute(
        "SELECT MAX(updated_at) AS max_upd, MAX(ultima_aggiunta) AS max_ult FROM storico_articoli WHERE id IN (#{duplicati.map { "?" }.join(",")})",
        duplicati.map { |rec| rec["id"] }
      )[0]

      # Aggiorna il record da mantenere al conteggio totale e nome Capitalize, e all'ultimo topic_id
      link_esistente = duplicati.map { |rec| rec["link_url"].to_s.strip }.find { |v| !v.empty? }
      link_finale = link_pulito || link_esistente

      DB.execute(
        "UPDATE storico_articoli SET nome = ?, topic_id = ?, conteggio = ?, link_url = ?, updated_at = ?, ultima_aggiunta = ? WHERE id = ?",
        [nome_formattato, topic_id, total_count, link_finale, max_dates["max_upd"], max_dates["max_ult"], keep_id]
      )

      puts "  ✅ [UPSERT] Record #{keep_id} aggiornato con conteggio=#{total_count}"

      # Elimina i duplicati
      to_delete_ids.each do |del_id|
        DB.execute("DELETE FROM storico_articoli WHERE id = ?", [del_id])
        puts "  ✅ [UPSERT] Record #{del_id} eliminato"
      end
    end

    # Ora procede sul record univoco per nome, gruppo e topic.
    esistente = DB.get_first_row(
      "SELECT id, metadata_json, link_url, last_file_id, last_file_unique_id, last_categoria_id FROM storico_articoli WHERE LOWER(nome) = ? AND gruppo_id = ? AND COALESCE(topic_id, 0) = ?",
      [nome_normalizzato, gruppo_id, topic_id.to_i]
    )

    if esistente
      metadata_precedente = self.deserializza_storico_metadata(esistente, gruppo_id, topic_id)
      metadata_json = self.fondi_storico_metadata(metadata_precedente, JSON.parse(metadata_json))
      metadata_json = metadata_json.to_json
    end

    if esistente
      # Aggiorna il record consolidato
      puts "  🔄 [UPSERT] UPDATE - Record esiste (ID=#{esistente["id"]})"
      if creato_da_id && comprato_da_id
        DB.execute(
          "UPDATE storico_articoli SET nome = ?, topic_id = ?, conteggio = conteggio + 1, creato_da = ?, comprato_da = ?, link_url = COALESCE(NULLIF(TRIM(link_url), ''), ?), last_file_id = COALESCE(?, last_file_id), last_file_unique_id = COALESCE(?, last_file_unique_id), metadata_json = ?, updated_at = datetime('now') WHERE id = ?",
          [nome_formattato, topic_id, creato_da_id, comprato_da_id, link_pulito, file_id, file_unique_id, metadata_json, esistente["id"]]
        )
      else
        DB.execute(
          "UPDATE storico_articoli SET nome = ?, topic_id = ?, conteggio = conteggio + 1, link_url = COALESCE(NULLIF(TRIM(link_url), ''), ?), last_file_id = COALESCE(?, last_file_id), last_file_unique_id = COALESCE(?, last_file_unique_id), metadata_json = ?, ultima_aggiunta = datetime('now'), updated_at = datetime('now') WHERE id = ?",
          [nome_formattato, topic_id, link_pulito, file_id, file_unique_id, metadata_json, esistente["id"]]
        )
      end
      puts "  ✅ [UPSERT] UPDATE completato"
      esistente["id"]
    else
      # Inserisce il nuovo record in formato Capitalize
      puts "  ➕ [UPSERT] INSERT - Nuovo record"
      if creato_da_id && comprato_da_id
        DB.execute(
          "INSERT INTO storico_articoli (gruppo_id, topic_id, nome, link_url, conteggio, creato_da, comprato_da, last_file_id, last_file_unique_id, metadata_json, ultima_aggiunta) VALUES (?, ?, ?, ?, 1, ?, ?, ?, ?, ?, datetime('now'))",
          [gruppo_id, topic_id, nome_formattato, link_pulito, creato_da_id, comprato_da_id, file_id, file_unique_id, metadata_json]
        )
      else
        DB.execute(
          "INSERT INTO storico_articoli (gruppo_id, topic_id, nome, link_url, conteggio, last_file_id, last_file_unique_id, metadata_json, ultima_aggiunta, updated_at) VALUES (?, ?, ?, ?, 1, ?, ?, ?, datetime('now'), datetime('now'))",
          [gruppo_id, topic_id, nome_formattato, link_pulito, file_id, file_unique_id, metadata_json]
        )
      end
      puts "  ✅ [UPSERT] INSERT completato"
      DB.last_insert_row_id
    end
  end

  def self.aggiorna_statistica_categoria(gruppo_id, topic_id, nome, categoria_id = nil)
    gruppo_id = gruppo_id.to_i
    topic_id = topic_id.to_i
    nome_raw = nome.to_s.strip
    return if nome_raw.empty?

    parsed = self.parse_nome_categoria(nome_raw, categoria_id.to_i, categoria_id.to_i, gruppo_id, topic_id)
    categoria_id_val = parsed[:categoria_id].to_i
    categoria_nome_val = parsed[:categoria_nome].to_s.strip

    if categoria_id_val > 0
      tipo = "canonica"
      row = DB.get_first_row(
        "SELECT id FROM categoria_stats WHERE gruppo_id = ? AND topic_id = ? AND categoria_id = ? AND tipo = ?",
        [gruppo_id, topic_id, categoria_id_val, tipo]
      )
      if row
        DB.execute(
          "UPDATE categoria_stats SET conteggio = conteggio + 1, ultima_aggiunta = datetime('now'), updated_at = datetime('now') WHERE id = ?",
          [row["id"]]
        )
      else
        DB.execute(
          "INSERT INTO categoria_stats (gruppo_id, topic_id, categoria_id, categoria_nome, tipo, conteggio, ultima_aggiunta, updated_at) VALUES (?, ?, ?, NULL, ?, 1, datetime('now'), datetime('now'))",
          [gruppo_id, topic_id, categoria_id_val, tipo]
        )
      end
      return
    end

    return if categoria_nome_val.empty?

    categoria_nome_stats = self.categoria_nome_canonica(categoria_nome_val)
    return if categoria_nome_stats.empty?

    row = DB.get_first_row(
      "SELECT id FROM categoria_stats WHERE gruppo_id = ? AND topic_id = ? AND categoria_nome = ? AND tipo = ? AND categoria_id IS NULL",
      [gruppo_id, topic_id, categoria_nome_stats, "effimera"]
    )
    if row
      DB.execute(
        "UPDATE categoria_stats SET conteggio = conteggio + 1, ultima_aggiunta = datetime('now'), updated_at = datetime('now') WHERE id = ?",
        [row["id"]]
      )
    else
      DB.execute(
        "INSERT INTO categoria_stats (gruppo_id, topic_id, categoria_id, categoria_nome, tipo, conteggio, ultima_aggiunta, updated_at) VALUES (?, ?, NULL, ?, 'effimera', 1, datetime('now'), datetime('now'))",
        [gruppo_id, topic_id, categoria_nome_stats]
      )
    end
  end

  def self.pulisci_nome_e_link(raw_nome, link_url = nil)
    testo = raw_nome.to_s.dup
    link_esplicito = link_url.to_s.strip

    if testo =~ /\[?YUKA_LINK\]?/i
      parti = testo.split(/\[?YUKA_LINK\]?/i, 2)
      testo = parti[0].to_s.strip
      resto = parti[1].to_s.strip
      link_dal_testo = resto[/https?:\/\/\S+/i]
      link_esplicito = link_esplicito.empty? ? link_dal_testo.to_s : link_esplicito
    end

    url_regex = %r{https?://\S+}i
    link_dal_testo = testo[url_regex]
    if link_dal_testo && link_esplicito.empty?
      link_esplicito = link_dal_testo
      testo = testo.sub(url_regex, "").gsub(/\s+/, " ").strip
    elsif link_dal_testo && !link_esplicito.empty?
      testo = testo.sub(url_regex, "").gsub(/\s+/, " ").strip
    end

    testo = testo.gsub(/\[?YUKA_LINK\]?/i, " ").gsub(/\s+/, " ").strip
    link_esplicito = link_esplicito.gsub(/\s+/, " ").strip
    link_esplicito = nil if link_esplicito.empty?

    { nome: testo, link_url: link_esplicito }
  end

  def self.normalizza_categoria_nome(nome)
    nome.to_s.strip.gsub(/\s+/, " ")
  end

  def self.categoria_nome_canonica(nome)
    nome.to_s.strip.split(/\s+/).map { |part| part.to_s.empty? ? part : part[0].upcase + part[1..-1].to_s.downcase }.join(" ")
  end

  def self.categorie_assegnabili(gruppo_id = nil, topic_id = nil, user_id = nil)
    canoniche = self.categorie_per_android(gruppo_id, topic_id).reject { |row| !!row[:effimera] }
    canonical_keys = canoniche.map { |row| row[:nome].to_s.strip.downcase }.to_h { |key| [key, true] }

    where = ["deleted = 0", "nome LIKE '%&%'"]
    params = []
    user_id = user_id.to_i if user_id
    if user_id && user_id > 0
      where << <<~SQL.strip
        (
          gruppo_id IN (SELECT gruppo_id FROM memberships WHERE user_id = ?)
          OR gruppo_id IN (SELECT id FROM gruppi WHERE creato_da = ?)
          OR gruppo_id IN (SELECT gruppo_id FROM items WHERE creato_da = ?)
          OR (gruppo_id = 0 AND creato_da = ?)
        )
      SQL
      params.concat([user_id, user_id, user_id, user_id])
    elsif !gruppo_id.nil?
      where << "gruppo_id = ?"
      params << gruppo_id.to_i
    end
    if !(user_id && user_id > 0) && !topic_id.nil?
      where << "topic_id = ?"
      params << topic_id.to_i
    end

    effimere_by_key = {}
    where << "nome != ?"
    params << CONFIG_PREFERITI_NOME
    DB.execute("SELECT nome FROM items WHERE #{where.join(' AND ')} ORDER BY nome ASC", params).each do |row|
      _item_nome, categoria = row["nome"].to_s.split("&", 2)
      categoria_label = self.normalizza_categoria_nome(categoria)
      next if categoria_label.empty?

      categoria_nome = self.categoria_nome_canonica(categoria_label)
      key = categoria_nome.downcase
      next if canonical_keys[key]

      effimere_by_key[key] ||= {
        id: 0,
        nome: categoria_nome,
        effimera: true
      }
    end

    (canoniche + effimere_by_key.values).sort_by { |row| row[:nome].to_s.downcase }
  end

  def self.categorie_per_android(gruppo_id = nil, topic_id = nil)
    rows = DB.execute(
      "SELECT id, nome FROM categorie ORDER BY LOWER(nome), nome ASC"
    )

    canonical_by_key = {}
    effimera_by_key = {}

    rows.each do |row|
      raw_nome = row["nome"].to_s.strip
      next if raw_nome.empty?

      key = raw_nome.downcase
      # Tutte le categorie dal DB sono canoniche per definizione
      canonical_by_key[key] ||= {
        id: row["id"].to_i,
        nome: raw_nome,
        effimera: false
      }
    end

    item_rows = DB.execute(
      "SELECT nome FROM items WHERE nome LIKE '%&%' AND nome != ? ORDER BY nome ASC",
      [CONFIG_PREFERITI_NOME]
    )
    item_rows.each do |row|
      raw = row["nome"].to_s.strip
      next if raw.empty?

      _item_nome, categoria = raw.split("&", 2)
      categoria_label = self.normalizza_categoria_nome(categoria)
      next if categoria_label.empty?

      key = categoria_label.downcase
      next if canonical_by_key.key?(key)
      next if effimera_by_key.key?(key)

      effimera_by_key[key] ||= {
        id: 0,
        nome: self.categoria_nome_canonica(categoria_label),
        effimera: true
      }
    end

    (canonical_by_key.values + effimera_by_key.values)
      .sort_by { |row| row[:nome].to_s.downcase }
      .map do |row|
        {
          id: row[:id].to_i,
          nome: row[:nome].to_s.strip,
          effimera: !!row[:effimera]
        }
      end
  end

  def self.categoria_canonica(gruppo_id, topic_id, nome)
    label = self.normalizza_categoria_nome(nome)
    return nil if label.empty?

    gruppo_id = gruppo_id.to_i
    topic_id = topic_id.to_i
    label_canonica = self.categoria_nome_canonica(label)

    row = DB.get_first_row(
      "SELECT id, nome FROM categorie WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ? LIMIT 1",
      [gruppo_id, topic_id, label.downcase]
    )
    unless row && row["id"]
      row = DB.get_first_row(
        "SELECT id, nome FROM categorie WHERE LOWER(nome) = ? ORDER BY CASE WHEN nome = ? THEN 0 ELSE 1 END, id ASC LIMIT 1",
        [label.downcase, label_canonica]
      )
    end
    return { "id" => nil, "nome" => label_canonica } unless row && row["id"]

    exact_row = DB.get_first_row(
      "SELECT id, nome FROM categorie WHERE ((gruppo_id = ? AND topic_id = ?) OR (gruppo_id IS NOT NULL)) AND LOWER(nome) = ? AND nome = ? LIMIT 1",
      [gruppo_id, topic_id, label.downcase, label_canonica]
    )
    row = exact_row || row

    if row["nome"].to_s.strip != label_canonica
      duplicate_canonico = DB.get_first_value(
        "SELECT 1 FROM categorie WHERE LOWER(nome) = ? AND nome = ? LIMIT 1",
        [label.downcase, label_canonica]
      )
      unless duplicate_canonico
        DB.execute(
          "UPDATE categorie SET nome = ? WHERE id = ? AND LOWER(nome) = ? AND nome <> ?",
          [label_canonica, row["id"].to_i, label.downcase, label_canonica]
        )
      end
    end

    canonical = DB.get_first_row(
      "SELECT id, nome FROM categorie WHERE id = ? LIMIT 1",
      [row["id"].to_i]
    ) || row
    canonical["nome"] = label_canonica if canonical["nome"].to_s.strip != label_canonica
    canonical
  end

  def self.ensure_categoria_temporanea(gruppo_id, topic_id, nome)
    label = self.normalizza_categoria_nome(nome)
    return nil if label.empty?

    # La categoria effimera non viene mai inserita nel catalogo persistente.
    # Viene trattata come metadato derivato dal parsing del nome dell'item.
    nil
  end

  def self.categoria_preferita_db(gruppo_id, topic_id, nome)
    label = self.normalizza_categoria_nome(nome)
    return nil if label.empty?

    gruppo_id = gruppo_id.to_i
    topic_id = topic_id.to_i
    label_canonica = self.categoria_nome_canonica(label)

    row = DB.get_first_row(
      "SELECT id, nome FROM categorie WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ? AND nome = ? LIMIT 1",
      [gruppo_id, topic_id, label.downcase, label_canonica]
    )
    if row && row["id"]
      row = row.dup
      row["nome"] = label_canonica
      return row
    end

    row = DB.get_first_row(
      "SELECT id, nome FROM categorie WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ? ORDER BY CASE WHEN nome = ? THEN 0 ELSE 1 END, id ASC LIMIT 1",
      [gruppo_id, topic_id, label.downcase, label_canonica]
    )
    unless row && row["id"]
      row = DB.get_first_row(
        "SELECT id, nome FROM categorie WHERE LOWER(nome) = ? ORDER BY CASE WHEN nome = ? THEN 0 ELSE 1 END, id ASC LIMIT 1",
        [label.downcase, label_canonica]
      )
    end
    return nil unless row && row["id"]

    if row["nome"].to_s.strip != label_canonica
      already_canonical = DB.get_first_value(
        "SELECT 1 FROM categorie WHERE LOWER(nome) = ? AND nome = ? LIMIT 1",
        [label.downcase, label_canonica]
      )
      unless already_canonical
        DB.execute(
          "UPDATE categorie SET nome = ? WHERE id = ? AND LOWER(nome) = ? AND nome <> ?",
          [label_canonica, row["id"].to_i, label.downcase, label_canonica]
        )
      end
    end

    canonical = DB.get_first_row(
      "SELECT id, nome FROM categorie WHERE id = ? LIMIT 1",
      [row["id"].to_i]
    ) || row
    canonical["nome"] = label_canonica if canonical["nome"].to_s.strip != label_canonica
    canonical
  end

  def self.parse_nome_categoria(raw_nome, categoria_id_explicit = nil, categoria_attiva = nil, gruppo_id = nil, topic_id = 0)
    testo = raw_nome.to_s.strip
    categoria_id_explicit = categoria_id_explicit.to_i if categoria_id_explicit
    categoria_attiva = categoria_attiva.to_i if categoria_attiva
    gruppo_id = gruppo_id.to_i if gruppo_id
    topic_id = topic_id.to_i

    if testo.empty?
      categoria_finale = categoria_attiva && categoria_attiva > 0 ? categoria_attiva : nil
      return {
        nome: testo,
        categoria_id: categoria_finale,
        categoria_nome: nil,
        categoria_temporanea: nil,
        categoria_esplicita: false
      }
    end

    if testo.include?("&")
      nome_base, categoria_label = testo.split("&", 2)
      nome_base = self.normalizza_categoria_nome(nome_base)
      categoria_label = self.normalizza_categoria_nome(categoria_label)

      if nome_base.empty? || categoria_label.empty?
        categoria_finale = categoria_attiva && categoria_attiva > 0 ? categoria_attiva : nil
        return { nome: testo, nome_db: testo, categoria_id: categoria_finale, categoria_nome: nil, categoria_temporanea: nil, categoria_esplicita: false }
      end

      categoria_row = self.categoria_preferita_db(gruppo_id, topic_id, categoria_label)
      if categoria_row && categoria_row["id"]
        categoria_finale = categoria_row["id"].to_i
        categoria_finale = categoria_attiva if categoria_attiva && categoria_attiva > 0 && categoria_finale.nil?
        categoria_nome = categoria_row["nome"].to_s.strip
        return {
          nome: nome_base,
          nome_db: nome_base,
          categoria_id: categoria_finale,
          categoria_nome: categoria_nome,
          categoria_temporanea: nil,
          categoria_esplicita: true
        }
      end

      categoria_temporanea = self.categoria_nome_canonica(categoria_label)
      return {
        nome: nome_base,
        nome_db: testo,
        categoria_id: nil,
        categoria_nome: categoria_temporanea,
        categoria_temporanea: categoria_temporanea,
        categoria_esplicita: true
      }
    end

    if categoria_id_explicit && categoria_id_explicit > 0
      return {
        nome: testo,
        categoria_id: categoria_id_explicit,
        categoria_nome: nil,
        categoria_temporanea: nil,
        categoria_esplicita: true
      }
    end

    categoria_finale = categoria_attiva && categoria_attiva > 0 ? categoria_attiva : nil
    {
      nome: testo,
      categoria_id: categoria_finale,
      categoria_nome: nil,
      categoria_temporanea: nil,
      categoria_esplicita: false
    }
  end

  def self.risolvi_categoria_default(gruppo_id, topic_id, nome, categoria_id_explicit = nil)
    categoria_id_explicit = categoria_id_explicit.to_i if categoria_id_explicit
    return nil if categoria_id_explicit && categoria_id_explicit <= 0
    return categoria_id_explicit if categoria_id_explicit && categoria_id_explicit > 0

    nome_norm = nome.to_s.strip
    return nil if nome_norm.empty?

    norm = nome_norm.gsub(/[^a-zA-Z0-9\s]/, " ").gsub(/\s+/, " ").strip.downcase
    return nil if norm.empty?

    candidati = []
    candidati << norm

    senza_quantita = norm.sub(/\A\d+\s+/, "").strip
    candidati << senza_quantita unless senza_quantita.empty? || senza_quantita == norm

    parole = senza_quantita.split(/\s+/).reject(&:empty?)
    parole.each do |parola|
      candidati << parola
    end

    # Punti di priorità: nome esatto > nome senza quantità > token semantico significativo.
    candidati.uniq!

    candidati.each do |label|
      next if label.to_s.strip.empty?

      row = DB.get_first_row(
        "SELECT last_categoria_id FROM storico_articoli WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ? ORDER BY ultima_aggiunta DESC, updated_at DESC LIMIT 1",
        [gruppo_id.to_i, topic_id.to_i, label]
      )
      next unless row

      categoria_id = row["last_categoria_id"].to_i
      next if categoria_id <= 0

      esiste = DB.get_first_value("SELECT 1 FROM categorie WHERE id = ?", [categoria_id])
      return categoria_id if esiste
    end

    nil
  end

  def self.aggiorna_last_categoria_storico(gruppo_id, topic_id, nome, categoria_id)
    categoria_id = categoria_id.to_i if categoria_id
    return if categoria_id.nil? || categoria_id <= 0

    nome_norm = nome.to_s.strip
    return if nome_norm.empty?

    DB.execute(
      "UPDATE storico_articoli SET last_categoria_id = ?, updated_at = datetime('now') WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ?",
      [categoria_id, gruppo_id.to_i, topic_id.to_i, nome_norm.downcase]
    )

    # Se il record non esiste ancora, lo creiamo con il dato minimo necessario.
    return if DB.changes > 0

    DB.execute(
      "INSERT OR IGNORE INTO storico_articoli (gruppo_id, topic_id, nome, last_categoria_id, conteggio, ultima_aggiunta, updated_at)
       VALUES (?, ?, ?, ?, 1, datetime('now'), datetime('now'))",
      [gruppo_id.to_i, topic_id.to_i, nome_norm, categoria_id]
    )
  end

  # LA SCOPETTA (Cleanup & Storico)
  # ----------------------------------------------------------------------------
  # Cancella gli articoli comprati e aggiorna il conteggio nello storico
  def self.esegui_scopetta(gruppo_id, topic_id = 0, target_ids = nil)
    puts "\n🧹 [SCOPETTA] Inizio esegui_scopetta - G:#{gruppo_id}, T:#{topic_id}"

    if target_ids
      if target_ids.empty?
        query = "SELECT id, nome, categoria_id, link_url, gtin, creato_da, comprato, deleted FROM items WHERE 1 = 0"
        params = []
      else
        placeholders = target_ids.map { "?" }.join(",")
        query = <<~SQL
          SELECT id, nome, categoria_id, link_url, gtin, creato_da, comprato, deleted
          FROM items
          WHERE id IN (#{placeholders})
            AND (deleted = 1 OR TRIM(COALESCE(comprato, '')) != '')
        SQL
        params = target_ids
      end
      puts "🧹 [SCOPETTA] Modalità: target_ids (#{target_ids.size} items)"
    else
      query = <<~SQL
        SELECT id, nome, categoria_id, link_url, gtin, creato_da, comprato, deleted
        FROM items
        WHERE gruppo_id = ?
          AND topic_id = ?
          AND (deleted = 1 OR TRIM(COALESCE(comprato, '')) != '')
      SQL
      params = [gruppo_id, topic_id]
      puts "🧹 [SCOPETTA] Modalità: query da DB"
    end

    DB.transaction do
      if gruppo_id && topic_id
        DB.execute(
          "UPDATE items SET disponibile = 1 WHERE gruppo_id = ? AND topic_id = ? AND COALESCE(disponibile, 1) = 0 AND deleted = 0 AND TRIM(COALESCE(comprato, '')) = ''",
          [gruppo_id, topic_id]
        )
      end
    end

    da_cancellare = DB.execute(query, params)
    puts "🧹 [SCOPETTA] Articoli candidati alla rimozione: #{da_cancellare.size}"
    return 0 if da_cancellare.empty?

    DB.transaction do
      da_cancellare.each do |item|
        puts "🧹 [SCOPETTA] Elaborando: '#{item["nome"]}' (ID:#{item["id"]})"
        if item["comprato"].to_s.strip != ""
          foto = DB.get_first_row("SELECT file_id, file_unique_id FROM item_images WHERE item_id = ? ORDER BY id DESC LIMIT 1", [item["id"]])
          storico_id = self.upsert_storico_articolo(gruppo_id, topic_id, item["nome"], item["creato_da"], item["comprato"], item["link_url"], foto && foto["file_id"], foto && foto["file_unique_id"], item["categoria_id"])
          self.registra_prodotto_storico(storico_id, item["gtin"], acquistato: true) if storico_id && item["gtin"]
          # La categoria può essere stata assegnata dopo l'inserimento: registriamo quella effettiva.
          nome_storico = self.pulisci_nome_e_link(item["nome"], item["link_url"])[:nome]
          self.aggiorna_last_categoria_storico(gruppo_id, topic_id, nome_storico, item["categoria_id"])
          self.aggiorna_statistica_categoria(gruppo_id, topic_id, item["nome"], item["categoria_id"])
        end
      end

      puts "🧹 [SCOPETTA] Cancellazione items..."
      ids_del = da_cancellare.map { |i| i["id"] }
      p_del = ids_del.map { "?" }.join(",")
      DB.execute("DELETE FROM item_images WHERE item_id IN (#{p_del})", ids_del)
      puts "🧹 [SCOPETTA] Images cancellate: #{ids_del.size}"

      DB.execute("DELETE FROM items WHERE id IN (#{p_del})", ids_del)
      puts "🧹 [SCOPETTA] Items cancellati: #{ids_del.size}"
    end

    puts "✅ [SCOPETTA] Completata - #{da_cancellare.size} articoli elaborati\n"
    da_cancellare.size
  end

  # ----------------------------------------------------------------------------
  # REGISTRAZIONE UTENTE (WHITELIST)
  # ----------------------------------------------------------------------------
def self.registra_utente(user_id, first_name, last_name)
    fn = first_name.to_s.upcase.gsub(/[^A-Z]/, '')
    ln = last_name.to_s.upcase.gsub(/[^A-Z]/, '')
    
    # 1. Costruiamo il vettore di tutte le combinazioni possibili (senza duplicati)
    possibilita = []
    
    # A. Nome fisso (prima lettera) + scorrimento lettere cognome (es: MB, ME, MN...)
    if fn[0]
      ln.chars.each { |char_l| possibilita << "#{fn[0]}#{char_l}" }
    end
    
    # B. Cognome fisso (prima lettera) + scorrimento lettere nome (es: MB, AB, RB...)
    if ln[0]
      fn.chars.each { |char_f| possibilita << "#{char_f}#{ln[0]}" }
    end
    
    # C. Tutte le combinazioni incrociate rimanenti (es: MA, MT, EB, EN...)
    fn.chars.each do |char_f|
      ln.chars.each { |char_l| possibilita << "#{char_f}#{char_l}" }
    end

    # Pulizia: togliamo duplicati e stringhe corte
    possibilita = possibilita.uniq.select { |p| p.length == 2 }
    
    # 2. Cerchiamo la prima libera nel database
    initials = nil
    possibilita.each do |p|
      # Verifichiamo se p è già usato da un ALTRO utente
      count = DB.get_first_value("SELECT COUNT(*) FROM user_names WHERE initials = ? AND user_id != ?", [p, user_id]).to_i
      if count == 0
        initials = p
        break
      end
    end

    # 3. Fallback estremo
    initials ||= "UT"

    # 4. Salvataggio atomico (wrappato in transazione per consistenza)
    DB.transaction do
      DB.execute(
        "INSERT OR REPLACE INTO user_names (user_id, first_name, last_name, initials, aggiornato_il) 
         VALUES (?, ?, ?, ?, datetime('now'))",
        [user_id, first_name, last_name, initials]
      )
      
      DB.execute("INSERT OR IGNORE INTO whitelist (user_id, added_at) VALUES (?, datetime('now'))", [user_id])
    end
    
    puts "🎨 [INITIALS] Per #{first_name} #{last_name} assegnato: [#{initials}]"
  rescue => e
    puts "❌ [DATA_ERROR] Errore registrazione utente: #{e.message}"
  end
  
  # In db.rb -> class DataManager

# Verifica se l'articolo è già "attivo" in lista
def self.in_lista?(g_id, t_id, nome)
  DB.get_first_value(
    "SELECT id FROM items WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ? AND (comprato IS NULL OR comprato = '')",
    [g_id, t_id, nome.downcase]
  )
end

# Rimuove l'articolo attivo (per la deselezione dalla checklist)
def self.rimuovi_da_lista(item_id)
  item = DB.get_first_row("SELECT categoria_id FROM items WHERE id = ?", [item_id])
  DB.execute("DELETE FROM items WHERE id = ?", [item_id])
  cleanup_categoria_temporanea_se_orfana(item["categoria_id"]) if item && item["categoria_id"]
  DB.changes > 0
end

# Ripristino DRY unificato per inserimento da storico (usato da checklist e storico acquisti)
# Instrada su aggiungi_articoli per ereditare categoria (effimera o last_categoria_id) e link,
# poi recupera l'ultima foto nota per l'articolo se quello ripristinato non ne ha già una.
def self.ripristina_da_checklist(g_id, t_id, nome, user_id, gtin = nil)
  storico = DB.get_first_row(
    "SELECT nome, link_url, last_categoria_id, last_file_id, last_file_unique_id, metadata_json FROM storico_articoli WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ?",
    [g_id, t_id, nome.to_s.strip.downcase]
  )

  metadata = storico ? self.deserializza_storico_metadata(storico, g_id, t_id) : {}
  nome_da_inserire = metadata["nome"].to_s.strip
  nome_da_inserire = nome if nome_da_inserire.empty?
  categoria = metadata["categoria"]
  nome_da_inserire = if categoria && categoria["tipo"] == "effimera" && categoria["nome"].to_s.strip != ""
    "#{nome_da_inserire} & #{categoria["nome"]}"
  else
    nome_da_inserire
  end
  link_url = metadata["link_url"].to_s.strip
  link_url = nil if link_url.empty?

  ids = self.aggiungi_articoli(
    gruppo_id: g_id,
    user_id: user_id,
    items_text: nome_da_inserire,
    topic_id: t_id,
    link_url: link_url,
    gtin: gtin,
    split_items: false,
    categoria_id: categoria && categoria["tipo"] == "canonica" ? categoria["id"] : nil
  )

  file_id = metadata.dig("foto", "file_id").to_s.strip
  if !file_id.empty? && ids.any?
    item_id = ids.first
    ha_foto = DB.get_first_value("SELECT 1 FROM item_images WHERE item_id = ? LIMIT 1", [item_id])
    unless ha_foto
      DB.execute(
        "INSERT INTO item_images (item_id, file_id, file_unique_id) VALUES (?, ?, ?)",
        [item_id, file_id, metadata.dig("foto", "file_unique_id")]
      )
    end
  end

  ids
end

# Alias per retrocompatibilità (rimanda a ripristina_da_checklist)
def self.ripristina_da_storico(g_id, t_id, nome, user_id)
  self.ripristina_da_checklist(g_id, t_id, nome, user_id)
end

# Verifichiamo che questo metodo esista (riga 259 del tuo file)
def self.prendi_telegram_chat_id(g_id)
  return nil if g_id == 0
  DB.get_first_value("SELECT chat_id FROM gruppi WHERE id = ?", [g_id])
end

	
  def self.separa_items(raw_text)
    raw_text.to_s.split(/\s*(?:&&|\||,)\s*/).map(&:strip).reject(&:empty?)
  end

  # ----------------------------------------------------------------------------
  # PILASTRO '+': AGGIUNTA ARTICOLI
  # ----------------------------------------------------------------------------
  def self.aggiungi_articoli(gruppo_id:, user_id:, items_text:, topic_id: 0, link_url: nil, gtin: nil, split_items: true, categoria_id: nil)
    puts "[DATA_MONITOR] 📝 Scrittura Articoli -> G:#{gruppo_id} | T:#{topic_id} | U:#{user_id}"

    nomi = if items_text.is_a?(Array)
      items_text.map { |nome| nome.to_s.strip }.reject(&:empty?)
    elsif split_items
      self.separa_items(items_text)
    else
      [items_text.to_s.strip].reject(&:empty?)
    end
    return [] if nomi.empty?
    # Rete di sicurezza: un gruppo che vive su Altervista non si scrive mai qui.
    raise "gruppo #{gruppo_id} esterno: scrittura locale rifiutata" if defined?(Ponte) && Ponte.remoto(gruppo_id)

    gtin = normalizza_gtin(gtin)
    gtin = nil if nomi.size != 1
    # il catalogo resta pulito: la descrizione è il nome, senza la parte "& categoria"
    upsert_prodotto(gtin, nomi.first.split("&", 2).first.strip) if gtin

    # Proprietà associativa: "A, B, C & categoria" assegna "categoria" a TUTTI gli item,
    # non solo all'ultimo segmento dove il parser "&" incontra il testo per primo.
    if split_items && nomi.size > 1 && nomi.count { |n| n.include?("&") } == 1 && nomi.last.include?("&")
      _, categoria_label = nomi.last.split("&", 2)
      categoria_condivisa = self.normalizza_categoria_nome(categoria_label)
      unless categoria_condivisa.empty?
        nomi = nomi.map { |n| n.include?("&") ? n : "#{n} & #{categoria_condivisa}" }
      end
    end

    categoria_id = categoria_id.to_i if categoria_id
    categoria_id = nil if categoria_id && categoria_id <= 0
    if categoria_id
      esiste_categoria = DB.get_first_value("SELECT 1 FROM categorie WHERE id = ?", [categoria_id])
      categoria_id = nil unless esiste_categoria
    end

    link_pulito = link_url.to_s.strip
    link_pulito = nil if link_pulito.empty?

    # Link IKEA, Decathlon o Amazon senza una categoria scelta: va in quella del negozio (fissa se esiste, altrimenti effimera)
    negozio = !categoria_id && NEGOZI_CON_CATEGORIA.find { |n| n.supports?(link_pulito) }
    if negozio
      nomi = nomi.map { |n| n.include?("&") ? n : "#{n} & #{negozio::CATEGORIA}" }
    end

    ids_creati = []

    DB.transaction do
      nomi.each do |raw_nome|
        cleaned = self.pulisci_nome_e_link(raw_nome, link_pulito)
        parsed = self.parse_nome_categoria(cleaned[:nome], categoria_id, nil, gruppo_id, topic_id)
        nome = parsed[:nome]
        nome_db = parsed[:nome_db] || nome
        item_link_pulito = cleaned[:link_url]

        categoria_effettiva = if parsed[:categoria_esplicita]
          parsed[:categoria_id]
        else
          parsed[:categoria_id] || self.risolvi_categoria_default(gruppo_id, topic_id, nome, categoria_id)
        end

        next if nome.empty?

        esiste = DB.get_first_value("SELECT id FROM items WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ? AND comprato = '' AND deleted = 0", [gruppo_id, topic_id, nome_db.downcase])
        # stesso GTIN già attivo in questa lista (con un altro nome): è lo stesso prodotto, si completa quello
        # senza ridargli un nome e senza toccare una categoria già scelta.
        gia_per_gtin = !esiste && gtin ? DB.get_first_value(
          "SELECT id FROM items WHERE gruppo_id = ? AND topic_id = ? AND gtin = ? AND deleted = 0 AND comprato = '' ORDER BY id LIMIT 1",
          [gruppo_id, topic_id, gtin]
        ) : nil
        if gia_per_gtin
          DB.execute("UPDATE items SET link_url = COALESCE(NULLIF(TRIM(link_url), ''), ?) WHERE id = ?", [item_link_pulito, gia_per_gtin]) if item_link_pulito
          DB.execute("UPDATE items SET categoria_id = ? WHERE id = ? AND categoria_id IS NULL", [categoria_effettiva, gia_per_gtin]) if categoria_effettiva
          ids_creati << gia_per_gtin
          next
        end

        if esiste
          if item_link_pulito
            DB.execute(
              "UPDATE items SET link_url = COALESCE(NULLIF(TRIM(link_url), ''), ?) WHERE id = ?",
              [item_link_pulito, esiste]
            )
          end
          if categoria_effettiva
            DB.execute("UPDATE items SET categoria_id = ? WHERE id = ?", [categoria_effettiva, esiste])
          end
          DB.execute("UPDATE items SET gtin = ? WHERE id = ?", [gtin, esiste]) if gtin
          if categoria_effettiva
            self.aggiorna_last_categoria_storico(gruppo_id, topic_id, nome, categoria_effettiva)
          end
          ids_creati << esiste
          next
        end

        DB.execute("INSERT INTO items (gruppo_id, topic_id, creato_da, nome, link_url, gtin, categoria_id) VALUES (?, ?, ?, ?, ?, ?, ?)",
          [gruppo_id, topic_id, user_id, nome_db, item_link_pulito, gtin, categoria_effettiva])
        ids_creati << DB.last_insert_row_id
        if categoria_effettiva
          self.aggiorna_last_categoria_storico(gruppo_id, topic_id, nome, categoria_effettiva)
        end
      end
    end

    puts "[DATA_MONITOR] ✅ Successo: #{ids_creati.size} record pronti."
    ids_creati
  rescue => e
    puts "❌ [DATA_ERROR] Errore in aggiungi_articoli: #{e.message}"
    raise e
  end

  # ========================================
  # 🔧 NORMALIZZAZIONE STORICO ARTICOLI
  # Questa routine viene eseguita occasionalmente dal cleanup_manager,
  # e può essere richiamata soltanto dal creatore dell'app (whitelist).
  # L'obiettivo è:
  # 1. salvare i nuovi record con nomi capitalizzati (prima lettera maiuscola)
  # 2. unire righe duplicate create solo per differenze di case
  # L'operazione è idempotente e avvolta in transazione.
  # ========================================
  # 🔧 NORMALIZZAZIONE STORICO ARTICOLI
  # Questa routine viene eseguita occasionalmente dal cleanup_manager,
  # e può essere richiamata soltanto dal creatore dell'app (whitelist).
  # L'obiettivo è:
  # 1. salvare i nuovi record con nomi capitalizzati (prima lettera maiuscola)
  # 2. unire righe duplicate create solo per differenze di case
  # L'operazione è idempotente e avvolta in transazione.
  def self.pulisci_storico_capitalize
    puts "\n🔧 [CLEANUP] Inizio pulisci_storico_capitalize..."
    
    DB.transaction do
      # 1. Pulisci i record con nome vuoto/NULL
      empty_records = DB.execute("SELECT id FROM storico_articoli WHERE nome IS NULL OR nome = ''")
      if empty_records.size > 0
        ids_to_delete = empty_records.map { |r| r["id"] }
        placeholders = ids_to_delete.map { "?" }.join(",")
        DB.execute("DELETE FROM storico_articoli WHERE id IN (#{placeholders})", ids_to_delete)
        puts "   ✓ Eliminati #{ids_to_delete.size} record con nome vuoto"
      end
      
      # 2. Trova e consolida i duplicati che l'UPDATE creerebbe nello stesso topic
      duplicates_query = <<~SQL
        SELECT 
          UPPER(SUBSTR(LOWER(nome),1,1)) || SUBSTR(LOWER(nome),2) as nome_normalizzato,
          gruppo_id,
          COALESCE(topic_id, 0) as topic_id_scelto,
          MAX(NULLIF(TRIM(link_url), '')) as link_url_scelto,
          GROUP_CONCAT(id) as ids,
          SUM(conteggio) as total_count
        FROM storico_articoli
        GROUP BY UPPER(SUBSTR(LOWER(nome),1,1)) || SUBSTR(LOWER(nome),2), gruppo_id, COALESCE(topic_id, 0)
        HAVING COUNT(*) > 1
      SQL
      
      duplicates = DB.execute(duplicates_query)
      if duplicates.size > 0
        duplicates.each do |dup|
          ids = dup["ids"].split(",").map(&:to_i)
          total = dup["total_count"]
          topic_scelto = dup["topic_id_scelto"] || 0
          
          # Elimina tutti i duplicati
          placeholders = ids.map { "?" }.join(",")
          DB.execute("DELETE FROM storico_articoli WHERE id IN (#{placeholders})", ids)
          
          # Inserisce uno consolidato
          DB.execute(
            "INSERT INTO storico_articoli (gruppo_id, topic_id, nome, link_url, conteggio, updated_at, ultima_aggiunta) VALUES (?, ?, ?, ?, ?, datetime('now'), datetime('now'))",
            [dup["gruppo_id"], topic_scelto, dup["nome_normalizzato"], dup["link_url_scelto"], total]
          )
        end
        puts "   ✓ Consolidati #{duplicates.size} insiemi di duplicati pre-esistenti"
      end
      
      # 3. Normalizza tutti i nomi
      count_before = DB.get_first_value("SELECT COUNT(*) FROM storico_articoli").to_i
      DB.execute("UPDATE storico_articoli SET nome = UPPER(SUBSTR(LOWER(nome),1,1)) || SUBSTR(LOWER(nome),2)")
      count_after = DB.get_first_value("SELECT COUNT(*) FROM storico_articoli").to_i
      
      puts "   ✓ Normalizzazione completata (#{count_before} → #{count_after} record)"
    end
    
    puts "✅ [CLEANUP] pulisci_storico_capitalize COMPLETATA CON SUCCESSO"
  rescue => e
    puts "❌ [DATA_ERROR] pulisci_storico_capitalize fallita: #{e.message}"
    raise
  end
  def self.salva_foto_articolo(item_id, file_id, file_unique_id)
    DB.execute(
      "INSERT INTO item_images (item_id, file_id, file_unique_id) VALUES (?, ?, ?)",
      [item_id, file_id, file_unique_id]
    )
  end

  # 1. VISIONE UTILIZZO (Portafoglio di Gruppo)
  # Da usare quando sei "dentro" una lista della spesa di un gruppo.
  # Se user_id e' presente, include sempre le carte personali dell'utente.
  def self.carte_disponibili_nel_gruppo(g_id, user_id = nil)
    group_id = g_id.to_i
    owner_id = user_id.to_i

    if owner_id <= 0
      query = <<-SQL
      SELECT c.id, c.nome, c.user_id,
             0 AS is_mia,
             1 AS is_condivisa,
             u.initials AS proprietario_init,
             c.nome AS nome_display
      FROM carte_fedelta c
      JOIN gruppo_carte_collegamenti l ON c.id = l.carta_id
      LEFT JOIN user_names u ON c.user_id = u.user_id
      WHERE l.gruppo_id = ?
      ORDER BY LOWER(c.nome) ASC
    SQL
      return DB.execute(query, [group_id])
    end

    if group_id == 0
      query = <<-SQL
      SELECT c.id, c.nome, c.user_id,
             1 AS is_mia,
             CASE WHEN EXISTS (
               SELECT 1 FROM gruppo_carte_collegamenti l WHERE l.carta_id = c.id
             ) THEN 1 ELSE 0 END AS is_condivisa,
             NULL AS proprietario_init,
             c.nome AS nome_display
      FROM carte_fedelta c
      WHERE c.user_id = ?
      ORDER BY LOWER(c.nome) ASC
    SQL
      return DB.execute(query, [owner_id])
    end

    query = <<-SQL
    SELECT c.id, c.nome, c.user_id,
           CASE WHEN c.user_id = ? THEN 1 ELSE 0 END AS is_mia,
           CASE WHEN l.carta_id IS NULL THEN 0 ELSE 1 END AS is_condivisa,
           u.initials AS proprietario_init,
           CASE
             WHEN c.user_id = ? THEN c.nome
             WHEN u.initials IS NOT NULL AND TRIM(u.initials) != '' THEN c.nome || ' (' || u.initials || ')'
             ELSE c.nome
           END AS nome_display
    FROM carte_fedelta c
    LEFT JOIN gruppo_carte_collegamenti l
      ON c.id = l.carta_id AND l.gruppo_id = ?
    LEFT JOIN user_names u ON c.user_id = u.user_id
    WHERE c.user_id = ? OR l.carta_id IS NOT NULL
    ORDER BY LOWER(c.nome) ASC
  SQL
    DB.execute(query, [owner_id, owner_id, group_id, owner_id])
  end

  # 2. VISIONE GESTIONE (Le mie condivisioni)
  # Da usare nel menu "Impostazioni" o "Le mie carte"
  def self.mie_carte_e_condivisioni(u_id)
    query = <<-SQL
    SELECT c.id, c.nome, GROUP_CONCAT(g.nome, ', ') as gruppi_nomi
    FROM carte_fedelta c
    LEFT JOIN gruppo_carte_collegamenti l ON c.id = l.carta_id
    LEFT JOIN gruppi g ON l.gruppo_id = g.id
    WHERE c.user_id = ?
    GROUP BY c.id
    ORDER BY LOWER(c.nome) ASC
  SQL
    DB.execute(query, [u_id])
  end

  def self.genera_header_contesto(g_id, t_id)
    g_id = g_id.to_i
    t_id = t_id.to_i

    return "👤 <b>LISTA PERSONALE</b>" if g_id == 0

    # Usiamo la logica di JOIN che hai già per recuperare entrambi i nomi
    res = DB.get_first_row(
      "SELECT g.nome as g_nome, t.nome as t_nome 
     FROM gruppi g 
     LEFT JOIN topics t ON g.chat_id = t.chat_id AND t.topic_id = ? 
     WHERE g.id = ?", [t_id, g_id]
    )

    return "🎯 <b>Gruppo #{g_id}</b>" unless res

    nome_gruppo = res["g_nome"]
    # CONSISTENZA: Se t_id è 0, usiamo "Generale". Se è un topic senza nome, usiamo "Topic ID"
    nome_topic = res["t_nome"] || (t_id == 0 ? "Generale" : "Topic #{t_id}")
    orario = Time.now.strftime("%H:%M:%S")
    "#{orario} <b>#{nome_gruppo}</b>: <i>#{nome_topic}</i>"
  end

  # In db.rb, dentro class DataManager
  # DRY: Metodo unificato per sincronizzazione nome gruppo (usato da aggiorna_nome_gruppo e cleanup_manager)
  def self.sincronizza_nome_gruppo(chat_id, nuovo_nome)
    nuovo_nome_pulito = nuovo_nome.to_s.strip
    return if nuovo_nome_pulito.empty?

    # Verifichiamo prima se il gruppo esiste
    esiste = DB.get_first_value("SELECT COUNT(*) FROM gruppi WHERE chat_id = ?", [chat_id])
    if esiste == 0
      puts "[DB_QUERY] ⚠️ Errore: Nessun gruppo trovato con ChatID #{chat_id}. Impossibile aggiornare nome."
      return
    end

    DB.execute("UPDATE gruppi SET nome = ? WHERE chat_id = ?", [nuovo_nome_pulito, chat_id])
    puts "[DB_QUERY] ✅ Nome gruppo aggiornato: '#{nuovo_nome_pulito}'"
  rescue => e
    puts "[DB_QUERY] ❌ Errore UPDATE GRUPPO: #{e.message}"
  end

  # Alias per retrocompatibilità
  def self.aggiorna_nome_gruppo(chat_id, nuovo_nome)
    self.sincronizza_nome_gruppo(chat_id, nuovo_nome)
  end

  def self.puo_visualizzare?(user_id, carta_id, chat_id)
    is_group = chat_id.to_i < 0

    if is_group
      # Nel gruppo: la carta DEVE essere collegata a quel gruppo specifico
      query = <<-SQL
      SELECT 1 FROM gruppo_carte_collegamenti l
      JOIN gruppi g ON l.gruppo_id = g.id
      WHERE g.chat_id = ? AND l.carta_id = ? LIMIT 1
    SQL
      return !!DB.get_first_value(query, [chat_id, carta_id])
    else
      # In privata: la carta deve essere MIA o condivisa in UN gruppo di cui faccio parte
      query = <<-SQL
      SELECT 1 WHERE EXISTS (
        SELECT 1 FROM carte_fedelta WHERE user_id = ? AND id = ?
        UNION
        SELECT 1 FROM gruppo_carte_collegamenti l
        JOIN memberships m ON l.gruppo_id = m.gruppo_id
        WHERE m.user_id = ? AND l.carta_id = ?
      )
    SQL
      return !!DB.get_first_value(query, [user_id, carta_id, user_id, carta_id])
    end
  end

  # In db.rb
  def self.prendi_tutte_le_carte_accessibili(user_id)
    puts "[DB_TRACE] 🔍 Generazione lista per U:#{user_id}"

    query = <<-SQL
    WITH carte_unite AS (
      -- 1. Le tue carte personali (Proprietario sei TU)
      SELECT c.id, c.nome, c.codice, c.formato, c.user_id, NULL as initials,
             1 as is_mia,
             CASE WHEN EXISTS (
               SELECT 1 FROM gruppo_carte_collegamenti l2 WHERE l2.carta_id = c.id
             ) THEN 1 ELSE 0 END as is_condivisa
      FROM carte_fedelta c
      WHERE c.user_id = ?
      
      UNION ALL
      
      -- 2. Carte condivise da ALTRI nei gruppi dove sei presente
      -- (Usa DISTINCT per evitare duplicati della stessa carta da gruppi diversi)
      SELECT DISTINCT c.id, c.nome, c.codice, c.formato, c.user_id, u.initials,
                      0 as is_mia,
                      1 as is_condivisa
      FROM carte_fedelta c
      JOIN gruppo_carte_collegamenti l ON c.id = l.carta_id
      JOIN memberships m ON l.gruppo_id = m.gruppo_id
      LEFT JOIN user_names u ON c.user_id = u.user_id
      WHERE m.user_id = ? 
        AND c.user_id != ? -- Non mostrare le tue come "condivise"
    )
    SELECT id, 
           codice,
           formato,
           user_id,
           MAX(is_mia) as is_mia,
           MAX(is_condivisa) as is_condivisa,
           CASE 
             WHEN initials IS NOT NULL THEN nome || ' (' || initials || ')'
             ELSE nome 
           END as nome_display
    FROM carte_unite
    GROUP BY id, nome_display -- Pulizia finale
    ORDER BY LOWER(nome_display) ASC
  SQL

    res = DB.execute(query, [user_id, user_id, user_id])
    puts "[DB_TRACE] ✅ #{res.size} carte trovate nell'indice accessibile."
    res
  end

  def self.set_topic_name(chat_id, topic_id, nome)
    t_id = topic_id.to_i
    nome_pulito = nome.to_s.strip
    return if nome_pulito.empty?

    puts "[TRACE_DB] 📥 Scrittura Topic... G_Chat:#{chat_id} T:#{t_id} Nome:#{nome_pulito}"

    # RIMOSSO: DB.execute("UPDATE gruppi SET nome = ...")
    # Non dobbiamo toccare la tabella gruppi qui, altrimenti perdiamo il nome originale.

    query = <<-SQL
    INSERT INTO topics (chat_id, topic_id, nome) 
    VALUES (?, ?, ?)
    ON CONFLICT(chat_id, topic_id) 
    DO UPDATE SET nome = excluded.nome
  SQL

    DB.execute(query, [chat_id, t_id, nome_pulito])
    puts "[TRACE_DB] ✅ Record Topic salvato."
  rescue => e
    puts "[TRACE_DB] ❌ ERRORE: #{e.message}"
  end

  def self.prendi_carte_gruppo(g_id)
    query = <<-SQL
    SELECT c.id, c.nome, c.user_id
    FROM cards c
    JOIN group_card_links gcl ON c.id = gcl.carta_id
    WHERE gcl.gruppo_id = ?
    ORDER BY LOWER(c.nome) ASC
  SQL
    DB.execute(query, [g_id])
  end

  #  def self.prendi_per_contesto(g_id, t_id)
  #    query = <<-SQL
  #    SELECT
  #      i.*,
  #      u1.initials AS autore_init,
  #      u2.initials AS buyer_init
  #    FROM items i
  #    LEFT JOIN user_names u1 ON i.creato_da = u1.user_id
  #    LEFT JOIN user_names u2 ON CAST(i.comprato AS INTEGER) = u2.user_id
  #    WHERE i.gruppo_id = ? AND i.topic_id = ?
  #    ORDER BY (i.comprato != ''), i.id DESC
  #  SQL
  #    DB.execute(query, [g_id, t_id])
  #  end

  def self.prendi_miei_ovunque(u_id)
    query = <<-SQL
    SELECT i.*, g.nome as nome_gruppo,
           COALESCE(t.nome, '') as nome_topic,
           u.initials AS user_initials,
           buyer.initials AS buyer_initials,
           c.id AS categoria_id,
           c.nome AS categoria_nome,
           (SELECT COUNT(*) FROM item_images img WHERE img.item_id = i.id) AS ha_foto
    FROM items i
    LEFT JOIN gruppi g ON i.gruppo_id = g.id
    LEFT JOIN topics t ON t.chat_id = g.chat_id AND t.topic_id = i.topic_id
    LEFT JOIN user_names u ON i.creato_da = u.user_id
    LEFT JOIN user_names buyer ON CAST(i.comprato AS INTEGER) = buyer.user_id
    LEFT JOIN categorie c ON i.categoria_id = c.id
    WHERE i.creato_da = ? 
    AND (i.gruppo_id = 0 OR i.gruppo_id IN (SELECT gruppo_id FROM memberships WHERE user_id = ?))
    ORDER BY i.gruppo_id, i.topic_id,
             #{self.item_state_order_sql("i")},
             CASE WHEN c.nome IS NULL THEN 1 ELSE 0 END ASC,
             c.nome ASC,
             LOWER(COALESCE(u.first_name, '')), LOWER(COALESCE(u.last_name, '')),
             datetime(i.creato_il) DESC, i.id DESC
  SQL
    self.ordina_items_per_categoria(DB.execute(query, [u_id, u_id]))
  end

  def self.prendi_tutto_ovunque(u_id)
    query = <<-SQL
    SELECT i.*, g.nome as nome_gruppo,
           COALESCE(t.nome, '') as nome_topic,
           u.initials AS user_initials,
           buyer.initials AS buyer_initials,
           c.id AS categoria_id,
           c.nome AS categoria_nome,
           (SELECT COUNT(*) FROM item_images img WHERE img.item_id = i.id) AS ha_foto
    FROM items i
    LEFT JOIN gruppi g ON i.gruppo_id = g.id
    LEFT JOIN topics t ON t.chat_id = g.chat_id AND t.topic_id = i.topic_id
    LEFT JOIN user_names u ON i.creato_da = u.user_id
    LEFT JOIN user_names buyer ON CAST(i.comprato AS INTEGER) = buyer.user_id
    LEFT JOIN categorie c ON i.categoria_id = c.id
    WHERE i.gruppo_id IN (SELECT gruppo_id FROM memberships WHERE user_id = ?)
       OR (i.gruppo_id = 0 AND i.creato_da = ?)
      ORDER BY i.gruppo_id, i.topic_id,
               #{self.item_state_order_sql("i")},
               CASE WHEN c.nome IS NULL THEN 1 ELSE 0 END ASC,
               c.nome ASC,
               LOWER(COALESCE(u.first_name, '')), LOWER(COALESCE(u.last_name, '')),
               datetime(i.creato_il) DESC, i.id DESC
  SQL
    self.ordina_items_per_categoria(DB.execute(query, [u_id, u_id]))
  end

  def self.aggiorna_membership(u_id, telegram_chat_id)
    # 1. Recuperiamo l'ID primario del database per quel gruppo
    g_id_db = DB.get_first_value("SELECT id FROM gruppi WHERE chat_id = ?", [telegram_chat_id])
    puts "g_id_db #{g_id_db} telegram_chat_id: #{telegram_chat_id}"
    # Se il gruppo non esiste ancora nel DB, non possiamo creare la membership
    return if g_id_db.nil?

    # 2. Ora inseriamo usando l'ID corretto (es. 48 invece di -100...)
    query = <<-SQL
    INSERT INTO memberships (user_id, gruppo_id, last_seen)
    VALUES (?, ?, CURRENT_TIMESTAMP)
    ON CONFLICT(user_id, gruppo_id) DO UPDATE SET
    last_seen = CURRENT_TIMESTAMP
  SQL

    begin
      DB.execute(query, [u_id, g_id_db])
    rescue SQLite3::Exception => e
      puts "❌ [DB ERROR] Errore aggiorna_membership: #{e.message}"
    end
  end

  def self.sincronizza_memberships_telegram(user_id, telegram_api)
    return 0 if user_id.to_i <= 0
    return 0 if DB.get_first_value("SELECT 1 FROM ospiti WHERE user_id = ?", [user_id.to_i]) # senza Telegram: niente da verificare

    candidati = DB.execute(
      <<-SQL,
        SELECT g.chat_id
        FROM gruppi g
        WHERE g.chat_id < 0
          AND NOT EXISTS (
            SELECT 1 FROM items i
            WHERE i.gruppo_id = g.id AND i.deleted = 0
          )
          AND NOT EXISTS (
            SELECT 1 FROM memberships m
            WHERE m.user_id = ? AND m.gruppo_id = g.id
          )
          AND g.creato_da != ?
          AND NOT EXISTS (
            SELECT 1 FROM items i
            WHERE i.gruppo_id = g.id AND i.creato_da = ?
          )
      SQL
      [user_id, user_id, user_id]
    )

    candidati.count do |gruppo|
      begin
        membro = telegram_api.get_chat_member(chat_id: gruppo["chat_id"], user_id: user_id)
        presente = %w[creator administrator member restricted].include?(membro.status.to_s)
        self.aggiorna_membership(user_id, gruppo["chat_id"]) if presente
        presente
      rescue => e
        puts "⚠️ [MEMBERSHIP] Verifica Telegram fallita: #{e.message}"
        false
      end
    end
  end

  def self.get_nome_articolo(item_id)
    nome = DB.get_first_value("SELECT nome FROM items WHERE id = ?", [item_id.to_i])
    puts "🔍 [DB_TRACE] ID:#{item_id} -> Nome recuperato: '#{nome}'"
    nome
  end

  def self.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
    return false if user_id.to_i <= 0 || gruppo_id.to_i <= 0

    DB.get_first_value(
      <<-SQL,
        SELECT 1
        FROM gruppi g
        WHERE g.id = ?
          AND (
            EXISTS (SELECT 1 FROM memberships m WHERE m.user_id = ? AND m.gruppo_id = g.id)
            OR g.creato_da = ?
            OR EXISTS (
              SELECT 1
              FROM items i
              WHERE i.gruppo_id = g.id
                AND i.creato_da = ?
            )
          )
        LIMIT 1
      SQL
      [gruppo_id, user_id, user_id, user_id]
    ) == 1
  end

  def self.prendi_gruppi_accessibili(user_id)
    return [] if user_id.to_i <= 0

    DB.execute(
      <<-SQL,
        SELECT DISTINCT g.id, g.nome, g.chat_id, g.notifiche_operazioni
        FROM gruppi g
        WHERE EXISTS (SELECT 1 FROM memberships m WHERE m.user_id = ? AND m.gruppo_id = g.id)
           OR g.creato_da = ?
           OR EXISTS (
             SELECT 1
             FROM items i
             WHERE i.gruppo_id = g.id
               AND i.creato_da = ?
           )
        ORDER BY g.nome
      SQL
      [user_id, user_id, user_id]
    )
  end

  def self.prendi_destinazioni_censite(user_id)
    destinazioni = [{ "chat_id" => 0, "topic_id" => 0, "nome" => "👤 Lista Personale", "g_nome" => "Privata" }]

    rows = self.prendi_gruppi_accessibili(user_id)
    rows.each do |r|
      chat_id = r["chat_id"].to_i
      topic_rows = DB.execute("SELECT topic_id, nome AS t_nome FROM topics WHERE chat_id = ? ORDER BY nome", [chat_id])
      if topic_rows.empty?
        topic_rows = [{ "topic_id" => 0, "t_nome" => "Generale" }]
      end

      topic_rows.each do |t|
        t_id = t["topic_id"] || 0
        t_label = t["t_nome"].to_s.strip.empty? ? (t_id == 0 ? "Generale" : "Topic #{t_id}") : t["t_nome"]
        destinazioni << {
          "gruppo_id" => r["id"].to_i,
          "chat_id" => chat_id,
          "topic_id" => t_id,
          "nome" => "👥 #{r["nome"]}: #{t_label}",
          "g_nome" => r["nome"],
        }
      end
    end
    destinazioni
  end
  # In db.rb
  def self.prendi_ultimi_acquisti_con_nomi(gruppo_id, topic_id, limite = 15)
    DB.execute(
      <<-SQL,
        SELECT s.id, s.nome, s.updated_at, s.conteggio, s.creato_da, s.comprato_da,
           s.link_url, s.last_categoria_id, s.metadata_json,
               COALESCE(NULLIF(TRIM(creatore.first_name || ' ' || IFNULL(creatore.last_name, '')), ''), 'Utente') AS creatore,
               COALESCE(NULLIF(TRIM(acquirente.first_name || ' ' || IFNULL(acquirente.last_name, '')), ''), 'Utente') AS acquirente,
               (SELECT 1 FROM items i
                WHERE i.gruppo_id = s.gruppo_id
                  AND i.topic_id = s.topic_id
                  AND LOWER(i.nome) = LOWER(s.nome)
                  AND (i.comprato IS NULL OR i.comprato = '')) AS in_lista
        FROM storico_articoli s
        LEFT JOIN user_names creatore ON s.creato_da = creatore.user_id
        LEFT JOIN user_names acquirente ON s.comprato_da = acquirente.user_id
        WHERE s.gruppo_id = ? AND s.topic_id = ? AND s.conteggio > 0
        ORDER BY datetime(s.updated_at) DESC, s.id DESC
        LIMIT ?
      SQL
      [gruppo_id, topic_id, limite]
    )
  end

  # Helper DRY: Base query articoli con JOIN a user_names (riutilizzato in più metodi)
  def self.get_base_query_articoli_con_metadata
    <<-SQL
    SELECT i.*, 
           IFNULL(s.conteggio, 0) as volte, 
           u1.initials AS autore_init,
           u2.initials AS buyer_init,
           c.nome AS categoria_nome,
           (SELECT COUNT(*) FROM item_images WHERE item_id = i.id) as ha_foto
    FROM items i
    LEFT JOIN storico_articoli s ON LOWER(i.nome) = LOWER(s.nome) 
      AND i.gruppo_id = s.gruppo_id AND i.topic_id = s.topic_id
    LEFT JOIN user_names u1 ON i.creato_da = u1.user_id 
    LEFT JOIN user_names u2 ON CAST(i.comprato AS INTEGER) = u2.user_id
    LEFT JOIN categorie c ON i.categoria_id = c.id
    SQL
  end

  def self.item_state_order_sql(alias_name = "i")
    <<-SQL
      CASE
        WHEN #{alias_name}.deleted = 1 THEN 3
        WHEN COALESCE(#{alias_name}.disponibile, 1) = 0 THEN 2
        WHEN TRIM(COALESCE(#{alias_name}.comprato, '')) != '' THEN 1
        ELSE 0
      END ASC
    SQL
  end

  def self.item_state_rank(item)
    return 3 if item["deleted"].to_i == 1
    return 2 if item["disponibile"] && item["disponibile"].to_i == 0
    return 1 if item["comprato"].to_s.strip != ""
    0
  end

  def self.item_ha_categoria?(item)
    return true if item["categoria_nome"].to_s.strip != ""

    parsed = self.parse_nome_categoria(
      item["nome"].to_s, item["categoria_id"], item["categoria_id"], item["gruppo_id"], item["topic_id"]
    )
    parsed[:categoria_nome].to_s.strip != ""
  end

  # Deriva nome visualizzato e categoria da una riga di storico_articoli, condiviso da
  # checklist (frequenza) e storico acquisti (cronologico).
  def self.categoria_da_storico(row, gruppo_id, topic_id)
    metadata = self.deserializza_storico_metadata(row, gruppo_id, topic_id)
    metadata_categoria = metadata["categoria"]
    if metadata_categoria.is_a?(Hash)
      return {
        nome: metadata["nome"].to_s.strip.empty? ? row["nome"].to_s.strip : metadata["nome"].to_s.strip,
        categoria_id: metadata_categoria["id"].to_i,
        categoria_nome: metadata_categoria["nome"].to_s.strip,
        effimera: metadata_categoria["tipo"].to_s == "effimera"
      }
    end

    nome_raw = row["nome"].to_s
    categoria_id = row["last_categoria_id"].to_i

    if categoria_id > 0
      nome_pulito = self.parse_nome_categoria(nome_raw, nil, nil, gruppo_id, topic_id)[:nome].to_s.strip
      nome_pulito = nome_raw.strip if nome_pulito.empty?
      canonica = DB.get_first_value("SELECT nome FROM categorie WHERE id = ?", [categoria_id]).to_s.strip
      return { nome: nome_pulito, categoria_id: categoria_id, categoria_nome: canonica, effimera: false } unless canonica.empty?
    end

    parsed = self.parse_nome_categoria(nome_raw, nil, nil, gruppo_id, topic_id)
    categoria_nome = parsed[:categoria_nome].to_s.strip
    nome_pulito = parsed[:nome].to_s.strip
    nome_pulito = nome_raw.strip if nome_pulito.empty?

    { nome: nome_pulito, categoria_id: 0, categoria_nome: categoria_nome, effimera: !categoria_nome.empty? }
  end

  def self.aggiorna_categoria_storico(id, categoria_id: nil, categoria_nome: nil, effimera: false)
    row = DB.get_first_row("SELECT * FROM storico_articoli WHERE id = ?", [id.to_i])
    return false unless row

    metadata = self.deserializza_storico_metadata(row, row["gruppo_id"], row["topic_id"])
    categoria_id = categoria_id.to_i if categoria_id
    categoria_nome = self.normalizza_categoria_nome(categoria_nome)
    categoria = if effimera && !categoria_nome.empty?
      { "tipo" => "effimera", "id" => nil, "nome" => categoria_nome }
    elsif categoria_id && categoria_id > 0
      nome = DB.get_first_value("SELECT nome FROM categorie WHERE id = ?", [categoria_id]).to_s.strip
      return false if nome.empty?
      { "tipo" => "canonica", "id" => categoria_id, "nome" => nome }
    end

    metadata["categoria"] = categoria
    DB.execute(
      "UPDATE storico_articoli SET last_categoria_id = ?, metadata_json = ?, updated_at = datetime('now') WHERE id = ?",
      [categoria && categoria["tipo"] == "canonica" ? categoria["id"] : nil, metadata.to_json, id.to_i]
    )
    true
  end

  def self.categoria_effettiva_nome(item)
    parsed = self.parse_nome_categoria(
      item["nome"].to_s, item["categoria_id"], item["categoria_id"], item["gruppo_id"], item["topic_id"]
    )
    if parsed[:categoria_esplicita] && parsed[:categoria_nome].to_s.strip != ""
      return parsed[:categoria_nome].to_s.strip
    end
    cat_nome = item["categoria_nome"].to_s.strip
    return cat_nome unless cat_nome.empty?
    parsed[:categoria_nome].to_s.strip
  end

  # Costruisce l'etichetta "nome & categoria" usata dalle notifiche di scopetta,
  # risolvendo sia le categorie canoniche (da categoria_id) sia quelle effimere (dal nome).
  def self.etichetta_scopetta(item, gruppo_id = nil, topic_id = 0)
    gruppo_id = item["gruppo_id"] if gruppo_id.nil?
    topic_id = item["topic_id"] unless item["topic_id"].nil?
    categoria_id = item["categoria_id"].to_i

    parsed = self.parse_nome_categoria(item["nome"].to_s, categoria_id, categoria_id, gruppo_id, topic_id)
    nome = parsed[:nome].to_s.strip
    nome = item["nome"].to_s.strip if nome.empty?

    categoria = item["categoria_nome"].to_s.strip
    if categoria.empty? && categoria_id > 0
      categoria = DB.get_first_value("SELECT nome FROM categorie WHERE id = ?", [categoria_id]).to_s.strip
    end
    categoria = parsed[:categoria_nome].to_s.strip if categoria.empty?

    categoria.empty? ? nome : "#{nome} & #{categoria}"
  end

  # Post-processiamo l'ordine SQL per raggruppare gli item per categoria effettiva (canonica o effimera)
  # nell'ordine alfabetico della categoria, mantenendo stabile l'ordine relativo degli item senza categoria.
  # Le categorie "Modello: ..." (assegnate al richiamo di un modello) vanno sotto le categorie normali,
  # ma sopra gli item senza categoria.
  def self.ordina_items_per_categoria(items)
    items.each_with_index.sort_by do |item, idx|
      cat = self.categoria_effettiva_nome(item)
      has_cat = !cat.empty?
      is_modello = cat.strip.downcase.start_with?("modello:")
      tier = if !has_cat
        2
      elsif is_modello
        1
      else
        0
      end
      [
        item["gruppo_id"].to_i,
        item["topic_id"].to_i,
        self.item_state_rank(item),
        tier,
        cat.downcase,
        idx
      ]
    end.map(&:first)
  end

  def self.articoli_attivi(gruppo_id, topic_id, user_id = nil, show_all: true)
    sql = self.get_base_query_articoli_con_metadata + <<-SQL
    WHERE i.gruppo_id = ? AND i.topic_id = ?
      AND SUBSTR(COALESCE(i.nome, ''), 1, LENGTH(?)) != ?
    SQL
    params = [gruppo_id.to_i, topic_id.to_i, CONFIG_PREFERITI_PREFISSO, CONFIG_PREFERITI_PREFISSO]

    unless show_all
      sql += " AND i.creato_da = ?"
      params << user_id.to_i
    end

    sql += <<-SQL
    ORDER BY
      #{self.item_state_order_sql("i")},
      CASE WHEN c.nome IS NULL THEN 1 ELSE 0 END ASC,
      c.nome ASC,
      volte DESC,
      i.id DESC
    SQL

    DB.execute(sql, params)
  end

  def self.prendi_articoli_ordinati(gruppo_id, topic_id)
    self.articoli_attivi(gruppo_id, topic_id, nil, show_all: true)
  end

  def self.prendi_foto_articolo(item_id)
    DB.execute("SELECT file_id, file_unique_id FROM item_images WHERE item_id = ?", [item_id.to_i])
  end

  # ----------------------------------------------------------------------------
  # PILASTRO '?': STORICO E RICERCA
  # ----------------------------------------------------------------------------
  def self.ricerca_storico(gruppo_id:, topic_id: 0, query: nil)
    puts "[DATA_MONITOR] 🔍 Lettura Storico -> G:#{gruppo_id} | T:#{topic_id} (Query: #{query || "Tutti"})"

    sql = "SELECT nome, conteggio, ultima_aggiunta FROM storico_articoli WHERE gruppo_id = ? AND topic_id = ?"
    params = [gruppo_id, topic_id]

    if query
      sql += " AND LOWER(nome) LIKE ?"
      params << "%#{query.downcase}%"
    end

    sql += " ORDER BY conteggio DESC, ultima_aggiunta DESC LIMIT 20"
    DB.execute(sql, params)
  end

  # ----------------------------------------------------------------------------
  # GESTIONE CONTESTO E CONFIGURAZIONE
  # ----------------------------------------------------------------------------
  def self.carica_config_utente(user_id)
    row = DB.get_first_row("SELECT value FROM config WHERE key = ?", ["context:#{user_id}"])
    row ? JSON.parse(row["value"]) : nil
  rescue => e
    puts "❌ [DATA_ERROR] Errore parsing config user #{user_id}: #{e.message}"
    nil
  end

  # Helper DRY: Carica config con default integrati
  def self.get_config_completa_utente(user_id, fallback_g_id = 0, fallback_t_id = 0)
    config = self.carica_config_utente(user_id)
    return {
      "db_id" => fallback_g_id,
      "topic_id" => fallback_t_id
    } if config.nil? || config.empty?
    config
  end

  def self.salva_config_utente(user_id, config_hash)
    puts "[DATA_MONITOR] ⚙️ Update Context Utente: #{user_id}"
    DB.execute(
      "INSERT OR REPLACE INTO config (key, value) VALUES (?, ?)",
      ["context:#{user_id}", config_hash.to_json]
    )
  end
  # ==============================================================================
  # SUPERSCOPETTA: pulizia trasversale degli acquisti dell'utente
  # ==============================================================================
  def self.articoli_da_superscopetta(user_id, _show_all)
    DB.execute(
      <<-SQL,
        SELECT i.id, i.nome, i.gruppo_id, i.topic_id, i.comprato, i.deleted, i.categoria_id
        FROM items i
        WHERE (
          CAST(i.comprato AS INTEGER) = ?
          OR (COALESCE(i.deleted, 0) = 1 AND i.creato_da = ?)
          )
          AND (
            (i.gruppo_id = 0 AND i.creato_da = ?)
            OR i.gruppo_id IN (SELECT gruppo_id FROM memberships WHERE user_id = ?)
          )
      SQL
      [user_id, user_id, user_id, user_id]
    )
  end

  # ----------------------------------------------------------------------------
  # GESTIONE AZIONI IN SOSPESO (PENDING ACTIONS)
  # ----------------------------------------------------------------------------
  # In db.rb, all'interno della classe DataManager

  def self.set_pending(chat_id:, topic_id:, action:, gruppo_id: 0)
    # Usiamo esattamente le colonne della tua tabella pending_actions
    puts "[DB_TRACE] 💾 Scrittura Pending -> Chat:#{chat_id} | Topic:#{topic_id} | Action:#{action}"

    sql = <<-SQL
    INSERT OR REPLACE INTO pending_actions (chat_id, topic_id, action, gruppo_id, creato_il) 
    VALUES (?, ?, ?, ?, datetime('now'))
  SQL

    # Rimuoviamo initiator_id se non è presente nello schema fisico del tuo db.rb
    DB.execute(sql, [chat_id, topic_id, action, gruppo_id])
  end

  def self.ottieni_pending(chat_id, topic_id)
    puts "[DB_TRACE] 🔍 Ricerca Pending -> Chat:#{chat_id} | Topic:#{topic_id}"

    # Cerchiamo per la chiave primaria composta chat_id + topic_id
    sql = "SELECT * FROM pending_actions WHERE chat_id = ? AND topic_id = ? LIMIT 1"
    row = DB.get_first_row(sql, [chat_id, topic_id])

    if row
      puts "[DB_TRACE] ✅ Trovato: #{row["action"]}"
    else
      puts "[DB_TRACE] ❌ Nessun pending trovato"
    end
    row
  end

  def self.rimuovi_pending(chat_id, topic_id = 0)
    puts "[DB_TRACE] 🧹 Rimozione Pending -> Chat:#{chat_id} | Topic:#{topic_id}"

    # Cancellazione mirata per liberare la chiave primaria (unico metodo di delete)
    sql = "DELETE FROM pending_actions WHERE chat_id = ? AND topic_id = ?"
    DB.execute(sql, [chat_id, topic_id])
  end

  def self.salva_nuova_carta(u_id, nome, codice, formato, img_path)
    DB.execute(
      "INSERT INTO carte_fedelta (user_id, nome, codice, formato, immagine_path) VALUES (?, ?, ?, ?, ?)",
      [u_id, nome, codice, formato.to_s, img_path]
    )
  end

  # Recupero dettaglio: la colonna restituita sarà 'tipo'
  def self.prendi_dettaglio_carta(carta_id, u_id)
    DB.get_first_row("SELECT * FROM carte_fedelta WHERE id = ? AND user_id = ?", [carta_id, u_id])
  end

  # Recupero lista
  def self.prendi_carte_utente(u_id)
    DB.execute("SELECT id, nome FROM carte_fedelta WHERE user_id = ? ORDER BY LOWER(nome) ASC", [u_id])
  end

  # In db.rb (DataManager)
  def self.elimina_carta(carta_id, u_id)
    DB.execute("DELETE FROM carte_fedelta WHERE id = ? AND user_id = ?", [carta_id, u_id])
  end

  # In db.rb all'interno di class DataManager
  # Recupera gruppo da chat_id Telegram. Torna hash vuoto se non trovato (fallback sicuro)
  def self.prendi_gruppo_da_chat_id(chat_id_telegram)
    DB.get_first_row("SELECT * FROM gruppi WHERE chat_id = ?", [chat_id_telegram]) || {}
  end

  # In db.rb all'interno di class DataManager

  # 1. Recupera i contesti (gruppi/topic) che contengono articoli rilevanti
  def self.prendi_gruppi_con_articoli(user_id, show_all_authors = false)
    if show_all_authors
      # Modalità "📦 TUTTI": Ogni gruppo/topic che ha ALMENO un articolo di CHIUNQUE,
      # inclusi gli item soft-deleted, che restano visibili ma marcati in fondo alla lista.
      query = <<-SQL
      SELECT DISTINCT g.id AS gruppo_id, g.nome AS gruppo_nome, g.chat_id, 
             COALESCE(i.topic_id, 0) AS topic_id, 0 AS ordine_lista
      FROM gruppi g
      JOIN memberships m ON g.id = m.gruppo_id
      JOIN items i ON g.id = i.gruppo_id
      UNION ALL
      SELECT 0, '👤 Lista Personale', NULL, 0, 1
      WHERE EXISTS (SELECT 1 FROM items WHERE gruppo_id = 0 AND creato_da = ?)
      ORDER BY ordine_lista DESC, gruppo_nome ASC, topic_id ASC
    SQL
      DB.execute(query, [user_id])
    else
      # Modalità "📋 I MIEI": Solo gruppi/topic dove IO ho aggiunto qualcosa,
      # inclusi gli item soft-deleted se sono stati creati da me.
      query = <<-SQL
      SELECT DISTINCT COALESCE(g.id, 0) AS gruppo_id, 
             COALESCE(g.nome, '👤 Lista Personale') AS gruppo_nome,
             g.chat_id, COALESCE(i.topic_id, 0) AS topic_id
      FROM items i
      LEFT JOIN gruppi g ON i.gruppo_id = g.id
      WHERE i.creato_da = ?
      ORDER BY gruppo_id = 0 DESC, g.nome ASC, topic_id ASC
    SQL
      DB.execute(query, [user_id])
    end
  end

  # In db.rb, dentro la classe DataManager
  def self.get_real_chat_id(g_id)
    return nil if g_id == 0
    DB.get_first_value("SELECT chat_id FROM gruppi WHERE id = ?", [g_id])
  end

  # 2. Recupera gli articoli effettivi
  def self.prendi_articoli_per_storico(g_id, t_id, user_id, show_all)
    self.articoli_attivi(g_id, t_id, user_id, show_all: show_all && g_id != 0)
  end

  def self.registra_gruppo_se_nuovo(chat_id, nome_gruppo, user_id)
    # 1. Cerchiamo se esiste già
    esistente = DB.get_first_row("SELECT id FROM gruppi WHERE chat_id = ?", [chat_id])
    return { status: :esistente, id: esistente["id"] } if esistente

    # 2. Se non esiste, inseriamo
    DB.execute(
      "INSERT INTO gruppi (nome, creato_da, chat_id) VALUES (?, ?, ?)",
      [nome_gruppo, user_id, chat_id]
    )
    nuovo_id = DB.get_first_value("SELECT last_insert_rowid()")
    { status: :creato, id: nuovo_id }
  rescue => e
    puts "❌ [DB ERROR] registra_gruppo: #{e.message}"
    { status: :errore, messaggio: e.message }
  end
end

DataManager.canonicalizza_gtin_esistenti

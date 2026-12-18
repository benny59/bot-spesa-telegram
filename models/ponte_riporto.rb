# frozen_string_literal: true

require "json"
require "net/http"
require_relative "ponte"
require_relative "whitelist"

# Percorso inverso del ponte: riporta sull'A51 un gruppo che viveva su Altervista (articoli, storico, modelli).
# Si lavora in due tempi: piano() legge e non scrive mai, applica() scrive tutto in una sola transazione.
# Si può ripetere: ciò che è già stato riportato (ponte_importati) non si duplica.
module PonteRiporto
  AVVISO_LINK = "🔗 " # prefisso che Altervista dà ai link ancora da leggere (SEGNO_LINK)

  DB.execute("CREATE TABLE IF NOT EXISTS ponte_importati (chiave TEXT PRIMARY KEY, valore INTEGER NOT NULL)")

  module_function

  def riga(tabella, tabelle) = tabelle.fetch(tabella, [])

  # tabelle: il contenuto di AltervistaClient#esporta["tabelle"]. Ritorna un piano; nessuna scrittura.
  def piano(locale, tabelle)
    remoto = Ponte.remoto(locale) or raise Ponte::Errore.new("Il gruppo #{locale} non vive su Altervista.", 400)
    gruppo = DB.get_first_row("SELECT id, nome, chat_id, creato_da FROM gruppi WHERE id = ?", [locale]) or
      raise Ponte::Errore.new("Gruppo A51 #{locale} inesistente.", 404)
    p = { locale: locale, remoto: remoto, nome: gruppo["nome"], blocchi: [], avvisi: [], liste: [], articoli: [], soliti: [], modelli: [] }

    utenti = DB.execute("SELECT user_id, remoto_id FROM ponte_utenti").to_h { |r| [r["remoto_id"].to_i, r["user_id"]] }
    nomi_remoti = riga("sl_utenti", tabelle).to_h { |u| [u["id"].to_i, u["nome"]] }
    sconosciuti = Hash.new(0)
    autore = lambda do |remoto_id|
      next gruppo["creato_da"] if remoto_id.nil? || remoto_id.to_s.empty?

      utenti.fetch(remoto_id.to_i) { sconosciuti[nomi_remoti[remoto_id.to_i] || "utente #{remoto_id}"] += 1; gruppo["creato_da"] }
    end

    # liste di Altervista -> liste dell'A51: la principale è il topic 0, le altre cercano un topic con lo stesso nome
    topic = DB.execute("SELECT topic_id, nome FROM topics WHERE chat_id = ?", [gruppo["chat_id"]])
              .to_h { |t| [t["nome"].to_s.downcase, t["topic_id"]] }
    liste = {}
    riga("sl_gruppi", tabelle).each do |g|
      if g["id"].to_i == remoto
        liste[remoto] = 0
      elsif g["padre_id"].to_i == remoto
        destino = topic[g["nome"].to_s.downcase]
        destino && destino != 0 ? liste[g["id"].to_i] = destino : p[:blocchi] << "La lista «#{g["nome"]}» non ha un topic con lo stesso nome sull'A51: crealo su Telegram e riprova."
      end
    end
    p[:blocchi] << "Il gruppo #{remoto} non esiste più su Altervista." unless liste.key?(remoto)
    p[:liste] = liste

    # categorie: per nome. Quelle che sull'A51 non esistono diventano "nome & categoria" (le categorie libere dell'A51)
    nome_categoria = riga("sl_categorie", tabelle).to_h { |c| [c["id"].to_i, c["nome"]] }
    locali = DB.execute("SELECT id, nome, gruppo_id FROM categorie WHERE gruppo_id IN (0, ?) AND COALESCE(topic_id, 0) = 0 ORDER BY gruppo_id", [locale])
               .to_h { |c| [c["nome"].downcase, c["id"]] } # il gruppo vince sulle comuni (ordinate dopo)
    categoria = lambda do |id, libera|
      nome = id.to_s.empty? ? libera.to_s : nome_categoria[id.to_i].to_s
      nome = libera.to_s if nome.empty?
      next [nil, nil] if nome.empty?

      locali[nome.downcase] ? [locali[nome.downcase], nil] : [nil, nome]
    end

    fatti = DB.execute("SELECT chiave, valore FROM ponte_importati WHERE chiave LIKE ?", ["%:#{remoto}:%"]).to_h { |r| [r["chiave"], r["valore"]] }
    foto = link = 0
    riga("sl_articoli", tabelle).each do |a|
      next unless liste.key?(a["gruppo_id"].to_i)

      chiave = "item:#{remoto}:#{a["uid"]}"
      next if fatti.key?(chiave)

      id_cat, libera = categoria.call(a["categoria_id"], a["categoria_nome"])
      nome = a["nome"].to_s
      (nome = nome.delete_prefix(AVVISO_LINK); link += 1) if nome.start_with?(AVVISO_LINK)
      nome = "#{nome} & #{libera}" if libera
      foto += 1 unless a["foto"].to_s.empty?
      presa = a["preso"].to_i == 1
      p[:articoli] << {
        chiave: chiave, topic_id: liste[a["gruppo_id"].to_i], nome: nome, gtin: a["gtin"].to_s, link_url: a["link_url"].to_s,
        categoria_id: id_cat, creato_da: autore.call(a["creato_da"]), creato_il: a["creato_il"].to_s[0, 19],
        comprato: presa ? (autore.call(a["comprato_da"]).to_s) : "", deleted: a["eliminato"].to_i == 1 ? 1 : 0,
        disponibile: a["disponibile"].to_s == "0" ? 0 : 1, oggi: a["oggi"].to_i == 1
      }
    end

    riga("sl_soliti", tabelle).each do |s|
      next unless liste.key?(s["gruppo_id"].to_i)

      chiave = "solito:#{remoto}:#{liste[s["gruppo_id"].to_i]}:#{s["nome"]}"
      nuovi = s["usi"].to_i - fatti.fetch(chiave, 0)
      next if nuovi <= 0

      id_cat, = categoria.call(s["categoria_id"], s["categoria_nome"])
      p[:soliti] << { chiave: chiave, topic_id: liste[s["gruppo_id"].to_i], nome: s["nome"].to_s, usi: s["usi"].to_i, nuovi: nuovi,
                      categoria_id: id_cat, creato_da: autore.call(s["creato_da"]), comprato_da: autore.call(s["comprato_da"]),
                      quando: s["aggiornato_il"].to_s[0, 19] }
    end

    riga("sl_modelli", tabelle).each do |m|
      next unless liste.key?(m["gruppo_id"].to_i)

      chiave = "modello:#{remoto}:#{m["id"]}"
      next if fatti.key?(chiave)

      voci = JSON.parse(m["articoli"].to_s) rescue nil
      next p[:avvisi] << "Il modello «#{m["nome"]}» non è leggibile: saltato." unless voci.is_a?(Array)

      p[:modelli] << { chiave: chiave, topic_id: liste[m["gruppo_id"].to_i], nome: m["nome"].to_s, voci: voci, creato_da: gruppo["creato_da"] }
    end

    # Eccezioni: chi sta su Altervista ma non ha Telegram (nessun abbinamento) o non è nel gruppo Telegram.
    # Per loro il gruppo resta ANCHE su Altervista (da quel momento le due liste sono separate); con zero eccezioni
    # il gruppo di Altervista non serve più e si può cancellare.
    iscritti = DB.execute("SELECT user_id FROM memberships WHERE gruppo_id = ?", [locale]).map { |r| r["user_id"] }
    nome_di = ->(id) { nomi_remoti[id.to_i] || "utente #{id}" }
    membri = riga("sl_membri", tabelle).select { |m| m["gruppo_id"].to_i == remoto }.map { |m| m["utente_id"].to_i }
    p[:solo_altervista] = membri.reject { |id| utenti.key?(id) }.map(&nome_di)
    p[:fuori_dal_gruppo] = membri.select { |id| utenti.key?(id) && !iscritti.include?(utenti[id]) }.map(&nome_di)
    p[:completo] = p[:solo_altervista].empty? && p[:fuori_dal_gruppo].empty?
    p[:avvisi] << "Senza Telegram: #{p[:solo_altervista].join(", ")}. Il gruppo resta anche su Altervista per loro." unless p[:solo_altervista].empty?
    p[:avvisi] << "Su Altervista ma non nel gruppo Telegram: #{p[:fuori_dal_gruppo].join(", ")}. Il gruppo resta anche su Altervista per loro." unless p[:fuori_dal_gruppo].empty?
    p[:avvisi] << "#{foto} foto non si possono riportare (restano su Altervista)." if foto.positive?
    p[:avvisi] << "#{link} articoli erano link ancora da leggere: restano con l'indirizzo, senza il segno 🔗." if link.positive?
    sconosciuti.each { |nome, n| p[:avvisi] << "#{n} voci di #{nome}, non abbinato a Telegram: attribuite al creatore del gruppo." }
    senza = p[:articoli].count { |a| a[:categoria_id].nil? && a[:nome].include?(" & ") }
    p[:avvisi] << "#{senza} articoli con una categoria che sull'A51 non c'è: diventano «nome & categoria»." if senza.positive?
    p
  end

  # Scrive il piano in una sola transazione. scollega: toglie anche il gruppo dal ponte (da quel momento è locale).
  def applica(piano, scollega: false)
    raise Ponte::Errore.new("Il piano ha dei blocchi: #{piano[:blocchi].join(" ")}", 400) unless piano[:blocchi].empty?

    locale = piano[:locale]
    esito = { articoli: 0, soliti: 0, modelli: 0, scollegato: false }
    DB.transaction do
      piano[:articoli].each do |a|
        DB.execute("INSERT INTO items (gruppo_id, topic_id, creato_da, nome, gtin, link_url, categoria_id, comprato, deleted, disponibile, creato_il)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, COALESCE(NULLIF(?, ''), CURRENT_TIMESTAMP))",
                   [locale, a[:topic_id], a[:creato_da], a[:nome], a[:gtin], a[:link_url], a[:categoria_id], a[:comprato], a[:deleted], a[:disponibile], a[:creato_il]])
        id = DB.last_insert_row_id
        DB.execute("INSERT INTO oggi (item_id, impostato_da) VALUES (?, ?)", [id, a[:creato_da]]) if a[:oggi] && a[:deleted].zero?
        DB.execute("INSERT INTO ponte_importati (chiave, valore) VALUES (?, ?)", [a[:chiave], id])
        esito[:articoli] += 1
      end
      piano[:soliti].each do |s|
        DB.execute("INSERT INTO storico_articoli (gruppo_id, topic_id, nome, link_url, conteggio, creato_da, comprato_da, last_categoria_id, ultima_aggiunta, updated_at)
                    VALUES (?, ?, ?, '', ?, ?, ?, ?, COALESCE(NULLIF(?, ''), CURRENT_TIMESTAMP), COALESCE(NULLIF(?, ''), CURRENT_TIMESTAMP))
                    ON CONFLICT(nome, gruppo_id, topic_id) DO UPDATE SET conteggio = conteggio + excluded.conteggio,
                      last_categoria_id = COALESCE(excluded.last_categoria_id, last_categoria_id),
                      ultima_aggiunta = MAX(COALESCE(ultima_aggiunta, ''), excluded.ultima_aggiunta), updated_at = excluded.updated_at",
                   [locale, s[:topic_id], s[:nome], s[:nuovi], s[:creato_da], s[:comprato_da], s[:categoria_id], s[:quando], s[:quando]])
        DB.execute("INSERT OR REPLACE INTO ponte_importati (chiave, valore) VALUES (?, ?)", [s[:chiave], s[:usi]])
        esito[:soliti] += 1
      end
      piano[:modelli].each do |m|
        DB.execute("INSERT OR IGNORE INTO liste_modello (gruppo_id, topic_id, nome, items_raw, creato_da) VALUES (?, ?, ?, ?, ?)",
                   [locale, m[:topic_id], m[:nome], JSON.generate(m[:voci]), m[:creato_da]])
        DB.execute("INSERT OR REPLACE INTO ponte_importati (chiave, valore) VALUES (?, 1)", [m[:chiave]])
        esito[:modelli] += 1
      end
      if scollega
        DB.execute("DELETE FROM ponte_gruppi WHERE gruppo_id = ?", [locale])
        esito[:scollegato] = true
      end
    end
    esito
  end

  # Copia di sicurezza coerente del database prima di scrivere; ritorna il percorso.
  def copia_di_sicurezza(percorso = nil)
    unless percorso
      base = "#{DB_PATH}.prima-riporto-#{Time.now.strftime("%Y%m%d-%H%M%S")}"
      percorso = base
      numero = 1
      percorso = "#{base}-#{numero += 1}" while File.exist?(percorso)
    end
    raise "la copia #{percorso} esiste già" if File.exist?(percorso)

    DB.execute("VACUUM INTO ?", [percorso])
    percorso
  end

  def descrivi(p)
    righe = ["Gruppo A51 #{p[:locale]} «#{p[:nome]}» <- Altervista #{p[:remoto]}",
             "  liste: #{p[:liste].size} (#{p[:liste].values.map { |t| t.zero? ? "principale" : "topic #{t}" }.join(", ")})",
             "  articoli da riportare: #{p[:articoli].size} (presi #{p[:articoli].count { |a| !a[:comprato].empty? }}, cancellati #{p[:articoli].count { |a| a[:deleted] == 1 }})",
             "  voci di storico (soliti): #{p[:soliti].size}   modelli: #{p[:modelli].size}"]
    righe += p[:avvisi].map { |a| "  ⚠️  #{a}" }
    righe += p[:blocchi].map { |b| "  ⛔ #{b}" }
    righe << (p[:completo] ? "  Tutti i membri di Altervista sono nel gruppo Telegram: dopo il riporto il gruppo su Altervista si può cancellare (--elimina-remoto)." :
                             "  Ci sono eccezioni: il gruppo su Altervista NON si cancella; le liste restano separate e le gestisce il creatore.")
    righe.join("\n")
  end

  # Testo per il creatore del bot: cosa resta da gestire dopo il riporto.
  def rapporto(p)
    return "✅ «#{p[:nome]}» è tornato sull'A51 con tutti i suoi membri." if p[:completo]

    ["⚠️ «#{p[:nome]}» è tornato sull'A51, ma resta anche su Altervista.",
     (p[:solo_altervista].empty? ? nil : "Senza Telegram: #{p[:solo_altervista].join(", ")}."),
     (p[:fuori_dal_gruppo].empty? ? nil : "Non nel gruppo Telegram: #{p[:fuori_dal_gruppo].join(", ")}."),
     "Da ora le due liste sono separate: decidi tu come gestirli."].compact.join("\n")
  end

  # Messaggio privato al creatore (solo su richiesta: --notifica). Ritorna true se Telegram l'ha accettato.
  def avvisa_creatore(testo)
    token = DataManager.token_telegram_attivo
    creatore = Whitelist.get_creator_id
    return false unless token && creatore

    Net::HTTP.post_form(URI("https://api.telegram.org/bot#{token}/sendMessage"), "chat_id" => creatore.to_s, "text" => testo).is_a?(Net::HTTPSuccess)
  rescue StandardError => e
    warn "Avviso non inviato (#{e.class})"
    false
  end
end

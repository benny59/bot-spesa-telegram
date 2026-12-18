# frozen_string_literal: true

# Gestisce i gruppi "esterni" (che vivono su Altervista). Si lancia dalla cartella del bot, dopo
# "ruby scripts/altervista.rb collega" (serve il collegamento del gestore).
#
#   ruby scripts/ponte.rb stato                        gruppi e utenti dei due server, con gli id
#   ruby scripts/ponte.rb abbina <id_telegram> <id_altervista|nuovo> <gruppo_altervista>
#   ruby scripts/ponte.rb collega <gruppo_a51> <gruppo_altervista>    da quel momento il gruppo vive là
#   ruby scripts/ponte.rb scollega <gruppo_a51>                       torna locale
#   ruby scripts/ponte.rb riporta <gruppo_a51> [--esegui] [--scollega] [--elimina-remoto] [--notifica]
#                                                     percorso inverso: porta sull'A51 articoli, storico e modelli del gruppo
#                                                     (senza --esegui è solo una prova a secco; --scollega lo rende locale).
#                                                     Se tutti i membri di Altervista sono nel gruppo Telegram, --elimina-remoto
#                                                     cancella il gruppo su Altervista; altrimenti il gruppo resta anche là per gli
#                                                     utenti senza Telegram (le eccezioni sono segnalate; --notifica le manda al creatore).
require_relative "../models/ponte"
require_relative "../models/ponte_riporto"

module PonteComandi
  module_function

  def gestore
    token = DB.get_first_value("SELECT value FROM config WHERE key = 'altervista_token'")
    abort "Manca il collegamento: ruby scripts/altervista.rb collega '<link>'" unless token && Ponte.base_url

    AltervistaClient.new(Ponte.base_url, token)
  end

  def stato(client = gestore)
    remoto = client.azione("gestione")
    puts "Gruppi A51:"
    DB.execute("SELECT g.id, g.nome, p.remoto_id FROM gruppi g LEFT JOIN ponte_gruppi p ON p.gruppo_id = g.id ORDER BY g.nome")
      .each { |g| puts "  #{g["id"]}  #{g["nome"]}#{" -> esterno (#{g["remoto_id"]})" if g["remoto_id"]}" }
    puts "Utenti Telegram:"
    DB.execute("SELECT u.user_id, u.first_name, p.remoto_id, p.token FROM user_names u JOIN whitelist w USING (user_id)
                LEFT JOIN ponte_utenti p USING (user_id) ORDER BY u.first_name")
      .each { |u| puts "  #{u["user_id"]}  #{u["first_name"]}#{" -> abbinato (#{u["remoto_id"]})" if u["token"]}" }
    puts "Gruppi Altervista:"
    remoto["gruppi"].each { |g| puts "  #{g["id"]}  #{g["nome"]} (membri: #{g["membri"].map { |m| m["id"] }.join(", ")})" }
    puts "Utenti Altervista:"
    remoto["utenti"].each { |u| puts "  #{u["id"]}  #{u["nome"]}" }
  end

  # Crea per l'utente Telegram un "dispositivo" sull'A51: così autore e pausa li applica Altervista.
  def abbina(user_id, chi, gruppo, client = gestore)
    nome = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id])
    abort "utente Telegram #{user_id} sconosciuto" unless nome
    remoto = client.azione("gestione")
    abort "gruppo Altervista #{gruppo} inesistente" unless remoto["gruppi"].any? { |g| g["id"] == gruppo }

    nuovi = AltervistaClient.new(Ponte.base_url)
    if chi == "nuovo"
      abort "su Altervista esiste già #{nome}: indica il suo id" if remoto["utenti"].any? { |u| u["nome"].casecmp?(nome) }
      token = nuovi.accetta_invito(client.azione("invito_crea", gruppo: gruppo)["codice"], nome)
      id = client.azione("gestione")["utenti"].map { |u| u["id"] }.max
    else
      id = chi.to_i
      abort "utente Altervista #{chi} inesistente" unless remoto["utenti"].any? { |u| u["id"] == id }
      token = nuovi.accetta_invito(client.azione("utente_dispositivo", utente: id)["codice"])
      client.azione("membro_aggiungi", gruppo: gruppo, utente: id)
    end
    DB.execute("INSERT OR REPLACE INTO ponte_utenti (user_id, remoto_id, token) VALUES (?, ?, ?)", [user_id, id, token])
    puts "#{nome} abbinato all'utente Altervista #{id}."
  end

  def collega(locale, remoto, client = gestore)
    nome = DB.get_first_value("SELECT nome FROM gruppi WHERE id = ?", [locale])
    abort "gruppo A51 #{locale} inesistente" unless nome
    abort "gruppo Altervista #{remoto} inesistente" unless client.azione("gestione")["gruppi"].any? { |g| g["id"] == remoto }

    articoli = DB.get_first_value("SELECT COUNT(*) FROM items WHERE gruppo_id = ?", [locale])
    abort "#{nome} ha #{articoli} articoli sull'A51, che non si vedrebbero più: fai prima la scopetta." if articoli > 0

    DB.execute("INSERT OR REPLACE INTO ponte_gruppi (gruppo_id, remoto_id) VALUES (?, ?)", [locale, remoto])
    senza = DB.execute("SELECT u.first_name FROM memberships m JOIN user_names u USING (user_id)
                        WHERE m.gruppo_id = ? AND m.user_id NOT IN (SELECT user_id FROM ponte_utenti)", [locale])
    puts "#{nome} ora vive su Altervista."
    puts "Membri non ancora abbinati: #{senza.map { |r| r["first_name"] }.join(", ")}" unless senza.empty?
  end

  # Percorso inverso: dopo il sì dell'utente (--esegui) scrive, con copia di sicurezza e in una sola transazione.
  def riporta(locale, esegui: false, scollega: false, elimina_remoto: false, notifica: false, client: gestore)
    piano = PonteRiporto.piano(locale, client.esporta["tabelle"])
    puts PonteRiporto.descrivi(piano)
    abort "\n--elimina-remoto: ci sono eccezioni, il gruppo su Altervista deve restare." if elimina_remoto && !piano[:completo]
    abort "\n--elimina-remoto ha senso solo con --scollega: il gruppo deve prima tornare locale." if elimina_remoto && !scollega
    return puts("\nProva a secco: non ho scritto niente. Per eseguire aggiungi --esegui.") unless esegui

    abort "\nNon si può procedere: risolvi i punti segnati con ⛔." unless piano[:blocchi].empty?
    puts "\nCopia di sicurezza: #{PonteRiporto.copia_di_sicurezza}"
    esito = PonteRiporto.applica(piano, scollega: scollega)
    puts "Riportati: #{esito[:articoli]} articoli, #{esito[:soliti]} voci di storico, #{esito[:modelli]} modelli."
    puts(esito[:scollegato] ? "Il gruppo #{locale} ora è locale." : "Il gruppo è ancora collegato: per renderlo locale rilancia con --scollega (o usa «scollega»).")
    if elimina_remoto
      client.azione("gruppo_elimina", gruppo: piano[:remoto])
      puts "Il gruppo #{piano[:remoto]} su Altervista è stato cancellato."
    end
    puts PonteRiporto.rapporto(piano)
    puts(PonteRiporto.avvisa_creatore(PonteRiporto.rapporto(piano)) ? "Avviso inviato al creatore." : "Avviso al creatore non inviato.") if notifica
  end

  def scollega(locale)
    DB.execute("DELETE FROM ponte_gruppi WHERE gruppo_id = ?", [locale])
    puts "Il gruppo #{locale} è di nuovo locale."
  end

  def esegui(argomenti)
    case argomenti
    in ["stato"] then stato
    in ["abbina", utente, chi, gruppo] then abbina(Integer(utente), chi, Integer(gruppo))
    in ["collega", locale, remoto] then collega(Integer(locale), Integer(remoto))
    in ["scollega", locale] then scollega(Integer(locale))
    in ["riporta", locale, *opzioni] if (opzioni - %w[--esegui --scollega --elimina-remoto --notifica]).empty?
      riporta(Integer(locale), esegui: opzioni.include?("--esegui"), scollega: opzioni.include?("--scollega"),
                               elimina_remoto: opzioni.include?("--elimina-remoto"), notifica: opzioni.include?("--notifica"))
    else abort File.read(__FILE__)[/^# Gestisce.*?(?=^require)/m].gsub(/^# ?/, "")
    end
  rescue AltervistaClient::Errore => e
    abort "Altervista: #{e.message}"
  rescue Ponte::Errore => e
    abort e.message
  end
end

PonteComandi.esegui(ARGV) if $PROGRAM_NAME == __FILE__

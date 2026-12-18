# frozen_string_literal: true

# Token personali dell'API: emissione, risoluzione, coerenza di user_id, migrazione dal token unico.
require "json"
require "rack/mock"
require "tmpdir"

ENV.delete("SPESA_DB")

Dir.mktmpdir("api-token-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    def verifica(nome, condizione) = condizione || raise("FALLITO: #{nome}")

    DB.execute("INSERT INTO whitelist (user_id) VALUES (7), (8)")
    DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('api_token', 'unico-vecchio')")
    app = Rack::MockRequest.new(Sinatra::Application)
    chiama = lambda do |verbo, percorso, token: nil, corpo: nil|
      env = {}
      env["HTTP_AUTHORIZATION"] = "Bearer #{token}" if token
      env.merge!("CONTENT_TYPE" => "application/json", input: corpo.to_json) if corpo
      app.request(verbo, percorso, env)
    end

    # Modello
    t = ApiToken.emetti(7, "Pixel di Anna")
    verifica("prefisso", t.start_with?("spt_"))
    verifica("nel DB solo l'impronta", DB.get_first_value("SELECT COUNT(*) FROM api_tokens WHERE impronta = ?", [t]) == 0 &&
                                        DB.get_first_value("SELECT COUNT(*) FROM api_tokens WHERE impronta = ?", [ApiToken.impronta(t)]) == 1)
    verifica("risolve", ApiToken.risolvi(t)["user_id"] == 7)
    verifica("token inventato", ApiToken.risolvi("spt_#{'0' * 48}").nil? && ApiToken.risolvi("unico-vecchio").nil? && ApiToken.risolvi(nil).nil?)
    verifica("ultimo uso registrato", !DB.get_first_value("SELECT ultimo_uso FROM api_tokens").nil?)

    # Filtro: senza token / token sbagliato
    verifica("senza token 401", chiama.call("GET", "/ping?user_id=7").status == 401)
    verifica("token sbagliato 401", chiama.call("GET", "/ping?user_id=7", token: "spt_sbagliato").status == 401)
    # Personale: il proprio user_id passa, quello altrui no (query e JSON)
    verifica("proprio user_id", chiama.call("GET", "/ping?user_id=7", token: t).status == 200)
    verifica("user_id altrui in query", chiama.call("GET", "/ping?user_id=8", token: t).status == 403)
    verifica("user_id altrui nel JSON", chiama.call("POST", "/token/personale", token: t, corpo: { user_id: 8 }).status == 403)
    verifica("user_id assente non è un conflitto", chiama.call("GET", "/ping", token: t).status != 403)
    # Compatibilità: il token unico funziona come prima, per qualunque user_id
    verifica("token unico ancora valido", chiama.call("GET", "/ping?user_id=8", token: "unico-vecchio").status == 200)

    # Migrazione
    r = chiama.call("POST", "/token/personale", token: "unico-vecchio", corpo: { user_id: 7, dispositivo: "PWA" })
    verifica("migrazione 200", r.status == 200)
    nuovo = JSON.parse(r.body)["api_token"]
    verifica("migrazione personale", ApiToken.risolvi(nuovo)["user_id"] == 7)
    verifica("un personale non conia altri token", chiama.call("POST", "/token/personale", token: nuovo, corpo: { user_id: 7 }).status == 409)
    verifica("utente non in whitelist", chiama.call("POST", "/token/personale", token: "unico-vecchio", corpo: { user_id: 99 }).status == 403)
    verifica("senza user_id", chiama.call("POST", "/token/personale", token: "unico-vecchio", corpo: {}).status == 400)
    verifica("senza auth 401", chiama.call("POST", "/token/personale", corpo: { user_id: 7 }).status == 401)

    # /collega emette un token personale, non quello unico
    DB.execute("INSERT INTO link_pins (pin, user_id, first_name) VALUES ('123456', 8, 'Bruno')")
    r = chiama.call("POST", "/collega", corpo: { pin: "123456" })
    dati = JSON.parse(r.body)
    verifica("collega personale", r.status == 200 && dati["api_token"] != "unico-vecchio" && ApiToken.risolvi(dati["api_token"])["user_id"] == 8)

    # Registro degli accessi
    def accessi(tipo) = DB.execute("SELECT * FROM api_accessi WHERE tipo = ?", [tipo])
    chiama.call("GET", "/ping?user_id=7", token: "unico-vecchio")
    chiama.call("GET", "/ping?user_id=7", token: "unico-vecchio")
    # le chiamate col token unico fatte prima (utenti 8, 7, 99 e senza user_id) sono già nel registro
    verifica("token unico registrato per utente dichiarato", accessi("unico").map { |r| r["user_id"] }.sort == [0, 7, 8, 99])
    verifica("entro 60 s non riscrive: conteggio fermo a 1", accessi("unico").all? { |r| r["conteggio"] == 1 })
    chiama.call("GET", "/ping", token: "sbagliato")
    verifica("rifiutato registrato", accessi("rifiutato").size == 1)
    verifica("token personale non entra nel registro", begin
      antes = DB.get_first_value("SELECT COUNT(*) FROM api_accessi")
      chiama.call("GET", "/ping?user_id=7", token: nuovo)
      DB.get_first_value("SELECT COUNT(*) FROM api_accessi") == antes
    end)
    DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('token', 'token-del-bot')")
    chiama.call("GET", "/ping?user_id=7", token: "token-del-bot")
    verifica("token del bot distinto", accessi("bot").size == 1)
    DB.execute("DELETE FROM config WHERE key = 'token'")
    (ApiToken::MAX_RIFIUTATI + 20).times { |i| ApiToken.registra_accesso("rifiutato", 0, "198.51.100.#{i}", "198.51.100.#{i}") }
    verifica("rifiutati potati", accessi("rifiutato").size <= ApiToken::MAX_RIFIUTATI)

    # Revoca e rimozione dalla whitelist
    id = DB.get_first_value("SELECT id FROM api_tokens WHERE impronta = ?", [ApiToken.impronta(t)])
    verifica("non revoca token altrui", !ApiToken.revoca(id, 8) && ApiToken.risolvi(t))
    verifica("revoca", ApiToken.revoca(id, 7) && ApiToken.risolvi(t).nil? && chiama.call("GET", "/ping?user_id=7", token: t).status == 401)
    DB.execute("DELETE FROM whitelist WHERE user_id = 8")
    verifica("utente rimosso: token morto", ApiToken.risolvi(dati["api_token"]).nil?)

    # Cronoscopetta: solo da loopback, senza token; da fuori mai (nemmeno col token condiviso o X-Forwarded-For)
    DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('api_token', 'unico-vecchio')")
    cron = lambda do |ip, token: nil, inoltrato: nil|
      env = { "REMOTE_ADDR" => ip }
      env["HTTP_AUTHORIZATION"] = "Bearer #{token}" if token
      env["HTTP_X_FORWARDED_FOR"] = inoltrato if inoltrato
      app.request("POST", "/cron/cronoscopetta", env)
    end
    verifica("cron da loopback senza token", cron.call("127.0.0.1").status == 200)
    verifica("cron da loopback IPv6", cron.call("::1").status == 200)
    verifica("cron da rete senza token", cron.call("192.168.8.2").status == 401)
    verifica("cron da rete col token condiviso", cron.call("192.168.8.2", token: "unico-vecchio").status == 401)
    verifica("cron da rete con X-Forwarded-For finto", cron.call("203.0.113.9", inoltrato: "127.0.0.1").status == 401)
    verifica("loopback non apre le altre rotte", app.request("GET", "/ping", "REMOTE_ADDR" => "127.0.0.1").status == 401)

    # Auth spenta (nessun token configurato): come prima
    DB.execute("DELETE FROM config WHERE key IN ('api_token','token','token_dev')")
    verifica("auth spenta", chiama.call("GET", "/ping?user_id=7").status == 200)
    verifica("auth spenta: collega senza token", begin
      DB.execute("INSERT INTO whitelist (user_id) VALUES (9)")
      DB.execute("INSERT INTO link_pins (pin, user_id, first_name) VALUES ('654321', 9, 'C')")
      JSON.parse(chiama.call("POST", "/collega", corpo: { pin: "654321" }).body)["api_token"].nil?
    end)
    puts "api_token_test: ok"
  end
end

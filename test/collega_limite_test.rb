# frozen_string_literal: true

require "json"
require "rack/mock"
require "tmpdir"

ENV.delete("SPESA_DB")

Dir.mktmpdir("collega-limite-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    ora = 1000.0
    limite = CollegaLimite.new(orologio: -> { ora })
    5.times { raise "bloccato troppo presto" unless limite.prova("a").first }
    raise "sesto tentativo ammesso" unless limite.prova("a") == [nil, 600]
    raise "altro indirizzo bloccato" unless limite.prova("b").first
    ora += 601
    raise "blocco non scaduto" unless limite.prova("a").first

    limite.azzera
    20.times { limite.riuscito(limite.prova("a").first) }
    raise "i PIN giusti contano" unless limite.prova("a").first

    limite.azzera
    30.times { |i| raise "totale bloccato troppo presto" unless limite.prova("ip#{i}").first }
    raise "limite totale non applicato" if limite.prova("nuovo").first

    app = Rack::MockRequest.new(Sinatra::Application)
    collega = lambda do |pin, ip, inoltrato = nil|
      env = { "CONTENT_TYPE" => "application/json", "REMOTE_ADDR" => ip, input: { pin: pin }.to_json }
      env["HTTP_X_FORWARDED_FOR"] = inoltrato if inoltrato
      app.post("/collega", env)
    end
    DB.execute("INSERT INTO link_pins (pin, user_id, first_name) VALUES ('123456', 7, 'Prova')")

    5.times do |i|
      stato = collega.call("000000", "203.0.113.1", "198.51.100.#{i}").status
      raise "PIN errato: atteso 404, non #{stato}" unless stato == 404
    end
    bloccato = collega.call("123456", "203.0.113.1", "198.51.100.99")
    raise "atteso 429, non #{bloccato.status}" unless bloccato.status == 429
    raise "manca Retry-After" unless bloccato["Retry-After"].to_i.positive?
    raise "messaggio mancante" unless JSON.parse(bloccato.body)["error"].start_with?("Troppi tentativi")

    buono = collega.call("123456", "203.0.113.2")
    raise "PIN giusto rifiutato: #{buono.status}" unless buono.status == 200 && JSON.parse(buono.body)["user_id"] == 7

    puts "collega_limite_test: ok"
  end
end

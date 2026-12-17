# frozen_string_literal: true

require "json"
require "stringio"
require File.expand_path("../models/telegram_ascolto", __dir__)

def risposta(stato, corpo)
  env = Struct.new(:url).new("https://api.telegram.org/botX/getUpdates")
  Struct.new(:body, :status, :env).new(corpo.to_json, stato, env)
end

def errore_telegram(codice, extra = {})
  Telegram::Bot::Exceptions::ResponseError.new(response: risposta(codice, { ok: false, error_code: codice, description: "x" }.merge(extra)))
end

# Client finto: ogni giro prende il comportamento successivo dalla coda (una eccezione o :ok)
class ClienteFinto
  attr_reader :options
  def initialize(opzioni) = @options = { offset: 0 }.merge(opzioni)
end

def prova(esiti)
  giri = []
  Telegram::Bot::Client.define_singleton_method(:run) do |_token, opzioni = {}, &blocco|
    client = ClienteFinto.new(opzioni)
    giri << opzioni.dup
    esito = esiti.shift
    client.options[:offset] = esito[:letto] if esito[:letto]
    blocco.call(client)
    raise esito[:errore] if esito[:errore]
  end
  pause = []
  log = []
  tempo = 0.0
  yield_count = 0
  TelegramAscolto.esegui("tok", log: ->(t) { log << t }, pausa: ->(s) { pause << s; tempo += s },
                         orologio: -> { tempo }) { |_bot| yield_count += 1 }
  [giri, pause, log, yield_count]
end

# 1. Errore SSL, poi 502, poi 429 che chiede 30 s, poi va: attese 5, 10, 30; riparte dall'ultimo aggiornamento
giri, pause, log, avvii = prova([
  { errore: Faraday::SSLError.new("self-signed certificate"), letto: 11 },
  { errore: errore_telegram(502) },
  { errore: errore_telegram(429, parameters: { retry_after: 30 }) },
  {}
])
raise "attese #{pause}" unless pause == [5, 10, 30]
raise "offset #{giri}" unless giri == [{}, { offset: 11 }, { offset: 11 }, { offset: 11 }]
raise "avvii #{avvii}" unless avvii == 4
raise "log vuoto" unless log.size == 3 && log.first.include?("Faraday::SSLError")

# 2. Un errore che non è temporaneo (token errato, 401) non si ritenta
begin
  prova([{ errore: errore_telegram(401) }])
  raise "401 ritentato"
rescue Telegram::Bot::Exceptions::ResponseError
  nil
end

# 3. Un bug del codice non si maschera
begin
  prova([{ errore: NoMethodError.new("bug") }])
  raise "bug ritentato"
rescue NoMethodError
  nil
end

# 4. L'attesa si ferma a 60 s
_, pause, = prova(Array.new(7) { { errore: Errno::ECONNRESET.new } } + [{}])
raise "tetto #{pause}" unless pause == [5, 10, 20, 40, 60, 60, 60]

# 5. Dopo un lungo funzionamento l'attesa riparte da 5 s
tempo_finto = 0.0
Telegram::Bot::Client.define_singleton_method(:run) do |_t, _o = {}, &b|
  b.call(ClienteFinto.new({}))
  tempo_finto += 300
  raise Faraday::ConnectionFailed, "giù" if (@n = (@n || 0) + 1) < 3
end
pause = []
TelegramAscolto.esegui("tok", log: ->(_) {}, pausa: ->(s) { pause << s }, orologio: -> { tempo_finto }) { |_| }
raise "attese dopo funzionamento lungo #{pause}" unless pause == [5, 5]

puts "telegram_ascolto_test: ok"

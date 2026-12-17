# frozen_string_literal: true

require "telegram/bot"
require "faraday"
require "openssl"
require "timeout"

# Ascolto di Telegram che sopravvive ai guasti di rete. Senza, un errore SSL durante il cambio di IP
# di casa, un 429 o un 502 di Telegram fermavano il processo, e tornava solo al controllo successivo.
# Riprova con attesa crescente (5 s, 10, 20... fino a 60) e riparte dall'ultimo aggiornamento letto,
# così non rielabora messaggi già gestiti. Gli altri errori (bug, token errato) fermano il processo come prima.
module TelegramAscolto
  RETE = [Faraday::Error, OpenSSL::SSL::SSLError, SocketError, SystemCallError, IOError, Timeout::Error].freeze
  ATTESA_MIN = 5
  ATTESA_MAX = 60
  STABILE = 120 # secondi di funzionamento dopo i quali l'attesa torna al minimo

  module_function

  # Esegue il blocco con il client di Telegram, rilanciandolo dopo gli errori temporanei.
  def esegui(token, log: ->(testo) { puts testo }, pausa: ->(secondi) { sleep(secondi) },
             orologio: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    offset = nil
    attesa = ATTESA_MIN
    loop do
      client = nil
      inizio = orologio.call
      begin
        Telegram::Bot::Client.run(token, offset ? { offset: offset } : {}) do |bot|
          client = bot
          yield bot
        end
        return
      rescue Telegram::Bot::Exceptions::ResponseError, *RETE => e
        raise if e.is_a?(Telegram::Bot::Exceptions::ResponseError) && !temporaneo?(e)

        letto = client&.options&.dig(:offset).to_i
        offset = letto if letto.positive?
        attesa = ATTESA_MIN if orologio.call - inizio > STABILE
        secondi = [attesa, richiesta_da_telegram(e)].max
        log.call("⚠️ [RETE] #{e.class}: #{e.message.to_s[0, 200]} - riprovo tra #{secondi}s")
        pausa.call(secondi)
        attesa = [attesa * 2, ATTESA_MAX].min
      end
    end
  end

  # 429 (troppe richieste) e 5xx (guasto di Telegram) passano da soli; 401, 400, 409... no.
  def temporaneo?(errore)
    codice = errore.error_code.to_i
    codice == 429 || codice >= 500
  end

  # Secondi di attesa che Telegram chiede con un 429 (0 se non li indica).
  def richiesta_da_telegram(errore)
    return 0 unless errore.is_a?(Telegram::Bot::Exceptions::ResponseError)

    errore.data.dig("parameters", "retry_after").to_i
  rescue StandardError
    0
  end
end

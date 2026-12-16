# frozen_string_literal: true

# Limite ai PIN sbagliati su POST /collega, che non richiede token: il PIN ha solo 6 cifre.
# Conta per indirizzo e in totale (contro chi prova da tanti indirizzi). Vive in memoria: un riavvio lo azzera.
class CollegaLimite
  FINESTRA = 600 # secondi, quanto vale un PIN
  PER_INDIRIZZO = 5
  IN_TOTALE = 30

  def initialize(orologio: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
    @orologio = orologio
    @tentativi = []
    @mutex = Mutex.new
  end

  # Prenota un tentativo (subito, così richieste contemporanee non superano il limite).
  # Ritorna [tentativo, nil] se ammesso, [nil, secondi_di_attesa] se bloccato.
  def prova(indirizzo)
    @mutex.synchronize do
      ora = @orologio.call
      @tentativi.reject! { |t| t[:ora] <= ora - FINESTRA }
      suoi = @tentativi.select { |t| t[:indirizzo] == indirizzo }
      pieni = []
      pieni << suoi.first if suoi.size >= PER_INDIRIZZO
      pieni << @tentativi.first if @tentativi.size >= IN_TOTALE
      next [nil, pieni.map { |t| (t[:ora] + FINESTRA - ora).ceil }.max] unless pieni.empty?

      tentativo = { indirizzo: indirizzo, ora: ora }
      @tentativi << tentativo
      [tentativo, nil]
    end
  end

  # Un PIN giusto non conta.
  def riuscito(tentativo)
    @mutex.synchronize { @tentativi.reject! { |t| t.equal?(tentativo) } }
  end

  def azzera
    @mutex.synchronize { @tentativi.clear }
  end
end

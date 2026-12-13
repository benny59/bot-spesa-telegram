# frozen_string_literal: true

# Non usa db.rb: lavora su un database temporaneo e su un server rsync locale al posto del NAS (serve rsync).
require "tmpdir"
require "socket"

cartella = Dir.mktmpdir("altervista_test")
ENV["SPESA_DB"] = File.join(cartella, "spesa.db")
at_exit { FileUtils.rm_rf(cartella) }

require_relative "../scripts/altervista"

def verifica(nome, condizione)
  raise "FALLITO: #{nome}" unless condizione
end

# --- rotazione ---
nomi = (1..40).map { |g| format("a51_202610%02d_0340.tar.gz", g) if g <= 31 }.compact
nomi += (1..20).map { |g| format("a51_202611%02d_0340.tar.gz", g) }
via = BackupNas.da_cancellare(nomi + ["appunti.txt"])
restano = nomi - via
verifica("restano le ultime 14", nomi.sort.last(14).all? { |n| restano.include?(n) })
verifica("resta la prima del mese", restano.include?("a51_20261001_0340.tar.gz"))
verifica("il resto si toglie", restano.size == 16)
verifica("i file estranei non si toccano", !via.include?("appunti.txt"))
verifica("poche copie vecchie restano", BackupNas.da_cancellare(["a51_20250101_0340.tar.gz"]).empty?)

# --- link d'invito ---
codice = "a" * 32
verifica("link letto", AltervistaClient.leggi_invito("https://x.org/spesa/app/#invito=#{codice}") == ["https://x.org/spesa/", codice])

# --- backup su un NAS finto ---
db = SQLite3::Database.new(ENV["SPESA_DB"])
db.execute("CREATE TABLE config (key TEXT PRIMARY KEY, value TEXT)")
db.execute("CREATE TABLE whitelist (user_id INTEGER, added_at TEXT)")
db.execute("INSERT INTO config VALUES ('prova', 'ciao')")
db.close
Dir.mkdir(File.join(cartella, "data"))
Dir.mkdir(File.join(cartella, "data", "carte"))
File.write(File.join(cartella, "data", "carte", "c.png"), "png")

destinazione = File.join(cartella, "nas con spazio")
Dir.mkdir(destinazione)
porta = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
{ "segreti" => "copie:prova\n", "password" => "prova\n", "sbagliata" => "no\n" }.each do |nome, testo|
  File.write(File.join(cartella, nome), testo, perm: 0o600)
end
File.write(File.join(cartella, "rsyncd.conf"), <<~CONF)
  use chroot = false
  log file = #{cartella}/rsyncd.log
  [modulo]
    path = #{destinazione}
    read only = false
    auth users = copie
    secrets file = #{cartella}/segreti
CONF
demone = spawn("rsync", "--daemon", "--no-detach", "--address=127.0.0.1", "--port=#{porta}", "--config=#{cartella}/rsyncd.conf", in: File::NULL)
at_exit { Process.kill("TERM", demone) && Process.wait(demone) }
50.times do
  TCPSocket.new("127.0.0.1", porta).close
  break
rescue Errno::ECONNREFUSED
  sleep 0.1
end

url = "rsync://copie@127.0.0.1:#{porta}/modulo/spesa/backup"
destinazione = File.join(destinazione, "spesa", "backup")
nas = BackupNas.new(url, File.join(cartella, "password"))
nas.prepara
verifica("cartelle create", Dir.exist?(destinazione))

class FintoClient
  attr_reader :impronte

  def initialize
    @impronte = []
  end

  def esporta(impronta)
    @impronte << impronta
    impronta == "abc" ? { "invariato" => true } : { "impronta" => "abc", "tabelle" => { "sl_utenti" => [] } }
  end
end

finto = FintoClient.new
verifica("primo backup riuscito", LavoriAltervista.backup(nas, finto))
archivi = Dir.glob("#{destinazione}/a51/*.tar.gz")
verifica("archivio A51 sul NAS", archivi.size == 1)
contenuto = `tar -tzf "#{archivi.first}"`
verifica("db e carte nell'archivio", contenuto.include?("spesa.db") && contenuto.include?("data/carte/c.png"))
estratto = Dir.mktmpdir(nil, cartella)
system("tar", "-xzf", archivi.first, "-C", estratto, exception: true)
copia = SQLite3::Database.new(File.join(estratto, "spesa.db"))
verifica("la copia si apre", copia.get_first_value("SELECT value FROM config WHERE key = 'prova'") == "ciao")
copia.close
json = Dir.glob("#{destinazione}/altervista/*.json.gz")
verifica("copia Altervista sul NAS", json.size == 1 && JSON.parse(Zlib::GzipReader.open(json.first, &:read))["tabelle"])
File.delete(json.first)
verifica("secondo backup riuscito", LavoriAltervista.backup(nas, finto))
verifica("dati invariati: nessun file nuovo", Dir.glob("#{destinazione}/altervista/*").empty? && finto.impronte == [nil, "abc"])

# NAS irraggiungibile: l'impronta non si aggiorna, così la copia si ripete
LavoriAltervista.salva_stato("impronta" => nil)
rotto = BackupNas.new(url, File.join(cartella, "sbagliata"))
verifica("NAS irraggiungibile segnalato", !LavoriAltervista.backup(rotto, finto))
verifica("impronta non salvata", LavoriAltervista.leggi_stato["impronta"].nil?)

# --- rotazione sul server: restano 14 copie più la prima del mese; gli altri file non si toccano ---
vecchi = (1..25).map { |g| format("a51_202501%02d_0340.tar.gz", g) }
(vecchi + ["appunti.txt"]).each { |n| File.write(File.join(destinazione, "a51", n), "x") }
File.write(File.join(cartella, "a51_20261231_0340.tar.gz"), "x")
nas.carica(File.join(cartella, "a51_20261231_0340.tar.gz"), "a51")
rimasti = Dir.children(File.join(destinazione, "a51"))
verifica("prima del mese e ultime restano", rimasti.include?("a51_20250101_0340.tar.gz") && rimasti.include?("a51_20250125_0340.tar.gz"))
verifica("le altre si tolgono", !rimasti.include?("a51_20250102_0340.tar.gz") && rimasti.include?("appunti.txt"))

# --- salute: un avviso al secondo guasto, uno al ritorno ---
avvisi = []
LavoriAltervista.define_singleton_method(:avvisa) { |t| avvisi << t; true }
giu = Object.new
def giu.gruppi = raise(AltervistaClient::Errore, "non raggiungibile")
su = Object.new
def su.gruppi = []

LavoriAltervista.salute(giu)
verifica("un guasto solo non avvisa", avvisi.empty?)
3.times { LavoriAltervista.salute(giu) }
verifica("un solo avviso", avvisi.size == 1)
LavoriAltervista.salute(su)
LavoriAltervista.salute(su)
verifica("un avviso al ritorno", avvisi.size == 2 && avvisi.last.include?("di nuovo"))

# --- link incollati su Altervista ---
class ClientLink
  attr_reader :esiti

  def initialize(articoli)
    @articoli = articoli
    @esiti = {}
  end

  def azione(nome, **p)
    return { "articoli" => @articoli } if nome == "link_attesa"

    @esiti[p.delete(:id)] = p
    { "ok" => true }
  end
end

module LettoreFinto
  def self.supports?(url) = !url.include?("sconosciuto")

  def self.preview(url)
    raise "sito giù" if url.include?("rotto")
    return { title: "Torta", ingredients: ["uova"], source_url: url } if url.include?("ricetta")

    { kind: "product", title: "Latte", gtin: "8001234567890", source_url: url, categoria: nil }
  end
end

urls = { 1 => ["prodotto", 0], 2 => ["ricetta", 0], 3 => ["sconosciuto", 0], 4 => ["rotto", 1], 5 => ["rotto", 60] }
link = ClientLink.new(urls.map { |id, (u, m)| { "id" => id, "link_url" => "https://x/#{u}", "minuti" => m } })
verifica("quattro sistemati", LavoriAltervista.link(link, lettore: LettoreFinto) == 4)
verifica("prodotto, barcode errato scartato", link.esiti[1] == { titolo: "Latte", link_url: "https://x/prodotto" })
verifica("ricetta", link.esiti[2][:ingredienti] == ["uova"])
verifica("sito sconosciuto e vecchio guasto: rinuncia", link.esiti[3] == {} && link.esiti[5] == {})
verifica("guasto recente: si riprova", !link.esiti.key?(4))
verifica("il lettore vero si carica", LavoriAltervista.lettore_dei_link.supports?("https://www.ikea.com/it/it/p/billy-libreria-bianco-00263850/"))

# --- porta chiusa: errore gestito ---
porta = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
begin
  AltervistaClient.new("http://127.0.0.1:#{porta}/spesa/", "t", attesa: 2).gruppi
  raise "FALLITO: doveva dare errore"
rescue AltervistaClient::Errore
  # atteso
end

puts "ok"

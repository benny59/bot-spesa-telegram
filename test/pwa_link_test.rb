# frozen_string_literal: true

require "tmpdir"

ENV["SPESA_DB"] = File.join(Dir.mktmpdir("pwa_link"), "spesa.db")
require_relative "../models/pwa_link"

def verifica(nome, condizione) = condizione || raise("FALLITO: #{nome}")

primo = PwaLink.crea_pin(7, "Anna")
secondo = PwaLink.crea_pin(7, "Anna")
righe = DB.execute("SELECT pin, first_name FROM link_pins WHERE user_id = 7")
verifica("un solo PIN per utente", righe.size == 1 && righe[0]["pin"] == secondo && secondo.match?(/\A\d{6}\z/) && primo.length == 6)

verifica("senza certificato né config", PwaLink.base("/non/esiste").nil?)
chiave = OpenSSL::PKey::RSA.new(2048)
cert = OpenSSL::X509::Certificate.new
cert.public_key = chiave.public_key
cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=prova")
cert.not_before = Time.now
cert.not_after = Time.now + 60
def certificato_con(chiave, nomi, dove)
  cert = OpenSSL::X509::Certificate.new
  cert.public_key = chiave.public_key
  cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=prova")
  cert.not_before = Time.now
  cert.not_after = Time.now + 60
  cert.add_extension(OpenSSL::X509::ExtensionFactory.new.create_extension("subjectAltName", nomi.map { |n| "DNS:#{n}" }.join(",")))
  cert.sign(chiave, OpenSSL::Digest.new("SHA256"))
  File.write(dove, cert.to_pem)
  dove
end
cartella = File.dirname(ENV["SPESA_DB"])
file = certificato_con(chiave, ["casa.example.org"], File.join(cartella, "c.pem"))
verifica("dal certificato", PwaLink.base(file) == "https://casa.example.org:4443/app/")
verifica("un solo nome: Tailscale", !PwaLink.pubblico?(file) && PwaLink.messaggio(PwaLink.base(file), "000123").include?("Prima accendi Tailscale"))
doppio = certificato_con(chiave, ["casa.example.org", "casapub.example.org"], File.join(cartella, "d.pem"))
verifica("due nomi: vince il pubblico", PwaLink.base(doppio) == "https://casapub.example.org:4443/app/" && PwaLink.pubblico?(doppio))
testo = PwaLink.messaggio(PwaLink.base(doppio), "000123", tailscale: !PwaLink.pubblico?(doppio))
verifica("messaggio senza Tailscale", testo.include?("casapub.example.org:4443/app/#pin=000123") && !testo.include?("Prima accendi Tailscale") && testo.include?("anche senza Tailscale"))
DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('pwa_url', 'https://altro.example/app')")
verifica("config vince", PwaLink.base(file) == "https://altro.example/app/")
verifica("config vince anche sul pubblico", PwaLink.base(doppio) == "https://altro.example/app/" && !PwaLink.pubblico?(doppio))
verifica("link nel messaggio", PwaLink.messaggio(PwaLink.base(file), "000123").include?("https://altro.example/app/#pin=000123\n"))

# /collegaapp: PWA e app Android con lo stesso codice
m = PwaLink.messaggio_collegamento("https://altro.example/app/", "654321")
verifica("collegaapp: link con il PIN", m.include?("https://altro.example/app/#pin=654321\n"))
verifica("collegaapp: codice per l'app Android", m.include?("inserisci il codice: 654321"))
verifica("collegaapp: istruzioni Android e iPhone", m.include?("Chrome") && m.include?("Aggiungi alla schermata Home"))
verifica("collegaapp: avviso Tailscale solo se serve", m.include?("Prima accendi Tailscale") && !PwaLink.messaggio_collegamento("https://x/app/", "1", tailscale: false).include?("Tailscale: senza"))
senza = PwaLink.messaggio_collegamento(nil, "654321")
verifica("collegaapp: senza indirizzo resta il codice", senza.include?("654321") && senza.include?("non è configurata") && !senza.include?("#pin="))

puts "OK"

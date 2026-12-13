# frozen_string_literal: true

require "json"
require "rack/mock"
require "tmpdir"

# POST /lista con un link di negozio senza dati prodotto (app Android): nome, link e foto li mette il server.
Dir.mktmpdir("link-aggiunta-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../api_server", __dir__)

    def fallisci(msg) = (warn "FAIL: #{msg}"; exit 1)

    corto = "https://applink.ikea.com/tY8M9r9M4w--10611279--it--it"
    scheda = "https://www.ikea.com/it/it/p/solfibbla-10611279/"
    $letture = 0
    $foto = []
    RecipeImporter.define_singleton_method(:preview) do |_url|
      $letture += 1
      { kind: "product", title: "SOLFIBBLA Copripiumino IKEA", gtin: "", image_url: "https://www.ikea.com/x.jpg", source_url: scheda }
    end
    define_method(:allega_foto_da_url) { |ids, _user, url| $foto << [ids.size, url]; !ids.empty? && !url.empty? }

    def aggiungi(**body)
      risposta = Rack::MockRequest.new(Sinatra::Application)
                                  .post("/lista", input: { gruppo_id: 0, user_id: 42 }.merge(body).to_json, "CONTENT_TYPE" => "application/json")
      fallisci("POST /lista -> #{risposta.status} #{risposta.body}") unless risposta.status == 201
      JSON.parse(risposta.body)["item_ids"].map { |id| DB.get_first_row("SELECT nome, link_url FROM items WHERE id = ?", [id]) }
    end

    # incolla: il testo è solo il link
    r = aggiungi(nome: corto)
    fallisci("incolla: #{r.inspect}") unless r.size == 1 && r[0]["nome"] == "SOLFIBBLA Copripiumino IKEA & IKEA" && r[0]["link_url"] == scheda
    fallisci("foto: #{$foto.inspect}") unless $foto.last == [1, "https://www.ikea.com/x.jpg"]

    # condividi: il nome ricevuto resta intero, virgole comprese
    r = aggiungi(nome: "Copripiumino, 240x220 cm", link_url: corto)
    fallisci("condividi: #{r.inspect}") unless r.size == 1 && r[0]["nome"] == "Copripiumino, 240x220 cm & IKEA" && r[0]["link_url"] == scheda

    r = aggiungi(nome: "#{corto} & Casa")
    fallisci("categoria scritta: #{r.inspect}") unless r[0]["nome"] == "SOLFIBBLA Copripiumino IKEA & Casa"

    r = aggiungi(nome: "2x #{corto}")
    fallisci("quantità: #{r.inspect}") unless r.size == 1 && r[0]["nome"] == "2x SOLFIBBLA Copripiumino IKEA & IKEA"

    # la PWA manda già la foto: nessuna seconda lettura
    prima = $letture
    aggiungi(nome: "Lampada", link_url: scheda, foto_url: "https://www.ikea.com/y.jpg")
    fallisci("scheda riletta") unless $letture == prima

    r = aggiungi(nome: "pane, latte https://www.tigros.it/product/x")
    fallisci("elenco di articoli: #{r.inspect}") unless r.size == 2 && $letture == prima

    puts "OK"
  end
end

require_relative "../models/recipe_importer"

url = "https://www.ikea.com/it/it/p/smasporre-piumino-4-stagioni-00621839/#content"
pulito = "https://www.ikea.com/it/it/p/smasporre-piumino-4-stagioni-00621839/"
raise "URL IKEA non riconosciuto" unless RecipeImporter.supports?(url) && RecipeImporter.shop_link?(url)
raise "combinazione non riconosciuta" unless IkeaClient.supports?("https://ikea.com/it/it/p/billy-libreria-bianco-s59289342")
["http://www.ikea.com/it/it/p/x-00621839/", "https://www.ikea.com.evil.example/it/it/p/x-00621839/",
 "https://evil.example/it/it/p/x-00621839/", "https://www.ikea.com/it/it/cat/tessili-tl001/",
 "https://www.ikea.com/it/it/p/senza-codice/"].each do |u|
  raise "accettato: #{u}" if IkeaClient.supports?(u)
end

foto = "https://www.ikea.com/it/it/images/products/smasporre__0788308_pe763565_s5.jpg"
html = <<~HTML
  <html><head>
  <script type="application/ld+json">{"@type":"BreadcrumbList"}</script>
  <script type="application/ld+json">{"@type":"Product","name":"SMÅSPORRE Piumino 4 stagioni 240x220 cm","sku":"006.218.39","image":[{"@type":"ImageObject","contentUrl":"#{foto}"}]}</script>
  </head></html>
HTML
finta = Object.new
finta.define_singleton_method(:get) do |path, _params = nil|
  raise "percorso errato: #{path}" unless path == "/it/it/p/smasporre-piumino-4-stagioni-00621839/"
  Struct.new(:success?, :body).new(true, html.b)
end
r = IkeaClient.preview(url, connection: finta)
raise "Titolo errato: #{r[:title]}" unless r[:title] == "SMÅSPORRE Piumino 4 stagioni 240x220 cm IKEA"
raise "il codice articolo non è un GTIN" unless r[:gtin] == ""
raise "Foto errata: #{r[:image_url]}" unless r[:image_url] == "#{foto}?f=s"
raise "categoria errata" unless r[:categoria] == "IKEA"
virgole = IkeaClient.normalize(html.sub("Piumino 4 stagioni 240x220 cm", "Piumino, 4,5 TOG"), url: pulito)
raise "virgole nel titolo: #{virgole[:title]}" unless virgole[:title] == "SMÅSPORRE Piumino 4.5 TOG IKEA"
raise "kind errato" unless r[:kind] == "product" && r[:source_url] == pulito

fuori = IkeaClient.normalize(html.sub(foto, "https://evil.example/x.jpg"), url: pulito)
raise "foto esterna accettata" unless fuori[:image_url].nil?

begin
  IkeaClient.normalize("<html></html>", url: pulito)
  raise "pagina senza Product accettata"
rescue IkeaClient::Error
end

[ "https://evil.example/x.jpg", "http://www.ikea.com/x.jpg" ].each do |u|
  begin
    RecipeImporter.fetch_image(u)
    raise "immagine accettata: #{u}"
  rescue EbsnShopClient::Error
  end
end

puts "OK"

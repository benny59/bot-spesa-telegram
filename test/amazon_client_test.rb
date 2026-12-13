require_relative "../models/recipe_importer"

Risposta = Struct.new(:status, :headers, :body) { def success? = status == 200 }
foto = "https://m.media-amazon.com/images/I/71p1+KYo+HL._UF1000,1000_QL80_.jpg"
html = <<~HTML
  <h1 id="title" class="x">Amazon Echo Dot (ultimo modello), altoparlante intelligente, grafite</h1>
  <img src="x.jpg" id="main-image" data-a-image-name="mainImage" data-a-hires="#{foto}" fetchpriority="high"/>
HTML
pulito = "https://www.amazon.it/dp/B0GMKJ31QC"

["https://www.amazon.it/dp/B0GMKJ31QC?ref_=abc&th=1", "https://amazon.it/Amazon-Echo-Dot/dp/B0GMKJ31QC/ref=x",
 "https://www.amazon.de/gp/product/B0GMKJ31QC", "https://amzn.eu/d/03sgvLC4"].each do |u|
  raise "non riconosciuto: #{u}" unless RecipeImporter.supports?(u) && RecipeImporter.shop_link?(u)
end
["http://www.amazon.it/dp/B0GMKJ31QC", "https://www.amazon.it.evil.example/dp/B0GMKJ31QC", "https://www.amazon.it/s?k=echo",
 "https://amzn.eu/", "https://evil.example/dp/B0GMKJ31QC"].each do |u|
  raise "accettato: #{u}" if AmazonClient.supports?(u)
end

finta = Object.new
finta.define_singleton_method(:get) do |path, &_blocco|
  case path
  when "/d/03sgvLC4" then Risposta.new(301, { "location" => "https://www.amazon.it/dp/B0GMKJ31QC?ref=cm_sw" }, "")
  when "/dp/B0GMKJ31QC" then Risposta.new(200, {}, html.b)
  else raise "percorso errato: #{path}"
  end
end
r = AmazonClient.preview("https://amzn.eu/d/03sgvLC4", connection: finta)
raise "titolo errato: #{r[:title]}" unless r[:title] == "Amazon Echo Dot (ultimo modello)"
raise "link non pulito: #{r[:source_url]}" unless r[:source_url] == pulito
raise "foto errata: #{r[:image_url]}" unless r[:image_url] == foto.sub("1000,1000", "600,600")
raise "gtin, kind o categoria" unless r[:gtin] == "" && r[:kind] == "product" && r[:categoria] == "Amazon"

corto = AmazonClient.normalize(html.sub(/Amazon Echo Dot[^<]*/, "Lego, Duplo &amp; treno 1,5 m, rosso"), url: pulito)
raise "titolo corto: #{corto[:title]}" unless corto[:title] == "Lego Duplo e treno 1.5 m Amazon"
lungo = AmazonClient.normalize(html.sub(/Amazon Echo Dot[^<]*/, "parola " * 40), url: pulito)
raise "titolo troppo lungo" if lungo[:title].length > 90
raise "foto esterna accettata" unless AmazonClient.normalize(html.sub(foto, "https://evil.example/x.jpg"), url: pulito)[:image_url].nil?

["<html>captcha</html>"].each do |pagina|
  AmazonClient.normalize(pagina, url: pulito)
  raise "pagina senza titolo accettata"
rescue AmazonClient::Error
end

fuori = Object.new
fuori.define_singleton_method(:get) { |_path, &_blocco| Risposta.new(301, { "location" => "https://evil.example/x" }, "") }
begin
  AmazonClient.preview("https://amzn.eu/d/x", connection: fuori)
  raise "reindirizzamento esterno seguito"
rescue AmazonClient::Error
end

puts "OK"

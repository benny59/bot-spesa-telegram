require "tmpdir"
require_relative "../models/recipe_importer"

foto = "https://contents.mediadecathlon.com/p2041493/k$abc/picture.jpg"
mappa = <<~XML
  <urlset>
  <url>
    <loc>https://www.decathlon.it/p/maglia-termica-sci-donna-100-bianco-greige/302806/c335m8807917</loc>
    <image:image>
      <image:loc>#{foto}</image:loc>
    </image:image>
  </url>
  </urlset>
XML
Risposta = Struct.new(:body) { def success? = true }
$scarichi = 0
finta = Object.new
finta.define_singleton_method(:get) { |_path, _params = nil| $scarichi += 1; Risposta.new(mappa) }
cartella = Dir.mktmpdir("decathlon-test")
at_exit { FileUtils.remove_entry(cartella) }

url = "https://www.decathlon.it/p/maglia-termica-sci-donna-100-bianco-greige/302806/c335m8807917"
raise "URL Decathlon non riconosciuto" unless RecipeImporter.supports?(url) && RecipeImporter.shop_link?(url)
["http://www.decathlon.it/p/x-y/1/m2", "https://www.decathlon.it.evil.example/p/x-y/1/m2",
 "https://www.decathlon.it/browse/c0-sport/c1-sci", "https://www.decathlon.it/p/senza-codice"].each do |u|
  raise "accettato: #{u}" if DecathlonClient.supports?(u)
end

r = DecathlonClient.preview("#{url}?utm_source=share#content", connection: finta, cache_dir: cartella)
raise "Titolo errato: #{r[:title]}" unless r[:title] == "Maglia termica sci donna 100 bianco greige Decathlon"
raise "link non pulito: #{r[:source_url]}" unless r[:source_url] == url
raise "campi errati: #{r.inspect}" unless r[:kind] == "product" && r[:categoria] == "Decathlon" && r[:gtin] == ""
raise "foto: #{r[:image_url]}" unless r[:image_url] == "#{foto}?format=auto&f=600x0" && RecipeImporter.shop_link?(url) && DecathlonClient.image_host?(r[:image_url])

colore = DecathlonClient.preview(url.sub("c335m", "c999m"), connection: finta, cache_dir: cartella)
raise "altro colore senza foto" unless colore[:image_url].to_s.start_with?(foto)
raise "mappa riscaricata: #{$scarichi}" unless $scarichi == 1

vecchio = DecathlonClient.preview("https://decathlon.it/p/zaino-trekking-20l/_/R-p-302806?mc=8807917&c=blu", connection: finta, cache_dir: cartella)
raise "formato con R-p: #{vecchio.inspect}" unless vecchio[:title] == "Zaino trekking 20l Decathlon" &&
  vecchio[:source_url] == "https://www.decathlon.it/p/zaino-trekking-20l/_/R-p-302806?mc=8807917"

raise "foto inventata" unless vecchio[:image_url].nil?

puts "OK"

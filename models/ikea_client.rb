require "json"
require "uri"
require_relative "ebsn_shop_client"

# Scheda prodotto di IKEA (ikea.com): pagina HTML con dati strutturati schema.org (JSON-LD "Product").
# Stessa forma di risposta degli altri negozi, così PWA e importazione non distinguono il negozio.
# Il codice articolo IKEA (es. 006.218.39) non è un GTIN/EAN: gtin resta vuoto.
class IkeaClient
  HOST = "www.ikea.com".freeze
  # "Condividi" dell'app IKEA: https://applink.ikea.com/<token>--<codice>--<paese>--<lingua>
  APPLINK = %r{\A/[^/]+?--(s?\d{8})--([a-z]{2})--([a-z]{2})/?\z}
  MAX_REDIRECTS = 3
  Error = EbsnShopClient::Error
  LD_JSON = %r{<script[^>]*type="application/ld\+json"[^>]*>(.*?)</script>}m
  # ?f=s: l'originale è 2000px, per la lista bastano 600px
  FORMATO_FOTO = "f=s".freeze
  # Categoria assegnata agli articoli con un link IKEA, se non ne viene scelta un'altra
  CATEGORIA = "IKEA".freeze

  def self.supports?(url)
    !parse(url).nil?
  end

  def self.preview(url, connection: nil)
    path = parse(url)
    raise Error, "Link negozio non supportato" unless path

    http = connection || EbsnShopClient.connection_for("https://#{HOST}")
    response = EbsnShopClient.get(http, path)
    # la scheda cercata per solo codice reindirizza a quella con lo slug: si segue solo dentro le schede IKEA
    MAX_REDIRECTS.times do
      break unless [301, 302, 307, 308].include?(response.status)

      path = parse(URI.join("https://#{HOST}", response.headers["location"].to_s).to_s)
      raise Error, "Prodotto IKEA non disponibile" unless path

      response = EbsnShopClient.get(http, path)
    end
    raise Error, "Prodotto IKEA non disponibile" unless response.success?

    normalize(response.body.to_s.dup.force_encoding(Encoding::UTF_8), url: "https://#{HOST}#{path}")
  rescue Faraday::Error => e
    raise Error, "Impossibile leggere il prodotto: #{e.message}"
  end

  def self.normalize(html, url: nil)
    product = html.scan(LD_JSON).filter_map { |(json)| JSON.parse(json) rescue nil }
                  .find { |data| data.is_a?(Hash) && data["@type"] == "Product" }
    raise Error, "Dati del prodotto non validi" unless product

    name = product["name"].to_s.strip
    raise Error, "Prodotto non trovato" if name.empty?

    {
      kind: "product",
      # senza virgole: aggiungendo l'articolo, il bot le legge come separatore tra articoli diversi
      title: "#{name.gsub(/(\d),(\d)/, '\1.\2').gsub(/\s*,\s*/, ' ')} IKEA".gsub("&", "e"),
      gtin: "",
      categoria: CATEGORIA,
      quantity: "",
      image_url: immagine(product["image"]),
      source_url: url.to_s
    }
  end

  def self.fetch_image(url, connection: nil) = EbsnShopClient.download_image(url, hosts: [HOST], connection: connection)

  def self.image_host?(url)
    URI.parse(url.to_s.strip).host.to_s.downcase == HOST
  rescue URI::InvalidURIError
    false
  end

  # La prima foto: "image" è un indirizzo, un ImageObject o un elenco di questi. Solo foto di ikea.com, in https
  def self.immagine(images)
    first = images.is_a?(Array) ? images.first : images
    url = first.is_a?(Hash) ? first["contentUrl"].to_s : first.to_s
    return nil unless url.start_with?("https://") && image_host?(url)

    url.include?("?") ? url : "#{url}?#{FORMATO_FOTO}"
  end

  # => percorso pulito della scheda oppure nil. Accetta https://[www.]ikea.com/<paese>/<lingua>/p/[<slug>-]<8 cifre>
  # (le combinazioni hanno una "s" davanti al codice) e il link corto applink. Frammento e parametri si ignorano
  def self.parse(url)
    uri = URI.parse(url.to_s.strip)
    return nil unless uri.scheme == "https"

    case uri.host.to_s.downcase.delete_prefix("www.")
    when "ikea.com"
      path = uri.path[%r{\A/[a-z]{2}/[a-z]{2}/p/(?:[^/]+-)?s?\d{8}/?\z}]
      path && "#{path.chomp('/')}/"
    when "applink.ikea.com"
      codice, paese, lingua = uri.path.match(APPLINK)&.captures
      codice && "/#{paese}/#{lingua}/p/#{codice}/"
    end
  rescue URI::InvalidURIError
    nil
  end

  private_class_method :immagine, :parse
end

require "cgi"
require "uri"
require_relative "ebsn_shop_client"

# Scheda prodotto di Amazon (amazon.it, amazon.de), anche dai link brevi del "Condividi" dell'app.
# Stessa forma di risposta degli altri negozi. Il codice ASIN non è un GTIN/EAN: gtin resta vuoto.
# Amazon può rispondere con una verifica anti-automatismi: in quel caso è un errore, come un sito irraggiungibile.
class AmazonClient
  HOSTS = %w[www.amazon.it www.amazon.de].freeze
  CORTI = %w[amzn.eu amzn.to a.co].freeze
  FOTO_HOST = "m.media-amazon.com".freeze
  # Con un browser da telefono arriva la pagina leggera
  USER_AGENT = "Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36".freeze
  SCHEDA = %r{\A(?:/[^/]+)?/(?:dp|gp/product|gp/aw/d)/([A-Z0-9]{10})(?:[/?]|\z)}
  MAX_REDIRECTS = 3
  MAX_TITOLO = 80
  Error = EbsnShopClient::Error
  CATEGORIA = "Amazon".freeze

  def self.supports?(url)
    !parse(url).nil?
  end

  def self.preview(url, connection: nil)
    indirizzo = parse(url)
    raise Error, "Link negozio non supportato" unless indirizzo

    MAX_REDIRECTS.times do
      response = leggi(indirizzo, connection)
      if [301, 302, 303, 307, 308].include?(response.status)
        # si segue solo verso Amazon: l'indirizzo arriva da fuori
        indirizzo = parse(URI.join(indirizzo, response.headers["location"].to_s).to_s)
        raise Error, "Prodotto Amazon non disponibile" unless indirizzo
      else
        raise Error, "Prodotto Amazon non disponibile" unless response.success? && !corto?(indirizzo)

        return normalize(response.body.to_s.dup.force_encoding(Encoding::UTF_8).scrub, url: indirizzo)
      end
    end
    raise Error, "Troppi reindirizzamenti"
  rescue Faraday::Error, URI::Error => e
    raise Error, "Impossibile leggere il prodotto: #{e.message}"
  end

  def self.normalize(html, url: nil)
    nome = html[%r{<(?:h1|span)[^>]*id="(?:title|productTitle)"[^>]*>([^<]+)<}, 1]
    nome = CGI.unescapeHTML(nome.to_s).gsub(/\s+/, " ").strip
    raise Error, "Amazon non ha mostrato il prodotto (verifica anti-automatismi?)" if nome.empty?

    foto = html[/<img[^>]*id="(?:main-image|landingImage)"[^>]*>/].to_s[/data-(?:a-hires|old-hires)="([^"]+)"/, 1]
    foto ||= html[/data-a-hires="(https:[^"]+)"[^>]*fetchpriority="high"/, 1]
    {
      kind: "product",
      title: titolo(nome),
      gtin: "",
      categoria: CATEGORIA,
      quantity: "",
      image_url: foto && image_host?(foto) ? foto.sub(/_UF\d+,\d+_/, "_UF600,600_") : nil,
      source_url: url.to_s
    }
  end

  # I titoli di Amazon sono lunghissimi: resta la prima parte, senza virgole (separerebbero gli articoli) né "&".
  def self.titolo(nome)
    parti = nome.split(/,\s+| [|–—-] /)
    breve = parti.shift.to_s
    breve = "#{breve} #{parti.shift}" while breve.length < 15 && parti.any?
    breve = breve[0, MAX_TITOLO + 1].sub(/\s+\S*\z/, "") if breve.length > MAX_TITOLO
    breve = breve.gsub(/(\d),(\d)/, '\1.\2').tr(",", " ").gsub("&", "e").squeeze(" ").strip
    breve.match?(/amazon/i) ? breve : "#{breve} Amazon"
  end

  def self.fetch_image(url, connection: nil) = EbsnShopClient.download_image(url, hosts: [FOTO_HOST], connection: connection)

  def self.image_host?(url)
    URI.parse(url.to_s.strip).host.to_s.downcase == FOTO_HOST
  rescue URI::InvalidURIError
    false
  end

  def self.leggi(indirizzo, connection)
    uri = URI.parse(indirizzo)
    http = connection || EbsnShopClient.connection_for("https://#{uri.host}")
    http.get(uri.path) do |request|
      request.headers["User-Agent"] = USER_AGENT
      request.headers["Accept-Language"] = uri.host.end_with?(".de") ? "de-DE,de;q=0.9" : "it-IT,it;q=0.9"
    end
  end

  # => indirizzo pulito (scheda senza parametri di tracciamento, o link breve da seguire) oppure nil
  def self.parse(url)
    uri = URI.parse(url.to_s.strip)
    return nil unless uri.scheme == "https"

    host = uri.host.to_s.downcase
    if CORTI.include?(host)
      uri.path.length > 1 ? "https://#{host}#{uri.path}" : nil
    else
      host = "www.#{host.delete_prefix('www.')}"
      asin = HOSTS.include?(host) && uri.path[SCHEDA, 1]
      asin ? "https://#{host}/dp/#{asin}" : nil
    end
  rescue URI::InvalidURIError
    nil
  end

  def self.corto?(indirizzo) = CORTI.include?(URI.parse(indirizzo).host)

  private_class_method :titolo, :leggi, :parse, :corto?
end

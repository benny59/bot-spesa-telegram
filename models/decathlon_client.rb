require "fileutils"
require "uri"
require "zlib"
require_relative "ebsn_shop_client"

# Scheda prodotto di Decathlon (decathlon.it). Il sito protegge le pagine con una verifica anti-bot (403) che il
# server non supera: la scheda non si scarica. Il nome si ricava dall'indirizzo, che lo contiene già, e la foto dalla
# mappa del sito che Decathlon pubblica per i programmi automatici (vedi robots.txt). Niente GTIN.
# Stessa forma di risposta degli altri negozi, così PWA e importazione non distinguono il negozio.
class DecathlonClient
  HOST = "www.decathlon.it".freeze
  Error = EbsnShopClient::Error
  # Categoria assegnata agli articoli con un link Decathlon, se non ne viene scelta un'altra
  CATEGORIA = "Decathlon".freeze
  FOTO_HOST = "contents.mediadecathlon.com".freeze
  FORMATO_FOTO = "format=auto&f=600x0".freeze
  # prodotti Decathlon e dei venditori terzi (/p/mp/...)
  MAPPE = { false => "/sitemap/decathlon-products-0.xml", true => "/sitemap/marketplace-products-0.xml" }.freeze
  CACHE_DIR = File.expand_path("../data/cache", __dir__)
  # la copia locale si riscarica dopo una settimana, o dopo un giorno se non contiene il prodotto cercato
  SCADENZA = 7 * 86_400
  SCADENZA_SE_MANCA = 86_400

  def self.supports?(url)
    !parse(url).nil?
  end

  def self.preview(url, connection: nil, cache_dir: CACHE_DIR)
    slug, pulito = parse(url)
    raise Error, "Link negozio non supportato" unless slug

    name = URI.decode_www_form_component(slug).scrub.tr("-_", "  ").split.join(" ")
    {
      kind: "product",
      title: "#{name.sub(/\A\p{Ll}/, &:upcase)} Decathlon".gsub(/[&,]/, " ").squeeze(" "),
      gtin: "",
      categoria: CATEGORIA,
      quantity: "",
      image_url: foto(URI.parse(pulito).path, connection: connection, cache_dir: cache_dir),
      source_url: pulito
    }
  end

  def self.fetch_image(url, connection: nil) = EbsnShopClient.download_image(url, hosts: [FOTO_HOST], connection: connection)

  def self.image_host?(url)
    URI.parse(url.to_s.strip).host.to_s.downcase == FOTO_HOST
  rescue URI::InvalidURIError
    false
  end

  # Prima foto del prodotto nella mappa del sito, oppure nil: senza foto l'articolo si aggiunge lo stesso
  def self.foto(path, connection:, cache_dir:)
    mappa = MAPPE.fetch(path.start_with?("/p/mp/"))
    file = File.join(cache_dir, "#{File.basename(mappa, '.xml')}.xml.gz")
    eta = File.exist?(file) ? Time.now - File.mtime(file) : nil
    trovata = eta && eta < SCADENZA && cerca_foto(file, path)
    if !trovata && (!eta || eta >= SCADENZA_SE_MANCA)
      scarica_mappa(mappa, file, connection)
      trovata = cerca_foto(file, path)
    end
    # se lo scarico fallisce vale anche una copia vecchia
    trovata ||= cerca_foto(file, path) if File.exist?(file)
    trovata && "#{trovata}?#{FORMATO_FOTO}"
  rescue Error, Faraday::Error, Zlib::Error, SystemCallError => e
    warn "[IMPORT] foto Decathlon non trovata: #{e.message}"
    nil
  end

  def self.scarica_mappa(mappa, file, connection)
    http = connection || EbsnShopClient.connection_for("https://#{HOST}")
    response = EbsnShopClient.get(http, mappa)
    return unless response.success? && response.body.to_s.include?("<urlset")

    FileUtils.mkdir_p(File.dirname(file))
    temporaneo = "#{file}.#{Process.pid}.#{Thread.current.object_id}"
    Zlib::GzipWriter.open(temporaneo) { |gz| gz.write(response.body) }
    File.rename(temporaneo, file)
  end

  # La mappa è grande (30 MB): si legge riga per riga. Il colore (c...) nell'indirizzo può differire: in mancanza
  # della scheda esatta vale quella dello stesso modello (stesso percorso senza l'ultimo codice)
  def self.cerca_foto(file, path)
    esatta = "<loc>https://#{HOST}#{path}</loc>"
    modello = "<loc>https://#{HOST}#{File.dirname(path)}/"
    scheda = riserva = nil
    Zlib::GzipReader.open(file) do |gz|
      gz.each_line do |riga|
        if riga.include?("<loc>https://#{HOST}/")
          scheda = riga.include?(esatta) ? :esatta : (riga.include?(modello) && :modello)
        elsif scheda && (url = riga[%r{<image:loc>(https://#{Regexp.escape(FOTO_HOST)}/[^<?]+)}, 1])
          return url if scheda == :esatta

          riserva ||= url
        end
      end
    end
    riserva
  end

  # => [slug, link pulito] oppure nil: https://[www.]decathlon.it/p/<slug>/<codici...>. Dei parametri resta solo
  # "mc" (il colore scelto); gli altri sono di tracciamento
  def self.parse(url)
    uri = URI.parse(url.to_s.strip)
    return nil unless uri.scheme == "https" && uri.host.to_s.downcase.delete_prefix("www.") == "decathlon.it"

    slug = uri.path[%r{\A/p/(?:mp/)?(?:[^/]+/)??([^/]*-[^/]*)/(?:[^/]+/)*[^/]*\d[^/]*/?\z}, 1]
    return nil unless slug

    colore = uri.query.to_s[/(?:\A|&)(mc=[\w-]+)/, 1]
    [slug, "https://#{HOST}#{uri.path}#{"?#{colore}" if colore}"]
  rescue URI::InvalidURIError
    nil
  end

  private_class_method :parse, :foto, :scarica_mappa, :cerca_foto
end

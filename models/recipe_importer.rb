require_relative "giallo_zafferano_client"
require_relative "monsieur_cuisine_client"
require_relative "ebsn_shop_client"
require_relative "conad_client"
require_relative "guacci_client"
require_relative "ikea_client"
require_relative "decathlon_client"
require_relative "amazon_client"

class RecipeImporter
  PROVIDERS = [MonsieurCuisineClient, GialloZafferanoClient, EbsnShopClient, ConadClient, GuacciClient, IkeaClient, DecathlonClient, AmazonClient].freeze
  SHOP_PROVIDERS = [EbsnShopClient, ConadClient, GuacciClient, IkeaClient, DecathlonClient, AmazonClient].freeze

  class Error < StandardError; end

  def self.supports?(url)
    PROVIDERS.any? { |provider| provider.supports?(url) }
  end

  # Link a una scheda prodotto di un negozio noto: i client lo ricevono già calcolato, senza elenchi di domini propri
  def self.shop_link?(url)
    SHOP_PROVIDERS.any? { |provider| provider.supports?(url) }
  end

  # Foto di un prodotto: scaricata solo dal negozio a cui appartiene l'URL
  def self.fetch_image(url)
    provider = SHOP_PROVIDERS.find { |candidate| candidate.image_host?(url) }
    raise EbsnShopClient::Error, "Immagine non valida" unless provider

    provider.fetch_image(url)
  end

  def self.preview(url)
    provider = PROVIDERS.find { |candidate| candidate.supports?(url) }
    raise Error, "Sito di ricette non supportato" unless provider

    provider.preview(url)
  rescue MonsieurCuisineClient::Error, GialloZafferanoClient::Error, EbsnShopClient::Error => e # Conad, Guacci, Ikea, Decathlon e Amazon usano lo stesso Error di EbsnShopClient
    raise Error, e.message
  end
end
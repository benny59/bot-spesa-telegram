# frozen_string_literal: true

# Codice a barre valido (cifra di controllo) o nil. Separato da db.rb per chi non deve toccare il database.
module Gtin
  def self.normalizza(value)
    gtin = value.to_s.gsub(/\D/, "")
    return nil unless [8, 12, 13, 14].include?(gtin.length)

    cifre = gtin.chars.map(&:to_i)
    somma = cifre[0...-1].reverse.each_with_index.sum do |cifra, index|
      cifra * (index.even? ? 3 : 1)
    end
    return nil unless ((10 - (somma % 10)) % 10) == cifre.last

    # un EAN-8 scritto in forma GTIN-13/14 (zeri davanti, come fanno certi negozi) è lo stesso prodotto
    senza_zeri = gtin.sub(/\A0+/, "")
    senza_zeri.length <= 8 ? senza_zeri.rjust(8, "0") : gtin
  end
end

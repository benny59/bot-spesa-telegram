# frozen_string_literal: true

require "tmpdir"

Dir.mktmpdir("carte-pdf-test") do |directory|
  Dir.chdir(directory) do
    require File.expand_path("../db", __dir__)
    require File.expand_path("../handlers/carte_pdf", __dir__)

    carte = [
      { nome: "EAN13", codice: "4006381333931", formato: "ean13" },
      { nome: "EAN8", codice: "96385074", formato: "ean8" },
      { nome: "Code128", codice: "1234567890", formato: "code128" },
      { nome: "Code39 lungo", codice: "ABCDEF12G34H567I", formato: "code39" },
      { nome: "ITF", codice: "12345678901231", formato: "code25interleaved" },
      { nome: "QR", codice: "FID#000000000000000000", formato: "qrcode" },
      { nome: "Code128 coricato", codice: "ABCDEFGHIJKLMNOPQRSTUV", formato: "code128" }
    ]

    simboli = carte.map { |c| CartePdf.prepara(c) }
    simboli.reject { |s| s[:matrice] }.each do |s|
      raise "#{s[:nome]}: barre troppo sottili (#{s[:x]})" if s[:x] < CartePdf::X_MINIMO
    end
    raise "EAN13 non deve essere coricato" if simboli[0][:ruotato]
    raise "codice lungo non coricato" unless simboli.last[:ruotato]

    foglietti = CartePdf.impagina(simboli)
    raise "carte perse o riordinate" unless foglietti.flatten.map { |s| s[:nome] } == carte.map { |c| c[:nome] }
    foglietti.each do |f|
      alto = f.sum { |s| s[:altezza] } + CartePdf::SPAZIO * (f.size - 1)
      raise "foglietto troppo alto: #{alto}" if alto > CartePdf::FOGLIETTO_A - 2 * CartePdf::BORDO + 0.001
    end

    pdf = CartePdf.genera(carte)
    raise "non è un PDF" unless pdf.start_with?("%PDF")
    File.binwrite(ENV["CARTE_PDF_OUT"], pdf) if ENV["CARTE_PDF_OUT"]

    [{ nome: "vuota", codice: "", formato: "ean13" },
     { nome: "enorme", codice: "A" * 80, formato: "code128" }].each do |c|
      CartePdf.genera([c])
      raise "#{c[:nome]}: errore atteso"
    rescue CartePdf::Errore
      nil
    end

    puts "carte_pdf_test OK"
  end
end

# frozen_string_literal: true

require "prawn"
require_relative "../models/carte_fedelta"
require_relative "lista_pdf"

# PDF A4 con i barcode delle carte fedeltà scelte, impaginati in "foglietti" da
# ritagliare e infilare nella custodia del telefono. Due foglietti affiancati per
# pagina, col lato in comune: si possono piegare (fronte/retro) o tagliare.
# I codici sono disegnati in vettoriale a dimensione reale: va stampato al 100%.
module CartePdf
  class Errore < StandardError; end

  def self.mm(valore) = valore * 72.0 / 25.4

  FOGLIETTO_L = 68.0 # mm: sta dietro un telefono da 6,5" (largo 73-78 mm)
  FOGLIETTO_A = 135.0
  BORDO = 2.0
  UTILE_L = FOGLIETTO_L - 2 * BORDO

  # Larghezza della barra più sottile (modulo X), in mm
  X_IDEALE = { ean13: 0.36, ean8: 0.36, upca: 0.36 }.freeze # EAN: nominale 0,33
  X_ALTRI = 0.33
  X_MINIMO = 0.25 # sotto questa soglia i lettori di cassa faticano
  ALTEZZA_BARRE = 17.0
  LATO_QR = 28.0
  # Zona bianca ai lati, in moduli
  QUIETE = { ean13: 11, ean8: 7, upca: 9 }.freeze
  QUIETE_ALTRI = 10

  TITOLO_A = 5.0
  CIFRE_A = 4.0
  SPAZIO = 3.0

  # carte: [{ nome:, codice:, formato: }]. Ritorna i byte del PDF.
  def self.genera(carte)
    simboli = carte.map { |c| prepara(c) }
    foglietti = impagina(simboli)

    pdf = Prawn::Document.new(page_size: "A4", margin: 0, info: { Title: "Carte fedeltà", Creator: "Bot Spesa" })
    ListaPdf.imposta_font(pdf)
    foglietti.each_slice(2).with_index do |coppia, pagina|
      pdf.start_new_page if pagina.positive?
      disegna_pagina(pdf, coppia)
    end
    pdf.render
  end

  # Moduli del codice e misure in mm del blocco che occuperà sul foglietto.
  def self.prepara(carta)
    codice = carta[:codice].to_s.strip
    raise Errore, "La carta #{carta[:nome]} non ha un codice" if codice.empty?

    formato = carta[:formato].to_s.empty? ? CarteFedelta.identifica_formato(codice) : carta[:formato]
    formato = CarteFedelta.mappa_formato_per_barby(formato)
    base = { nome: carta[:nome].to_s, codice: codice, formato: formato }
    return qr(base) if formato == :qrcode

    begin
      moduli = CarteFedelta.crea_barcode(codice, formato).encoding
    rescue StandardError
      # stesso ripiego dell'immagine PNG
      formato = :code128
      moduli = CarteFedelta.crea_barcode(codice, formato).encoding
    end

    totale = moduli.length + 2 * QUIETE.fetch(formato, QUIETE_ALTRI)
    ideale = X_IDEALE.fetch(formato, X_ALTRI)
    x = [ideale, UTILE_L / totale].min
    ruotato = x < X_MINIMO
    # troppo lungo per la larghezza: lo corico lungo il lato lungo del foglietto
    x = [ideale, (FOGLIETTO_A - 2 * BORDO) / totale].min if ruotato
    raise Errore, "Il codice della carta #{base[:nome]} è troppo lungo da stampare" if x < X_MINIMO

    altezza = ruotato ? totale * x : TITOLO_A + ALTEZZA_BARRE + CIFRE_A
    base.merge(formato: formato, moduli: moduli, x: x, ruotato: ruotato, altezza: altezza)
  rescue Errore
    raise
  rescue StandardError => e
    raise Errore, "Codice non stampabile per la carta #{carta[:nome]}: #{e.message}"
  end

  def self.qr(base)
    moduli = RQRCode::QRCode.new(base[:codice]).modules
    base.merge(matrice: moduli, x: LATO_QR / (moduli.size + 8), altezza: TITOLO_A + LATO_QR + CIFRE_A)
  end

  # Distribuisce i blocchi nei foglietti, nell'ordine scelto.
  def self.impagina(simboli)
    disponibile = FOGLIETTO_A - 2 * BORDO
    simboli.each_with_object([]) do |s, foglietti|
      ultimo = foglietti.last
      if ultimo && ultimo.sum { |b| b[:altezza] + SPAZIO } + s[:altezza] <= disponibile
        ultimo << s
      else
        foglietti << [s]
      end
    end
  end

  def self.disegna_pagina(pdf, coppia)
    larghezza, altezza = pdf.bounds.width, pdf.bounds.height
    sinistra = (larghezza - mm(2 * FOGLIETTO_L)) / 2
    cima = altezza - mm(15)

    coppia.each_with_index do |blocchi, i|
      x = sinistra + mm(i * FOGLIETTO_L)
      pdf.dash(3, space: 2)
      pdf.line_width 0.4
      pdf.stroke_color "999999"
      pdf.stroke_rectangle [x, cima], mm(FOGLIETTO_L), mm(FOGLIETTO_A)
      pdf.undash

      y = cima - mm(BORDO)
      blocchi.each_with_index do |s, n|
        if n.positive?
          pdf.stroke_color "DDDDDD"
          pdf.stroke_horizontal_line x + mm(BORDO), x + mm(FOGLIETTO_L - BORDO), at: y + mm(SPAZIO / 2)
        end
        disegna_blocco(pdf, s, x + mm(BORDO), y)
        y -= mm(s[:altezza] + SPAZIO)
      end
    end

    istruzioni(pdf, sinistra, cima - mm(FOGLIETTO_A + 8))
  end

  def self.disegna_blocco(pdf, s, x, y)
    pdf.fill_color "000000"
    return disegna_ruotato(pdf, s, x, y) if s[:ruotato]

    if s[:matrice]
      disegna_qr(pdf, s, x + mm((UTILE_L - LATO_QR) / 2), y)
      alto = LATO_QR
    else
      largo = s[:moduli].length * s[:x]
      barre(pdf, s, x + mm((UTILE_L - largo) / 2), y, ALTEZZA_BARRE)
      alto = ALTEZZA_BARRE
    end
    didascalia(pdf, s, x, y - mm(alto + 0.5), UTILE_L)
  end

  # Sotto il codice: numero e nome della tessera.
  def self.didascalia(pdf, s, x, y, largo)
    testo(pdf, s[:codice], x, y, largo, CIFRE_A - 0.5, 8, :normal)
    testo(pdf, s[:nome], x, y - mm(CIFRE_A - 0.5), largo, TITOLO_A, 11, :bold)
  end

  # Codice lungo: barre in verticale (si legge dall'alto in basso), didascalia di fianco.
  def self.disegna_ruotato(pdf, s, x, y)
    lungo = s[:altezza]
    fascia = TITOLO_A + ALTEZZA_BARRE + CIFRE_A
    sinistra = x + mm((UTILE_L - fascia) / 2)
    # si ruota di -90° attorno all'angolo in alto a sinistra della fascia
    perno = [sinistra, y]
    pdf.rotate(-90, origin: perno) do
      px, py = perno
      largo = s[:moduli].length * s[:x]
      barre(pdf, s, px + mm((lungo - largo) / 2), py + mm(fascia), ALTEZZA_BARRE)
      didascalia(pdf, s, px, py + mm(fascia - ALTEZZA_BARRE - 0.5), lungo)
    end
  end

  def self.barre(pdf, s, x, y, alto)
    pdf.fill_color "000000"
    s[:moduli].scan(/1+/) do
      inizio, fine = Regexp.last_match.offset(0)
      pdf.fill_rectangle [x + mm(inizio * s[:x]), y], mm((fine - inizio) * s[:x]), mm(alto)
    end
  end

  def self.disegna_qr(pdf, s, x, y)
    lato = s[:x]
    pdf.fill_color "000000"
    s[:matrice].each_with_index do |riga, r|
      riga.each_with_index do |pieno, c|
        next unless pieno

        # leggera sovrapposizione per non lasciare fessure tra i moduli
        pdf.fill_rectangle [x + mm((c + 4) * lato), y - mm((r + 4) * lato)], mm(lato) + 0.05, mm(lato) + 0.05
      end
    end
  end

  def self.testo(pdf, stringa, x, y, largo, alto, corpo, stile)
    pdf.fill_color "000000"
    pdf.text_box ListaPdf.pulisci(stringa), at: [x, y], width: mm(largo), height: mm(alto),
                                            size: corpo, style: stile, align: :center, valign: :center,
                                            overflow: :shrink_to_fit, min_font_size: 5, single_line: true
  end

  # Fuori dai foglietti: come stampare, con un righello di controllo da 50 mm.
  def self.istruzioni(pdf, x, y)
    largo = 2 * FOGLIETTO_L
    testo(pdf, "Stampa al 100% (dimensioni reali), senza \"adatta alla pagina\".", x, y, largo, 5, 10, :bold)
    testo(pdf, "Ritaglia lungo il tratteggio; due foglietti affiancati si possono piegare fronte/retro.", x, y - mm(5), largo, 5, 9, :normal)
    inizio = x + mm((largo - 50) / 2)
    riga = y - mm(15)
    pdf.stroke_color "000000"
    pdf.line_width 0.6
    pdf.stroke_horizontal_line inizio, inizio + mm(50), at: riga
    [0, 50].each { |p| pdf.stroke_vertical_line riga - 3, riga + 3, at: inizio + mm(p) }
    testo(pdf, "questa linea deve misurare 5 cm", x, riga - mm(1.5), largo, 4, 8, :normal)
  end
end

// Testi in tedesco per i telefoni in tedesco; la chiave è la frase italiana, che resta se manca la traduzione.
// Coperto quello che vede un ospite: non Gestione, Ospiti e Server. Articoli, gruppi e reparti restano come scritti.
const LINGUA = (navigator.language || '').toLowerCase().startsWith('de') ? 'de' : 'it';
const LOCALE = LINGUA === 'de' ? 'de-DE' : 'it-IT';

const DE = {
  // pagina
  'Liste': 'Listen', 'Spesa': 'Einkauf', 'Aiuto compilazione': 'Ausfüllhilfe',
  'Suggeriti, storico e preferiti (c)': 'Vorschläge, Verlauf und Favoriten (c)',
  'Carte fedeltà': 'Kundenkarten', 'Modelli': 'Vorlagen', 'Scopetta': 'Aufräumen',
  'Scopetta (togli comprati e cancellati)': 'Aufräumen (Gekauftes und Gelöschtes entfernen)',
  'Aggiorna': 'Aktualisieren', 'Menu': 'Menü', 'Gruppi e topic': 'Gruppen und Themen', 'Lista vuota 🎉': 'Liste ist leer 🎉',
  'Suggeriti': 'Vorschläge', 'Storico': 'Verlauf', 'Preferiti': 'Favoriten', 'Catalogo': 'Katalog', 'Chiudi': 'Schließen',
  'Cerca nel catalogo prodotti…': 'Im Produktkatalog suchen…', 'Cerca nel catalogo prodotti': 'Im Produktkatalog suchen',
  '⬇ Esporta preferiti (JSON)': '⬇ Favoriten exportieren (JSON)',
  'Modifica': 'Bearbeiten', 'Unisci': 'Zusammenführen', 'Unisci articoli doppi (da 2 in su)': 'Doppelte Artikel zusammenführen (ab 2)', 'Annulla': 'Abbrechen',
  'Aggiungi… (più articoli separati da virgola)': 'Hinzufügen… (mehrere durch Komma trennen)', 'Nuovo articolo': 'Neuer Artikel',
  'Scansiona barcode': 'Barcode scannen', 'Scansiona il barcode di un prodotto': 'Barcode eines Produkts scannen',
  'Categoria': 'Kategorie', 'Aggiungi': 'Hinzufügen',
  'Installa Spesa': 'Spesa installieren', "Aggiungila alla schermata Home per aprirla come un'app.": 'Zum Home-Bildschirm hinzufügen und wie eine App öffnen.',
  'Installa': 'Installieren',
  // accesso
  "Collega l'app": 'App verbinden',
  'Scrivi il PIN di 6 cifre ricevuto dal bot (server A51) oppure incolla il link ricevuto (bot o invito Altervista), poi premi Collega.':
    'Gib die 6-stellige PIN ein oder füge den erhaltenen Link ein, dann tippe auf „Verbinden“.',
  'Se la pagina si è aperta dentro Telegram, scegli prima «Apri nel browser» dal menu in alto, poi premi Collega.':
    'Wurde die Seite in Telegram geöffnet, wähle zuerst oben im Menü „Im Browser öffnen“, dann tippe auf „Verbinden“.',
  "per avere l'app, non premere Collega qui. Tocca Condividi → Aggiungi alla schermata Home, apri l'app dalla Home e premi lì Collega (se il riquadro è vuoto, incolla il link).":
    'Für die App hier nicht auf „Verbinden“ tippen. Tippe auf Teilen → Zum Home-Bildschirm, öffne die App vom Home-Bildschirm und tippe dort auf „Verbinden“ (ist das Feld leer, füge den Link ein).',
  "PIN o link d'invito": 'PIN oder Link', 'Collega': 'Verbinden', 'Sono il creatore': 'Ich bin der Ersteller',
  'Il tuo nome': 'Dein Name', 'Chiave del creatore': 'Schlüssel des Erstellers', 'Accedi': 'Anmelden',
  // menu
  "📲 Installa l'app": '📲 App installieren', '🔗 Importa da link': '🔗 Aus Link importieren', '📑 Modelli': '📑 Vorlagen',
  '↻ Aggiorna la lista': '↻ Liste aktualisieren', '📅 Invia promemoria': '📅 Erinnerung senden',
  '📄 Lista in PDF (stampa / invia)': '📄 Liste als PDF (drucken / senden)',
  '🌐 Lista in HTML (spuntabile da chiunque)': '🌐 Liste als HTML (für jeden abhakbar)', '☑️ Seleziona articoli': '☑️ Artikel auswählen',
  '💶 Apri Satispay': '💶 Satispay öffnen', '🥕 Apri Yuka': '🥕 Yuka öffnen', '⚙️ Gestione (creatore)': '⚙️ Verwaltung (Ersteller)',
  '👥 Ospiti senza Telegram': '👥 Gäste ohne Telegram', '📱 Collega un altro mio dispositivo': '📱 Weiteres Gerät von mir verbinden',
  '🚪 Scollega questo dispositivo': '🚪 Dieses Gerät trennen',
  'Pagina con foto, link e caselle da spuntare: si apre in qualsiasi browser, anche senza rete.':
    'Seite mit Fotos, Links und Kästchen zum Abhaken: öffnet sich in jedem Browser, auch offline.',
  '👁 Anteprima': '👁 Vorschau', '📤 Invia / salva il file': '📤 Datei senden / speichern',
  // scanner e carte
  '📷 Scatta': '📷 Aufnehmen', '🖼️ Da foto': '🖼️ Aus Foto', '🎟️ Carte fedeltà': '🎟️ Kundenkarten',
  'Stampa codici in PDF': 'Codes als PDF drucken', 'Nuova carta': 'Neue Karte', 'Nessuna carta disponibile.': 'Keine Karten vorhanden.',
  'Scegli le carte da stampare, in formato custodia del telefono.': 'Wähle die Karten zum Drucken, im Format der Handyhülle.',
  'Tutte': 'Alle', 'Crea PDF': 'PDF erstellen', 'Apri / stampa': 'Öffnen / drucken', 'Condividi / salva': 'Teilen / speichern',
  'Nome (es. Coop)': 'Name (z. B. Coop)', 'Codice': 'Code', 'Scansiona': 'Scannen', 'Scansiona con la fotocamera': 'Mit der Kamera scannen',
  'Salva': 'Speichern', 'Carico…': 'Lädt…', '👥 Condividi con i gruppi…': '👥 Mit Gruppen teilen…',
  // modelli
  'Nuovo modello': 'Neue Vorlage', 'Nessun modello salvato in questa lista.': 'Keine Vorlage in dieser Liste gespeichert.',
  'Nome modello': 'Name der Vorlage', 'Aggiungi articolo…': 'Artikel hinzufügen…', 'Aggiungi articolo': 'Artikel hinzufügen',
  // articolo
  '✏️ Modifica articolo': '✏️ Artikel bearbeiten', 'ℹ️ Info prodotto (Yuka/OpenFood)': 'ℹ️ Produktinfo (Yuka/OpenFood)',
  // promemoria
  'Invia a': 'Senden an', 'Titolo': 'Titel', 'Data e ora': 'Datum und Uhrzeit', 'Luogo': 'Ort', 'Preavviso allarme': 'Alarm vorher',
  'ore': 'Stunden', 'giorni': 'Tage', 'Descrizione': 'Beschreibung', 'Messaggio per il gruppo': 'Nachricht an die Gruppe',
  '📲 Al messaggio viene aggiunta la riga: tocca 📄 qui sopra e premi Salva.': '📲 Der Nachricht wird die Zeile hinzugefügt: oben auf 📄 tippen und auf „Speichern“.',
  'Invia': 'Senden',
  // importa da link
  'Ricetta (Monsieur Cuisine, GialloZafferano) o prodotto (CoopShop, Tigros)': 'Rezept (Monsieur Cuisine, GialloZafferano) oder Produkt (CoopShop, Tigros)',
  'Leggi link': 'Link lesen', 'Ingredienti (uno per riga)': 'Zutaten (eine pro Zeile)', 'Nome': 'Name', 'Barcode': 'Barcode', 'Lista': 'Liste',
  // modifica, unisci, preferiti
  'Nome articolo': 'Artikelname', '🔗 Unisci articoli': '🔗 Artikel zusammenführen',
  "Si tiene l'articolo più completo e gli si aggiunge ciò che manca all'altro, che viene cancellato (si può ripristinare).":
    'Der vollständigere Artikel bleibt und wird aus dem anderen ergänzt; dieser wird gelöscht (wiederherstellbar).',
  '✏️ Modifica preferito': '✏️ Favorit bearbeiten',
  // info prodotto e foto
  '🥕 Apri su Yuka ↗': '🥕 In Yuka öffnen ↗',
  "Da PC il link porta alla pagina di installazione dell'app: la sintesi nutrizionale qui sotto (da OpenFoodFacts) è l'alternativa consultabile dal browser.":
    'Am PC führt der Link zur Installationsseite der App: die Nährwertübersicht unten (von OpenFoodFacts) ist die Alternative im Browser.',
  'Apri la pagina del prodotto ↗': 'Produktseite öffnen ↗', 'Allergeni': 'Allergene', 'Ingredienti': 'Zutaten',
  'Vedi su OpenFoodFacts ↗': 'Auf OpenFoodFacts ansehen ↗',
  "Trascina un'immagine qui, incollala con Ctrl+V oppure scegli un file.": 'Bild hierher ziehen, mit Strg+V einfügen oder eine Datei wählen.',
  'Scegli file': 'Datei wählen', '🗑️ Rimuovi foto': '🗑️ Foto entfernen',
  // istruzioni iPhone
  'Aggiungi a iPhone / iPad': 'Zum iPhone / iPad hinzufügen', 'In Safari tocca': 'Tippe in Safari auf', 'Condividi': 'Teilen',
  'nella barra in basso': 'in der unteren Leiste', 'Scorri e scegli': 'Scrolle und wähle', 'Aggiungi alla schermata Home': 'Zum Home-Bildschirm',
  'Conferma con': 'Bestätige mit', 'Ho capito': 'Verstanden',

  // frasi composte dal codice
  'Lista Personale': 'Persönliche Liste', 'Principale': 'Allgemein',
  'Non autorizzato': 'Nicht berechtigt', 'non autorizzato': 'nicht berechtigt', 'Errore {0}': 'Fehler {0}', 'Errore: {0}': 'Fehler: {0}',
  'Sei offline': 'Du bist offline', 'Prodotto non trovato su OpenFoodFacts.': 'Produkt nicht auf OpenFoodFacts gefunden.',
  'PIN non valido o scaduto': 'PIN ungültig oder abgelaufen',
  'Questo dispositivo è già collegato come {0}': 'Dieses Gerät ist bereits als {0} verbunden',
  "Scrivi il PIN di 6 cifre (A51) o incolla il link di invito (Altervista)": 'Gib die 6-stellige PIN ein oder füge den Einladungslink ein',
  'Come ti chiami?': 'Wie heißt du?',
  '🔥 Oggi': '🔥 Heute', 'Tutti gli articoli': 'Alle Artikel', 'I miei articoli': 'Meine Artikel', 'Viste': 'Ansichten',
  'Collegato come {0}': 'Verbunden als {0}',
  'Nessun gruppo attivo: sei in pausa o non sei ancora in un gruppo. Chiedi al gestore.': 'Keine aktive Gruppe: du pausierst oder bist noch in keiner Gruppe. Frag den Verwalter.',
  '{0}: passo a un altro gruppo': '{0}: ich wechsle zu einer anderen Gruppe',
  'Server non raggiungibile: lista aggiornata alle {0}': 'Server nicht erreichbar: Stand der Liste {0}', 'Server non raggiungibile': 'Server nicht erreichbar',
  'Cancellati': 'Gelöscht', 'Nel carrello': 'Im Einkaufswagen', 'Non disponibili': 'Nicht verfügbar', 'Senza categoria': 'Ohne Kategorie',
  'Oggi': 'Heute', 'Foto': 'Foto', 'Info prodotto': 'Produktinfo', 'Azioni': 'Aktionen',
  'Aggiungi a {0}…': 'Zu {0} hinzufügen…', 'Aggiungi…': 'Hinzufügen…', 'Aggiungi a: {0}': 'Hinzufügen zu: {0}',
  'Già preso da {0}': 'Schon von {0} genommen',
  '★ Togli dai preferiti': '★ Aus Favoriten entfernen', '☆ Aggiungi ai preferiti': '☆ Zu Favoriten hinzufügen',
  'Aggiunto ai preferiti': 'Zu Favoriten hinzugefügt', 'Rimosso dai preferiti': 'Aus Favoriten entfernt',
  '🖼️ Vedi/cambia foto': '🖼️ Foto ansehen/ändern', '📷 Aggiungi foto': '📷 Foto hinzufügen',
  '🚫 Segna non disponibile': '🚫 Als nicht verfügbar markieren', '✅ Segna disponibile': '✅ Als verfügbar markieren',
  '❎ Togli da Oggi': '❎ Aus „Heute“ entfernen', '🔥 Segna Oggi (urgente)': '🔥 Für heute markieren (dringend)',
  '↺ Rimetti in lista': '↺ Wieder auf die Liste', '🗑️ Elimina': '🗑️ Löschen',
  '— invariata —': '— unverändert —', 'Nessuna categoria': 'Keine Kategorie',
  'Leggo il link…': 'Link wird gelesen…', 'Inserisci un nome': 'Gib einen Namen ein',
  'Aggiornato, ma la foto non è stata salvata': 'Aktualisiert, aber das Foto wurde nicht gespeichert',
  '{0} selezionati': '{0} ausgewählt', '{0} su {1} aggiornati': '{0} von {1} aktualisiert',
  'Barcode {0}': 'Barcode {0}', 'Nessun barcode': 'Kein Barcode', 'link': 'Link', 'foto': 'Foto', 'categoria': 'Kategorie',
  'Risultato: {0}': 'Ergebnis: {0}', 'Articoli uniti': 'Artikel zusammengeführt',
  '📷 Foto salvata': '📷 Foto gespeichert', 'Rimuovere la foto?': 'Foto entfernen?', '🗑️ Foto rimossa': '🗑️ Foto entfernt',
  'Decodifico…': 'Wird ausgelesen…', 'Nessun codice trovato, riprova.': 'Kein Code gefunden, versuch es noch einmal.',
  'Avvio la fotocamera…': 'Kamera wird gestartet…', 'Inquadra il codice a barre': 'Richte die Kamera auf den Barcode',
  'Inquadra il codice e premi Scatta': 'Code anvisieren und auf „Aufnehmen“ tippen',
  'Permesso fotocamera negato: usa "Da foto".': 'Kamerazugriff verweigert: nutze „Aus Foto“.',
  'Fotocamera non disponibile: usa "Da foto".': 'Kamera nicht verfügbar: nutze „Aus Foto“.',
  'Prodotto letto, categoria {0}: controlla e aggiungi': 'Produkt gelesen, Kategorie {0}: prüfen und hinzufügen',
  'Prodotto letto: scegli la categoria e aggiungi': 'Produkt gelesen: Kategorie wählen und hinzufügen',
  'Prodotto letto, senza barcode valido: scegli la categoria e aggiungi': 'Produkt ohne gültigen Barcode gelesen: Kategorie wählen und hinzufügen',
  'Scansiona un prodotto': 'Produkt scannen', 'Non è un barcode di prodotto': 'Das ist kein Produkt-Barcode',
  'Prodotto trovato: controlla il nome e aggiungi': 'Produkt gefunden: Namen prüfen und hinzufügen',
  'Prodotto non trovato: scrivi il nome': 'Produkt nicht gefunden: gib den Namen ein',
  'Crea PDF ({0})': 'PDF erstellen ({0})', 'Scansiona la carta': 'Karte scannen', 'Carta salvata': 'Karte gespeichert',
  'NOVA 1 · non trasformato o minimo': 'NOVA 1 · unverarbeitet oder minimal verarbeitet',
  'NOVA 2 · ingrediente culinario trasformato': 'NOVA 2 · verarbeitete Küchenzutat',
  'NOVA 3 · alimento trasformato': 'NOVA 3 · verarbeitetes Lebensmittel',
  'NOVA 4 · alimento ultra-trasformato': 'NOVA 4 · hochverarbeitetes Lebensmittel',
  'Grassi saturi: {0} g/100g': 'Gesättigte Fettsäuren: {0} g/100g',
  'Nessuna informazione disponibile per questo articolo.': 'Keine Informationen zu diesem Artikel.',
  'Esiste già un modello con questo nome in questo contesto.': 'Hier gibt es schon eine Vorlage mit diesem Namen.',
  'Modifica modello': 'Vorlage bearbeiten', 'Elimina modello': 'Vorlage löschen', 'Rimuovi articolo': 'Artikel entfernen',
  '📑 "{0}" aggiunto alla lista': '📑 „{0}“ zur Liste hinzugefügt', 'Nessun articolo inserito': 'Kein Artikel eingefügt',
  'Eliminare il modello "{0}"?': 'Vorlage „{0}“ löschen?', '🗑️ Modello eliminato': '🗑️ Vorlage gelöscht',
  'Inserisci un nome modello': 'Gib einen Namen für die Vorlage ein', 'Il modello deve avere almeno un articolo': 'Die Vorlage braucht mindestens einen Artikel',
  '📑 Modello salvato': '📑 Vorlage gespeichert', 'Già in lista: completato': 'Schon auf der Liste: ergänzt',
  'Esportati {0} preferiti': '{0} Favoriten exportiert', 'acquistato {0}×': '{0}× gekauft',
  'Scrivi almeno due caratteri per cercare nel catalogo': 'Gib mindestens zwei Zeichen ein, um im Katalog zu suchen',
  'Primi 30 risultati: scrivi di più per restringere': 'Erste 30 Treffer: schreib mehr, um einzugrenzen',
  'Nessun preferito: aggiungili dal menu ⋯ di un articolo.': 'Keine Favoriten: füge sie über das Menü ⋯ eines Artikels hinzu.',
  'Ultimo salvataggio del {0} · si aggiungono dal menu ⋯ di un articolo': 'Zuletzt gespeichert: {0} · hinzufügen über das Menü ⋯ eines Artikels',
  'Modifica il preferito (nome, categoria)': 'Favorit bearbeiten (Name, Kategorie)', 'Modifica prima di aggiungere': 'Vor dem Hinzufügen bearbeiten',
  'Nessun prodotto trovato': 'Kein Produkt gefunden', 'Nessun articolo': 'Keine Artikel', 'Foto non disponibile': 'Foto nicht verfügbar',
  'Preferito non trovato': 'Favorit nicht gefunden', 'Preferito aggiornato': 'Favorit aktualisiert',
  'Scollegare questo dispositivo?': 'Dieses Gerät trennen?',
  'Apri una lista specifica per creare il PDF': 'Öffne eine bestimmte Liste, um das PDF zu erstellen',
  'Apri una lista specifica per creare la pagina': 'Öffne eine bestimmte Liste, um die Seite zu erstellen',
  'Nessun articolo da comprare': 'Nichts einzukaufen', 'Lista della spesa': 'Einkaufsliste',
  'Incolla il link': 'Füge den Link ein', '{0} ingredienti': '{0} Zutaten', 'Nome categoria non valido': 'Ungültiger Kategoriename',
  'Inserisci almeno un ingrediente': 'Gib mindestens eine Zutat ein', 'Importati {0} ingredienti': '{0} Zutaten importiert',
  '({0} già presenti)': '({0} schon vorhanden)', 'Aggiunto, ma la foto non è stata salvata': 'Hinzugefügt, aber das Foto wurde nicht gespeichert',
  'Prodotto aggiunto': 'Produkt hinzugefügt', 'Inserisci un titolo': 'Gib einen Titel ein', '📅 Promemoria inviato': '📅 Erinnerung gesendet',
  'Nessun articolo comprato o cancellato': 'Nichts Gekauftes oder Gelöschtes',
  'Superscopetta: rimuovere da tutti i gruppi gli articoli comprati o già cancellati?': 'Großputz: gekaufte und gelöschte Artikel aus allen Gruppen entfernen?',
  'Togliere dalla lista {0} articoli comprati o cancellati?': '{0} gekaufte oder gelöschte Artikel von der Liste entfernen?',
  '🧹 Fatto': '🧹 Erledigt', 'Lista aggiornata': 'Liste aktualisiert',
  'Da Safari: Condividi → Aggiungi alla schermata Home.': 'In Safari: Teilen → Zum Home-Bildschirm.', 'Come fare': 'Anleitung'
};

function t(testo, ...valori) {
  const scelto = (LINGUA === 'de' && DE[testo]) || testo;
  return valori.length ? scelto.replace(/\{(\d)\}/g, (_, i) => valori[i]) : scelto;
}

// I testi fissi della pagina: si traducono una volta, prima che il codice ci scriva i contenuti.
if (LINGUA === 'de') {
  document.documentElement.lang = 'de';
  const camminatore = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  for (let nodo = camminatore.nextNode(); nodo; nodo = camminatore.nextNode()) {
    const frase = nodo.nodeValue.replace(/\s+/g, ' ').trim();
    if (DE[frase]) nodo.nodeValue = nodo.nodeValue.match(/^\s*/)[0] + DE[frase] + nodo.nodeValue.match(/\s*$/)[0];
  }
  for (const attributo of ['placeholder', 'aria-label', 'title']) {
    document.body.querySelectorAll(`[${attributo}]`).forEach((e) => e.setAttribute(attributo, t(e.getAttribute(attributo))));
  }
}

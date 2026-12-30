# api_server.rb - HTTP daemon per l'app Android
# Esegui: ruby api_server.rb
# Richiede: gem install sinatra
require 'sinatra'
require 'json'
require 'set'
require 'fileutils'
require 'securerandom'
require 'cgi'
require 'faraday'
require 'telegram/bot'
require_relative 'db'
require_relative 'models/lista'
require_relative 'models/whitelist'
require_relative 'models/barcode_scanner'
require_relative 'models/carte_fedelta'
require_relative 'models/open_food_facts_client'
require_relative 'models/recipe_importer'
require_relative 'handlers/storico_manager'
require_relative 'handlers/lista_pdf'
require_relative 'handlers/lista_html'
require_relative 'handlers/carte_pdf'
require_relative 'models/item_action_message'
require_relative 'models/group_manager'
require_relative 'models/lista_modello'
require_relative 'models/promemoria_ics'
require_relative 'models/ponte'
require_relative 'models/collega_limite'
require_relative 'models/api_token'
require_relative 'models/ospiti'

# Helper base: invia qualsiasi messaggio a un gruppo/topic Telegram
def telegram_token_attivo = DataManager.token_telegram_attivo

def notifica_gruppo(gruppo_id, topic_id, testo, force: false)
  return if gruppo_id.to_i == 0
  return unless force || GroupManager.notifiche_operazioni_abilitate?(gruppo_id.to_i)

  token = telegram_token_attivo
  return unless token

  chat_id = DataManager.get_real_chat_id(gruppo_id)
  return unless chat_id

  payload = { chat_id: chat_id, text: testo, parse_mode: 'HTML', disable_notification: true }
  payload[:message_thread_id] = topic_id if topic_id.to_i != 0

  Faraday.post("https://api.telegram.org/bot#{token}/sendMessage") do |req|
    req.headers['Content-Type'] = 'application/json'
    req.body = payload.to_json
  end
rescue => e
  puts "\u26A0\uFE0F  Notifica gruppo fallita: #{e.message}"
end

# Invia notifica Telegram al gruppo dopo la scopetta
# user_id può essere 0 per i trigger automatici (cronoscopetta): in tal caso
# il nome viene sostituito da nome_override se passato.
def notifica_scopetta(gruppo_id, topic_id, user_id, comprati: [], cancellati: [], mantenuti: [], nome_override: nil, force: false)
  nome = if nome_override && !nome_override.to_s.strip.empty?
    nome_override.to_s
  else
    DB.get_first_value(
      "SELECT first_name FROM user_names WHERE user_id = ?", [user_id]
    ) || 'Utente'
  end

  testo = StoricoManager.notifica_scopetta_html(nome, comprati: comprati, cancellati: cancellati, mantenuti: mantenuti)
  notifica_gruppo(gruppo_id, topic_id, testo, force: force)
end

# Esegue la cronoscopetta di chiusura giornata usando la logica già esistente.
def esegui_cronoscopetta
  righe = DB.execute(
    <<~SQL,
      SELECT DISTINCT gruppo_id, topic_id, creato_da
      FROM items
      WHERE deleted = 1
         OR TRIM(COALESCE(comprato, '')) != ''
         OR (
           deleted = 0
           AND TRIM(COALESCE(comprato, '')) = ''
           AND COALESCE(disponibile, 1) = 0
         )
      ORDER BY gruppo_id, topic_id, creato_da
    SQL
  )

  contati = 0
  righe.each do |riga|
    gruppo_id = riga['gruppo_id'].to_i
    topic_id = riga['topic_id'].to_i
    creato_da = riga['creato_da'].to_i

    if gruppo_id == 0
      candidati = DB.execute(
        "SELECT id, nome, comprato, deleted, disponibile, categoria_id FROM items WHERE gruppo_id = ? AND topic_id = ? AND creato_da = ? AND (deleted = 1 OR TRIM(COALESCE(comprato, '')) != '')",
        [gruppo_id, topic_id, creato_da]
      )
      ids = candidati.map { |i| i['id'] }
      comprati = candidati.select { |i| i['comprato'].to_s.strip != '' }.map { |i| DataManager.etichetta_scopetta(i, gruppo_id, topic_id) }
      cancellati = candidati.reject { |i| i['comprato'].to_s.strip != '' }.map { |i| DataManager.etichetta_scopetta(i, gruppo_id, topic_id) }
      mantenuti = DB.execute(
        "SELECT nome, categoria_id FROM items WHERE gruppo_id = ? AND topic_id = ? AND deleted = 0 AND TRIM(COALESCE(comprato, '')) = '' AND COALESCE(disponibile, 1) = 0 ORDER BY id",
        [gruppo_id, topic_id]
      ).map { |i| DataManager.etichetta_scopetta(i, gruppo_id, topic_id) }
      rimossi = DataManager.esegui_scopetta(gruppo_id, topic_id, ids)
      next if rimossi.to_i <= 0 && mantenuti.empty?

      notifica_scopetta(gruppo_id, topic_id, creato_da, comprati: comprati, cancellati: cancellati, mantenuti: mantenuti, nome_override: 'cronoscopetta')
      contati += 1
      next
    end

    candidati = DB.execute(
      "SELECT id, nome, comprato, deleted, disponibile, categoria_id FROM items WHERE gruppo_id = ? AND topic_id = ? AND (deleted = 1 OR TRIM(COALESCE(comprato, '')) != '')",
      [gruppo_id, topic_id]
    )
    comprati = candidati.select { |i| i['comprato'].to_s.strip != '' }.map { |i| DataManager.etichetta_scopetta(i, gruppo_id, topic_id) }
    cancellati = candidati.reject { |i| i['comprato'].to_s.strip != '' }.map { |i| DataManager.etichetta_scopetta(i, gruppo_id, topic_id) }
    mantenuti = DB.execute(
      "SELECT nome, categoria_id FROM items WHERE gruppo_id = ? AND topic_id = ? AND deleted = 0 AND TRIM(COALESCE(comprato, '')) = '' AND COALESCE(disponibile, 1) = 0 ORDER BY id",
      [gruppo_id, topic_id]
    ).map { |i| DataManager.etichetta_scopetta(i, gruppo_id, topic_id) }
    rimossi = DataManager.esegui_scopetta(gruppo_id, topic_id, candidati.map { |i| i['id'] })
    next if rimossi.to_i <= 0 && mantenuti.empty?

    notifica_scopetta(gruppo_id, topic_id, 0, comprati: comprati, cancellati: cancellati, mantenuti: mantenuti, nome_override: 'cronoscopetta')
    contati += 1
  end

  contati
end

configure do
  set :bind, '0.0.0.0'
  set :port, (ENV['SPESA_PORT'] || 4568).to_i   # 4567 è riservata a daze su Termux
  set :show_exceptions, false
  # In development Sinatra accetta solo localhost/IP: serve anche il nome DuckDNS (HTTPS per la PWA)
  set :host_authorization, { permitted_hosts: [] }
  # File della PWA: il browser deve sempre ricontrollarli, così gli aggiornamenti arrivano subito
  set :static_cache_control, [:no_cache]
  enable :logging
end

# --- Auth ---

def api_token
  DB.get_first_value("SELECT value FROM config WHERE key = 'api_token'")
end

def api_tokens_compatibili
  valori = %w[api_token token token_dev].map do |key|
    DB.get_first_value("SELECT value FROM config WHERE key = ?", [key]).to_s.strip
  end
  valori.reject(&:empty?).uniq
end

# Richiesta fatta da questo stesso telefono (non da Internet né dalla LAN). REMOTE_ADDR e non X-Forwarded-For:
# quest'ultimo lo scrive chiunque.
def richiesta_locale?
  %w[127.0.0.1 ::1 ::ffff:127.0.0.1].include?(request.env['REMOTE_ADDR'].to_s)
end

before do
  content_type :json
  next if request.path_info == '/collega'  # bootstrap: nessun token richiesto
  next if request.path_info.start_with?('/cron/') && richiesta_locale?  # cron dell'A51 (run_cronoscopetta.sh): niente token
  next if request.path_info.start_with?('/me')  # recupero nome utente
  next if request.path_info == '/app' || request.path_info.start_with?('/app/')  # PWA statica

  tokens = api_tokens_compatibili
  next if tokens.empty?

  auth = request.env['HTTP_AUTHORIZATION']

  # Token personale (uno per dispositivo): dice lui chi sei, e user_id deve essere il tuo.
  personale = ApiToken.risolvi(auth.to_s[/\ABearer (\S+)\z/, 1])
  if personale
    @token_utente = personale['user_id']
    identita_coerente_con_token!(@token_utente)
    next
  end

  # Token unico di prima (compatibilità: i dispositivi già collegati continuano a funzionare).
  # Si registra chi lo usa ancora; il token del bot (accettato per ragioni storiche) si distingue.
  valido = auth && tokens.find { |token| auth == "Bearer #{token}" }
  if valido
    bot = [DataManager.token_telegram_attivo, ENV['TELEGRAM_BOT_TOKEN']].compact.include?(valido)
    ApiToken.registra_accesso(bot ? 'bot' : 'unico', user_id_dichiarati.first.to_i, request.user_agent, request.env['REMOTE_ADDR'])
    next
  end

  ApiToken.registra_accesso('rifiutato', 0, request.env['REMOTE_ADDR'], request.env['REMOTE_ADDR'])
  halt 401, { error: 'Unauthorized' }.to_json
end

# user_id che la richiesta dichiara di essere (query, form o JSON), non verificati.
def user_id_dichiarati
  dichiarati = [params['user_id']]
  if request.media_type.to_s.include?('json')
    testo = request.body.read
    request.body.rewind
    corpo = (JSON.parse(testo) rescue nil) unless testo.empty?
    dichiarati << corpo['user_id'] if corpo.is_a?(Hash)
  end
  dichiarati.map { |valore| valore.to_s.to_i }.reject(&:zero?).then { |ids| ids.empty? ? [0] : ids }
end

# Con un token personale, ogni user_id dichiarato deve essere quello del token.
def identita_coerente_con_token!(user_id)
  return if user_id_dichiarati.all? { |dichiarato| dichiarato == 0 || dichiarato == user_id }

  halt 403, { error: 'user_id non corrisponde al token' }.to_json
end

# Gruppi che vivono su Altervista: la richiesta va là invece che sul DB locale (dopo l'autenticazione).
before do
  next unless %w[GET POST PATCH DELETE].include?(request.request_method)

  corpo = {}
  if request.media_type.to_s.include?('json')
    testo = request.body.read
    request.body.rewind
    corpo = (JSON.parse(testo) rescue {}) unless testo.empty?
  end
  esito = Ponte::Api.gestisci(request.request_method, request.path_info, request.GET, corpo.is_a?(Hash) ? corpo : {})
  next unless esito

  stato, risposta, avviso = esito
  notifica_gruppo(*avviso) if avviso
  halt stato, risposta.to_json
end

error do
  { error: env['sinatra.error'].message }.to_json
end

# --- Helper ---

def json_body
  JSON.parse(request.body.read)
rescue JSON::ParserError
  halt 400, { error: 'JSON non valido' }.to_json
end

class FotoError < StandardError
  attr_reader :status

  def initialize(message, status)
    super(message)
    @status = status
  end
end

# Carica la foto su Telegram (per ottenere il file_id), la tiene in cache e la lega all'articolo
def allega_foto(item_id, user_id, image_data)
  # L'immagine passa dalla chat privata dell'utente col bot: un ospite non ne ha una.
  raise FotoError.new('Le foto non sono disponibili per gli ospiti', 501) if Ospiti.senza_telegram?(user_id)

  token = telegram_token_attivo
  raise FotoError.new('Token bot non configurato', 503) unless token

  messaggio = nil
  begin
    upload = Faraday::UploadIO.new(StringIO.new(image_data), 'image/jpeg', 'foto.jpg')
    bot = Telegram::Bot::Client.new(token)
    messaggio = bot.api.send_photo(
      chat_id: user_id,
      photo: upload,
      disable_notification: true
    )
    foto = messaggio.photo&.last
    raise FotoError.new('Telegram non ha restituito i dati della foto', 502) unless foto
  rescue Telegram::Bot::Exceptions::ResponseError => e
    raise FotoError.new("Upload Telegram fallito: #{e.message}", 502)
  ensure
    if messaggio
      bot.api.delete_message(chat_id: user_id, message_id: messaggio.message_id) rescue nil
    end
  end

  cache_dir = File.join(File.dirname(__FILE__), 'data', 'foto_cache')
  FileUtils.mkdir_p(cache_dir)
  File.binwrite(File.join(cache_dir, "#{foto.file_unique_id}.jpg"), image_data)

  DB.execute(
    "INSERT INTO item_images (item_id, file_id, file_unique_id) VALUES (?, ?, ?)",
    [item_id, foto.file_id, foto.file_unique_id]
  )
end

# Scarica la foto da un negozio noto e la allega agli articoli; un fallimento non deve bloccare l'operazione
def allega_foto_da_url(item_ids, user_id, foto_url)
  return false if foto_url.to_s.empty? || user_id.to_i == 0 || item_ids.empty? || Ospiti.senza_telegram?(user_id)

  image_data = RecipeImporter.fetch_image(foto_url)
  item_ids.each { |item_id| allega_foto(item_id, user_id, image_data) }
  true
rescue EbsnShopClient::Error, FotoError => e
  warn "[IMPORT] foto non allegata: #{e.message}"
  false
end

# "2x", "3 pz", "x2": davanti a un link sono la quantità, non il nome
SOLO_QUANTITA = /\A(?:x\s*\d{1,3}|\d{1,3}\s*(?:x|pz|pezzi)?)\z/i

# Link di un negozio noto arrivato senza i dati del prodotto (condivisione o incolla da Android): li legge il server.
# La PWA li ha già (manda foto_url). Il nome scritto dall'utente resta: si sostituisce solo se manca.
# => { nome:, link_url:, foto_url:, gtin: } oppure nil
def completa_da_negozio(testo, link_url)
  parti = DataManager.pulisci_nome_e_link(testo, link_url)
  return nil unless RecipeImporter.shop_link?(parti[:link_url])

  nome, categoria = parti[:nome].split('&', 2).map(&:strip)
  quantita = nome if nome.to_s.match?(SOLO_QUANTITA)
  senza_nome = nome.to_s.empty? || nome == 'Prodotto Yuka' || !quantita.nil?
  # "pane, latte https://..." senza link_url è un elenco di articoli, non un prodotto
  return nil if link_url.empty? && !senza_nome

  prodotto = RecipeImporter.preview(parti[:link_url])
  nome = [quantita, prodotto[:title]].compact.join(' ') if senza_nome
  {
    nome: [nome, categoria].compact.join(' & '),
    link_url: prodotto[:source_url],
    foto_url: prodotto[:image_url].to_s,
    gtin: DataManager.normalizza_gtin(prodotto[:gtin]).to_s
  }
rescue RecipeImporter::Error => e
  warn "[IMPORT] prodotto non letto: #{e.message}"
  nil
end

# Lega un barcode all'articolo e lo registra nel catalogo prodotti
def imposta_gtin(item_id, gtin, nome)
  DataManager.upsert_prodotto(gtin, nome)
  DB.execute("UPDATE items SET gtin = ? WHERE id = ?", [gtin, item_id])
end

def item_accessibile!(item_id, user_id)
  halt 400, { error: 'user_id mancante' }.to_json if user_id.to_i == 0

  item = Lista.trova(item_id)
  halt 404, { error: 'item non trovato' }.to_json unless item

  consentito = if item['gruppo_id'].to_i == 0
    item['creato_da'].to_i == user_id.to_i
  else
    DataManager.utente_ha_accesso_al_gruppo?(user_id, item['gruppo_id'])
  end
  halt 403, { error: 'accesso negato' }.to_json unless consentito
  item
end

CONFIG_PREFERITI_NOME = Lista::CONFIG_PREFERITI_NOME

# --- Endpoints ---

get '/ping' do
  { status: 'ok', version: '1.0' }.to_json
end

def normalizza_ricerca_prodotto(value) = DataManager.normalizza_alias(value)

def link_yuka?(value) = DataManager.link_yuka?(value)

def link_yuka_per_gtin(user_id)
  links = {}

  DataManager.preferiti_utente(user_id).each do |favorite|
    gtin = DataManager.normalizza_gtin(favorite['gtin'])
    url = favorite['yukaLink'].to_s.strip
    links[gtin] = { url: url, fonte: 'preferito' } if gtin && link_yuka?(url)
  end

  DB.execute("SELECT gtin, link_url FROM items WHERE gtin IS NOT NULL AND TRIM(COALESCE(link_url, '')) != '' ORDER BY id DESC").each do |item|
    gtin = DataManager.normalizza_gtin(item['gtin'])
    links[gtin] ||= { url: item['link_url'].to_s, fonte: 'item' } if gtin && link_yuka?(item['link_url'])
  end

  DB.execute(<<~SQL).each do |storico|
    SELECT sap.gtin, sa.link_url
    FROM storico_articolo_prodotti sap
    JOIN storico_articoli sa ON sa.id = sap.storico_articolo_id
    WHERE TRIM(COALESCE(sa.link_url, '')) != ''
    ORDER BY sap.ultimo_acquisto DESC
  SQL
    gtin = DataManager.normalizza_gtin(storico['gtin'])
    links[gtin] ||= { url: storico['link_url'].to_s, fonte: 'storico' } if gtin && link_yuka?(storico['link_url'])
  end

  links
end

# Quanti prodotti restituisce al massimo la ricerca nel catalogo (anche senza parametro limit).
LIMITE_RICERCA_PRODOTTI = 30

# Ricerca testuale nel catalogo: `prodotti` + preferiti dell'utente + archivio del gruppo/topic.
# Un prodotto presente in più fonti compare una volta sola (per GTIN; senza GTIN, per nome): vince la voce più
# completa, cioè quella con GTIN, e `preferito` dice se è tra i preferiti (la stella precede la descrizione).
def rank_ricerca_prodotto(testi, tokens)
  frase = tokens.join(' ')
  testi.map do |testo|
    if testo == frase then 0
    elsif testo.start_with?(frase) then 1
    elsif tokens.all? { |token| testo.include?(token) } then 2
    else 3   # trovato solo tramite un alias
    end
  end.min
end

def ricerca_catalogo(tokens, user_id:, gruppo_id:, topic_id:, limite:)
  yuka_links = link_yuka_per_gtin(user_id)
  # Si cerca nel nome del prodotto e anche nei suoi alias (descrizioni da scontrino, vecchi nomi).
  alias_per_gtin = DB.execute("SELECT gtin, alias FROM prodotto_alias").group_by { |r| r['gtin'] }
                     .transform_values { |righe| righe.map { |r| r['alias'] }.join(' ') }
  prodotti = DB.execute("SELECT gtin, descrizione, metadata_json FROM prodotti").to_h { |p| [p['gtin'], p] }
  voci = DataManager.voci_catalogo(tokens, user_id: user_id, gruppo_id: gruppo_id || 0, topic_id: topic_id)

  da_prodotti = prodotti.values.select do |p|
    testo = "#{normalizza_ricerca_prodotto(p['descrizione'])} #{alias_per_gtin[p['gtin']]}"
    tokens.all? { |token| testo.include?(token) }
  end.map { |p| p['gtin'] }
  gtins = (da_prodotti | voci.map { |v| v[:gtin] }.reject(&:empty?)).uniq
  proposte = DataManager.proposte_per_gtin(gtins, user_id: user_id, gruppo_id: gruppo_id || 0, topic_id: topic_id)
  preferiti = DataManager.preferiti_utente(user_id)
  gtin_preferiti = preferiti.filter_map { |f| DataManager.normalizza_gtin(f['gtin']) }.to_set

  voci_per_gtin = voci.group_by { |v| v[:gtin] }
  con_gtin = gtins.map do |gtin|
    prodotto = prodotti[gtin]
    proposta = proposte[gtin] || voci_per_gtin[gtin]&.first || {}
    descrizione = (prodotto && prodotto['descrizione']).to_s
    nome = proposta[:nome].to_s.empty? ? descrizione : proposta[:nome].to_s
    yuka = yuka_links[gtin]
    {
      gtin: gtin, descrizione: descrizione.empty? ? nome : descrizione, nome: nome,
      categoria_id: proposta[:categoria_id], categoria_nome: proposta[:categoria_nome].to_s,
      categoria_effimera: proposta[:categoria_effimera] == true,
      yuka_url: yuka && yuka[:url], yuka_source: yuka && yuka[:fonte],
      preferito: gtin_preferiti.include?(gtin),
      ha_scheda: prodotto ? !DataManager.metadati_openfood(prodotto['metadata_json']).nil? : false,
      rank: rank_ricerca_prodotto([normalizza_ricerca_prodotto(descrizione), normalizza_ricerca_prodotto(nome),
                                   "#{normalizza_ricerca_prodotto(descrizione)} #{alias_per_gtin[gtin]}"].reject(&:empty?), tokens)
    }
  end

  # Voci senza GTIN: una per nome (il preferito prima dell'archivio), solo se nessun prodotto con GTIN ha lo stesso nome.
  nomi_con_gtin = con_gtin.map { |v| normalizza_ricerca_prodotto(v[:nome]) }.to_set
  senza_gtin = voci.select { |v| v[:gtin].empty? }.group_by { |v| normalizza_ricerca_prodotto(v[:nome]) }
                   .reject { |nome, _| nomi_con_gtin.include?(nome) }.map do |nome, gruppo|
    gruppo = gruppo.sort_by { |v| v[:fonte] == :preferito ? 0 : 1 }
    con_categoria = gruppo.find { |v| !v[:categoria_nome].to_s.empty? } || gruppo.first
    link = gruppo.map { |v| v[:yuka_url] }.find { |url| link_yuka?(url) }
    {
      gtin: '', descrizione: gruppo.first[:nome], nome: gruppo.first[:nome],
      categoria_id: con_categoria[:categoria_id], categoria_nome: con_categoria[:categoria_nome].to_s,
      categoria_effimera: con_categoria[:categoria_effimera] == true,
      yuka_url: link, yuka_source: link && 'preferito',
      preferito: gruppo.any? { |v| v[:fonte] == :preferito }, ha_scheda: false,
      rank: rank_ricerca_prodotto([nome], tokens)
    }
  end

  (con_gtin + senza_gtin).sort_by { |v| [v[:rank], v[:preferito] ? 0 : 1, v[:nome].downcase] }.first(limite)
end

get '/prodotti' do
  query = params[:query].to_s.strip
  user_id = params[:user_id]&.to_i || 0
  gruppo_id = params[:gruppo_id]&.to_i
  topic_id = params[:topic_id]&.to_i || 0
  limite = params[:limit].to_s.empty? ? LIMITE_RICERCA_PRODOTTI : [[params[:limit].to_i, 1].max, LIMITE_RICERCA_PRODOTTI].min
  tokens = normalizza_ricerca_prodotto(query).split
  halt 400, { error: 'ricerca troppo breve' }.to_json if tokens.join.length < 2

  risultati = ricerca_catalogo(tokens, user_id: user_id, gruppo_id: gruppo_id, topic_id: topic_id, limite: limite)

  # Articolo ATTIVO (non cancellato, non già comprato) nella lista di destinazione: per GTIN, o per nome se manca il GTIN.
  attivi = gruppo_id.nil? ? [] : DB.execute(
    "SELECT id, gtin, nome FROM items WHERE gruppo_id = ? AND topic_id = ? AND deleted = 0 AND COALESCE(comprato, '') = '' ORDER BY id",
    [gruppo_id, topic_id]
  )
  per_gtin = attivi.reject { |i| i['gtin'].to_s.empty? }.to_h { |i| [i['gtin'], i['id']] }
  per_nome = attivi.to_h { |i| [normalizza_ricerca_prodotto(i['nome'].to_s.split('&', 2).first), i['id']] }

  risultati.map do |v|
    item_id = v[:gtin].empty? ? per_nome[normalizza_ricerca_prodotto(v[:nome])] : per_gtin[v[:gtin]]
    v.except(:rank).merge(in_lista: !item_id.nil?, item_id: item_id)
  end.to_json
end

get '/prodotti/:barcode/anteprima' do
  product_scan_enabled = DB.get_first_value(
    "SELECT value FROM config WHERE key = ?",
    ['product_scan_enabled']
  ).to_s.strip.downcase
  halt 404, { error: 'funzione non disponibile' }.to_json if product_scan_enabled == 'false'

  barcode = params[:barcode].to_s
  halt 400, { error: 'barcode non valido' }.to_json unless barcode.match?(/\A\d{8,14}\z/)

  user_agent = DataManager.user_agent_openfood
  halt 503, { error: 'open_food_facts_user_agent non configurato' }.to_json if user_agent.empty?

  cached = DataManager.scheda_prodotto(barcode)
  force_refresh = params[:force_refresh].to_s == 'true'
  stale = DataManager.scheda_prodotto_scaduta?(barcode)

  if cached && !force_refresh
    if stale
      Thread.new do
        product = OpenFoodFactsClient.lookup(barcode, user_agent: user_agent)
        if product
          DataManager.salva_scheda_prodotto(product)
        end
      rescue StandardError => e
        warn "[OFF_CACHE] Aggiornamento #{barcode} fallito: #{e.message}"
      end
    end
    return cached.to_json
  end

  product = OpenFoodFactsClient.lookup(barcode, user_agent: user_agent)
  unless product
    return cached.to_json if cached
    halt 404, { found: false, barcode: barcode }.to_json
  end

  DataManager.salva_scheda_prodotto(product).to_json
end

get '/gruppi' do
  user_id = params[:user_id]&.to_i
  token = telegram_token_attivo
  bot_client = nil
  if user_id && user_id != 0 && token
    bot_client = Telegram::Bot::Client.new(token)
    DataManager.sincronizza_memberships_telegram(user_id, bot_client.api)
  end

  rows = if user_id && user_id != 0
    DataManager.prendi_gruppi_accessibili(user_id)
  else
    DB.execute("SELECT id, nome, chat_id, notifiche_operazioni FROM gruppi ORDER BY nome")
  end

  # Sincronizzazione on-demand con Telegram se disponibile token bot
  if token && !rows.empty?
    bot_client ||= Telegram::Bot::Client.new(token)
    rows.each do |r|
      c_id = r['chat_id']
      next unless c_id && c_id.to_i < 0

      begin
        chat_info = bot_client.api.get_chat(chat_id: c_id)
        nuovo_titolo = chat_info.title.to_s.strip
        if !nuovo_titolo.empty? && nuovo_titolo != r['nome'].to_s.strip
          DataManager.sincronizza_nome_gruppo(c_id, nuovo_titolo)
          r['nome'] = nuovo_titolo
        end
      rescue => e
        # Ignora errori di rete o permessi chat verso Telegram
      end
    end
  end

  result = rows.map do |r|
    {
      id: r['id'],
      # il segno distingue, nella PWA collegata anche ad Altervista, la via A51 da quella diretta
      nome: Ponte.esterno?(r['id']) ? "#{r['nome']} \u2601\uFE0F" : r['nome'],
      chat_id: r['chat_id'],
      notifiche_operazioni: r['notifiche_operazioni'].to_i != 0
    }
  end
  # Lista Personale: virtuale, per ogni utente filtra i propri articoli
  ([{ id: 0, nome: 'Lista Personale', chat_id: nil, notifiche_operazioni: nil }] + result).to_json
end

patch '/gruppi/:id/notifiche' do
  body = json_body
  gruppo_id = params[:id].to_i
  user_id = body['user_id']&.to_i || 0
  abilitate = body['abilitate'] == true
  gruppo = DB.get_first_row("SELECT id, chat_id FROM gruppi WHERE id = ?", [gruppo_id])

  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0
  halt 404, { error: 'gruppo non trovato' }.to_json unless gruppo
  halt 403, { error: 'accesso negato' }.to_json unless DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)

  token = telegram_token_attivo
  halt 503, { error: 'token Telegram non configurato' }.to_json unless token
  bot = Telegram::Bot::Client.new(token)
  halt 403, { error: 'solo un amministratore può modificare le notifiche' }.to_json unless
    GroupManager.admin_del_gruppo?(bot, gruppo['chat_id'], user_id)

  GroupManager.imposta_notifiche_operazioni(gruppo_id, abilitate)
  { ok: true, notifiche_operazioni: abilitate }.to_json
end

get '/topics' do
  gruppo_id = params[:gruppo_id]&.to_i
  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  # Lista Personale: nessun topic reale, solo voce fittizia
  if gruppo_id == 0
    return [{ topic_id: 0, nome: 'Personale' }].to_json
  end

  chat_id = DB.get_first_value("SELECT chat_id FROM gruppi WHERE id = ?", [gruppo_id])
  rows = DB.execute(
    "SELECT topic_id, nome FROM topics WHERE chat_id = ? ORDER BY nome",
    [chat_id]
  )
  risultato = rows.map { |r| { topic_id: r['topic_id'], nome: r['nome'] } }
  # Aggiungi Principale solo se topic_id=0 non è già nel DB (potrebbe avere un nome diverso)
  unless risultato.any? { |r| r[:topic_id] == 0 }
    risultato = [{ topic_id: 0, nome: 'Principale' }] + risultato
  end
  risultato.to_json
end

get '/lista' do
  gruppo_id = params[:gruppo_id]&.to_i
  topic_id  = params[:topic_id]&.to_i || 0
  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  # Lista Personale: mostra solo i propri articoli
  user_id_q = params[:user_id]&.to_i || 0
  items = (gruppo_id == 0 && user_id_q != 0) \
    ? Lista.personale(user_id_q) \
    : Lista.tutti(gruppo_id, topic_id)
  DataManager.annota_oggi(items)

  # Recupera i metadati dell'ultima foto senza trasferire alcuna immagine.
  item_ids = items.map { |i| i['id'] }
  foto_per_item = if item_ids.any?
    ph = item_ids.map { '?' }.join(',')
    DB.execute(<<~SQL, item_ids).each_with_object({}) do |foto, result|
      SELECT immagini.item_id, immagini.file_id, immagini.file_unique_id, immagini.creato_il
      FROM item_images immagini
      INNER JOIN (
        SELECT item_id, MAX(id) AS id
        FROM item_images
        WHERE item_id IN (#{ph})
        GROUP BY item_id
      ) ultima ON ultima.id = immagini.id
    SQL
      result[foto['item_id']] = foto
    end
  else
    {}
  end

  ax_user = Ospiti.trova('AX')
  items.map do |i|
    parsed = DataManager.parse_nome_categoria(i['nome'].to_s, i['categoria_id'], i['categoria_id'], i['gruppo_id'], i['topic_id'])
    nome_ritornato = parsed[:nome].to_s.strip
    nome_ritornato = i['nome'].to_s.strip if nome_ritornato.empty?
    categoria_ritornata = parsed[:categoria_nome].to_s.strip
    categoria_ritornata = i['categoria_nome'].to_s.strip if categoria_ritornata.empty?

    foto = foto_per_item[i['id']]
    {
      id:            i['id'],
      gruppo_id:     i['gruppo_id'],
      topic_id:      i['topic_id'],
      nome:          nome_ritornato,
      gtin:          i['gtin'].to_s,
      **campi_link(i['link_url']),
      categoria_id:  i['categoria_id']&.to_i,
      categoria_nome: categoria_ritornata,
      comprato:      i['comprato'].to_s.empty? ? '' : i['buyer_initials'].to_s,
      buyer_initials: i['buyer_initials'].to_s,
      creato_da:     i['creato_da'],
      user_initials: i['user_initials'].to_s,
      ax:            Lista.stato_ax(i, ax_user),
      creato_il:     i['creato_il'],
      deleted:       i['deleted'].to_i == 1,
      disponibile:   i['disponibile'].to_i != 0,
      oggi:          i['oggi'].to_i == 1,
      has_foto:      !foto.nil?,
      picture_id:    foto && foto['file_id'],
      picture_date:  foto && foto['creato_il'],
      picture_file_name: foto && foto['file_unique_id']
    }
  end.to_json
end

get '/categorie' do
  gruppo_id = params[:gruppo_id]&.to_i
  topic_id  = params[:topic_id]&.to_i || 0
  user_id   = params[:user_id]&.to_i || 0

  categorie = if gruppo_id && gruppo_id != 0
    DataManager.categorie_assegnabili(gruppo_id, topic_id, user_id)
  elsif topic_id && topic_id != 0
    DataManager.categorie_assegnabili(nil, topic_id, user_id)
  else
    DataManager.categorie_assegnabili(nil, nil, user_id)
  end

  categorie.map { |r| { id: r[:id].to_i, nome: r[:nome].to_s, effimera: !!r[:effimera] } }.to_json
end

get '/modelli' do
  gruppo_id = params[:gruppo_id]&.to_i
  topic_id  = params[:topic_id]&.to_i || 0
  user_id   = params[:user_id]&.to_i || 0

  rows = ListaModello.disponibili(gruppo_id, topic_id, user_id)
  rows.map do |r|
    items = begin
      JSON.parse(r['items_raw'].to_s)
    rescue JSON::ParserError
      []
    end
    {
      id: r['id'].to_i,
      nome: r['nome'].to_s,
      items: items,
      creato_da: r['creato_da'].to_i
    }
  end.to_json
end

post '/modelli' do
  body = json_body
  gruppo_id = body['gruppo_id']&.to_i
  topic_id  = body['topic_id']&.to_i || 0
  user_id   = body['user_id']&.to_i || 0
  nome      = body['nome'].to_s.strip
  items     = Array(body['items']).map(&:to_s).reject(&:empty?)

  halt 400, { error: 'nome mancante' }.to_json if nome.empty?
  halt 400, { error: 'items mancanti' }.to_json if items.empty?

  if gruppo_id && gruppo_id != 0
    halt 403, { error: 'accesso negato' }.to_json unless DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
  end

  result = ListaModello.aggiorna(gruppo_id, topic_id, user_id, nome, items)
  if result[:status] == :aggiornato
    status 200
  elsif result[:status] == :non_trovato
    result = ListaModello.crea(gruppo_id, topic_id, user_id, nome, items)
    status 201 if result[:status] == :creato
  elsif result[:status] == :non_autorizzato
    status 403
  end
  status 409 if result[:status] == :duplicato
  status 400 if result[:status] == :errore
  { ok: %i[creato aggiornato].include?(result[:status]), status: result[:status], id: result[:id] }.to_json
end

delete '/modelli/:id' do
  modello_id = params[:id].to_i
  user_id = params[:user_id]&.to_i || 0
  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0
  ok = ListaModello.elimina(modello_id, user_id)
  halt 403, { error: 'accesso negato' }.to_json unless ok
  { ok: true }.to_json
end

put '/modelli/:id' do
  body = json_body
  modello_id = params[:id].to_i
  user_id = body['user_id']&.to_i || 0
  nome     = body['nome'].to_s.strip
  items    = Array(body['items']).map(&:to_s).reject(&:empty?)

  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0
  halt 400, { error: 'nome mancante' }.to_json if nome.empty?
  halt 400, { error: 'items mancanti' }.to_json if items.empty?

  result = ListaModello.modifica(modello_id, user_id, nome, items)
  case result[:status]
  when :aggiornato then status 200
  when :non_trovato then status 404
  when :non_autorizzato then status 403
  when :duplicato then status 409
  else status 400
  end
  { ok: result[:status] == :aggiornato, status: result[:status], messaggio: result[:messaggio] }.to_json
end

post '/modelli/:id/richiama' do
  body = json_body
  gruppo_id = body['gruppo_id']&.to_i
  topic_id  = body['topic_id']&.to_i || 0
  user_id   = body['user_id']&.to_i || 0
  halt 400, { error: 'gruppo_id mancante' }.to_json if gruppo_id.nil?

  risultato = ListaModello.richiama(params[:id], gruppo_id, user_id, topic_id)
  halt 404, { error: 'modello non trovato' }.to_json if risultato.nil?
  { ok: true, ids: risultato[:ids] }.to_json
end

get '/utente/config/preferiti' do
  user_id = params[:user_id]&.to_i || 0
  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0

  config = DB.get_first_row(
    "SELECT link_url FROM items WHERE gruppo_id = 0 AND topic_id = 0 AND creato_da = ? AND nome = ? AND deleted = 0 ORDER BY id DESC LIMIT 1",
    [user_id, CONFIG_PREFERITI_NOME]
  )
  halt 404, { error: 'backup preferiti non trovato' }.to_json unless config

  backup = JSON.parse(config['link_url'].to_s)
  halt 422, { error: 'backup preferiti non valido' }.to_json unless backup['kind'] == 'favorites-backup'
  backup.to_json
rescue JSON::ParserError
  halt 422, { error: 'backup preferiti non valido' }.to_json
end

put '/utente/config/preferiti' do
  body = json_body
  user_id = body['user_id']&.to_i || 0
  backup = body['backup']
  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0
  halt 400, { error: 'backup preferiti non valido' }.to_json unless backup.is_a?(Hash) && backup['kind'] == 'favorites-backup' && backup['schemaVersion'].to_i == 1 && backup['favorites'].is_a?(Array)
  halt 403, { error: 'backup non associato all utente' }.to_json unless backup['userId'].to_i == user_id

  existing = DB.get_first_row(
    "SELECT id, link_url FROM items WHERE gruppo_id = 0 AND topic_id = 0 AND creato_da = ? AND nome = ? ORDER BY id DESC LIMIT 1",
    [user_id, CONFIG_PREFERITI_NOME]
  )
  salvato = begin
    existing && JSON.parse(existing['link_url'].to_s)
  rescue JSON::ParserError
    nil
  end
  backup, integrati = DataManager.integra_backup_preferiti(backup, salvato)
  payload = JSON.generate(backup)
  if existing
    DB.execute("UPDATE items SET link_url = ?, deleted = 0, comprato = '', disponibile = 1 WHERE id = ?", [payload, existing['id']])
  else
    DB.execute("INSERT INTO items (gruppo_id, topic_id, creato_da, nome, link_url) VALUES (0, 0, ?, ?, ?)", [user_id, CONFIG_PREFERITI_NOME, payload])
  end

  { ok: true, last_backup_at: backup['lastBackupAt'], integrati: integrati }.to_json
end

post '/lista' do
  body      = json_body
  gruppo_id = body['gruppo_id']&.to_i
  topic_id  = body['topic_id']&.to_i || 0
  testo     = body['nome'].to_s.strip
  items     = body['items']
  items = items.map { |item| item.to_s.strip }.reject(&:empty?) if items.is_a?(Array)
  categoria_effimera = body['categoria_effimera'].to_s.strip
  link_url  = body['link_url'].to_s.strip
  split_items = body.key?('split_items') ? !!body['split_items'] : true
  categoria_id = body['categoria_id']&.to_i
  gtin = body['gtin'].to_s.strip
  split_items = false unless gtin.empty?
  picture_id = body['picture_id'].to_s.strip
  picture_file_name = body['picture_file_name'].to_s.strip
  foto_url  = body['foto_url'].to_s.strip
  user_id   = body['user_id']&.to_i || 0
  # avviso: testo mandato al gruppo al posto del solito "X ha aggiunto: ..." (stringa vuota = nessun avviso).
  # Lo usano le importazioni automatiche (es. lista Alexa); senza il campo l'avviso resta quello di sempre.
  avviso_scelto = body['avviso'].is_a?(String) ? body['avviso'].strip : nil

  halt 400, { error: 'items non validi' }.to_json unless items.nil? || items.is_a?(Array)
  halt 400, { error: 'parametri mancanti' }.to_json if gruppo_id.nil? || (testo.empty? && !items.is_a?(Array))
  halt 400, { error: 'items non validi' }.to_json if items.is_a?(Array) && (items.empty? || items.size > 100)
  categoria_effimera_non_valida = categoria_effimera.length > 100 || categoria_effimera.match?(/[&\r\n]/)
  halt 400, { error: 'categoria effimera non valida' }.to_json if categoria_effimera_non_valida
  halt 400, { error: 'gtin non valido' }.to_json if !gtin.empty? && DataManager.normalizza_gtin(gtin).nil?
  if gruppo_id != 0
    consentito = DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
    halt 403, { error: 'accesso negato' }.to_json unless consentito
  end

  negozio = completa_da_negozio(testo, link_url) if items.nil? && foto_url.empty? && picture_id.empty?
  if negozio
    testo, link_url, foto_url = negozio.values_at(:nome, :link_url, :foto_url)
    gtin = negozio[:gtin] if gtin.empty?
    split_items = false
  end

  items_payload = items || testo
  if items && !categoria_effimera.empty?
    items_payload = items.map { |item| "#{item} & #{categoria_effimera}" }
  end

  ultimo_id_prima = DB.get_first_value("SELECT COALESCE(MAX(id), 0) FROM items").to_i
  item_ids = DataManager.aggiungi_articoli(
    gruppo_id: gruppo_id,
    user_id: user_id,
    items_text: items_payload,
    topic_id: topic_id,
    link_url: link_url,
    gtin: gtin,
    split_items: split_items,
    categoria_id: categoria_id
  )

  if !picture_id.empty? && !picture_file_name.empty?
    item_ids.each do |item_id|
      DataManager.salva_foto_articolo(item_id, picture_id, picture_file_name)
    end
  end

  # la foto letta dal server non si aggiunge a chi ne ha già una (riaggiunta di un articolo in lista)
  senza_foto = negozio ? item_ids.reject { |id| DB.get_first_value("SELECT 1 FROM item_images WHERE item_id = ?", [id]) } : item_ids
  foto_allegata = allega_foto_da_url(senza_foto, user_id, foto_url)

  if gruppo_id != 0 && user_id != 0 && avviso_scelto != ''
    nome_utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || 'Utente'
    descrizione = if items
      CGI.escapeHTML("#{item_ids.size} ingredienti#{categoria_effimera.empty? ? '' : " per #{categoria_effimera}"}")
    else
      testo
    end
    notifica_gruppo(gruppo_id, topic_id, avviso_scelto ? CGI.escapeHTML(avviso_scelto) : "\u2795 <b>#{nome_utente}</b> ha aggiunto: #{descrizione}")
  end

  status 201
  # esistenti: articoli già in lista (stesso nome o stesso GTIN) che sono stati completati invece di duplicarli
  { ok: true, item_ids: item_ids, esistenti: item_ids.select { |id| id <= ultimo_id_prima }, foto: foto_allegata }.to_json
end

PROMEMORIA_RIGA_SALVATAGGIO = "\u{1F4F2} Tocca \u{1F4C4} qui sopra e premi Salva."

# Invia al gruppo/topic un promemoria .ics (evento una tantum) con messaggio di accompagnamento.
# gruppo_id 0 = Lista Personale: il file va in chat privata a chi lo crea.
post '/promemoria' do
  body      = json_body
  gruppo_id = body['gruppo_id']&.to_i
  topic_id  = body['topic_id']&.to_i || 0
  user_id   = body['user_id']&.to_i || 0
  titolo    = body['titolo'].to_s.strip
  messaggio = body['messaggio'].to_s.strip

  halt 400, { error: 'parametri mancanti' }.to_json if gruppo_id.nil? || user_id == 0
  halt 400, { error: 'titolo troppo lungo' }.to_json if titolo.length > 100
  halt 400, { error: 'messaggio troppo lungo' }.to_json if messaggio.length > 500
  halt 400, { error: 'luogo troppo lungo' }.to_json if body['luogo'].to_s.length > 200
  halt 400, { error: 'descrizione troppo lunga' }.to_json if body['descrizione'].to_s.length > 2000
  if gruppo_id != 0
    halt 403, { error: 'accesso negato' }.to_json unless DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
  end

  unita_minuti = { 'ore' => 60, 'giorni' => 1440 }
  preavviso = body['preavviso'].to_i
  moltiplicatore = unita_minuti[body['preavviso_unita'].to_s]
  halt 400, { error: 'unità di preavviso non valida' }.to_json if preavviso > 0 && moltiplicatore.nil?

  begin
    ics = PromemoriaIcs.genera(
      titolo: titolo,
      inizio: body['inizio'],
      luogo: body['luogo'],
      descrizione: body['descrizione'],
      preavviso_minuti: preavviso * moltiplicatore.to_i
    )
  rescue PromemoriaIcs::Error => e
    halt 400, { error: e.message }.to_json
  end

  token = telegram_token_attivo
  halt 503, { error: 'token Telegram non configurato' }.to_json unless token

  chat_id = gruppo_id == 0 ? user_id : DataManager.get_real_chat_id(gruppo_id)
  halt 404, { error: 'gruppo non trovato' }.to_json unless chat_id

  nome_utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || 'Utente'
  didascalia = ["\u{1F4C5} <b>#{CGI.escapeHTML(titolo)}</b>"]
  didascalia << CGI.escapeHTML(messaggio) unless messaggio.empty?
  didascalia << "Creato da #{CGI.escapeHTML(nome_utente)}"
  didascalia << PROMEMORIA_RIGA_SALVATAGGIO

  payload = {
    chat_id: chat_id,
    document: Faraday::UploadIO.new(StringIO.new(ics), 'text/calendar', PromemoriaIcs.nome_file(titolo)),
    caption: didascalia.join("\n\n"),
    parse_mode: 'HTML'
  }
  payload[:message_thread_id] = topic_id if gruppo_id != 0 && topic_id != 0

  begin
    Telegram::Bot::Client.new(token).api.send_document(**payload)
  rescue Telegram::Bot::Exceptions::ResponseError => e
    halt 502, { error: "Invio Telegram fallito: #{e.message}" }.to_json
  end

  status 201
  { ok: true }.to_json
end

def recipe_preview_response
  body = json_body
  url = body['url'].to_s.strip
  halt 400, { error: 'url mancante' }.to_json if url.empty?

  anteprima = RecipeImporter.preview(url)
  # i negozi a volte danno un codice interno al posto dell'EAN: senza GTIN valido il prodotto entra comunque, senza barcode
  anteprima[:gtin] = DataManager.normalizza_gtin(anteprima[:gtin]).to_s if anteprima[:kind] == 'product'
  anteprima.to_json
rescue RecipeImporter::Error => e
  halt 422, { error: e.message }.to_json
end

post '/import/recipe/preview' do
  recipe_preview_response
end

post '/import/monsieur-cuisine/preview' do
  recipe_preview_response
end

patch '/lista/:id/prodotto' do
  item_id = params[:id].to_i
  body = json_body
  gruppo_id = body['gruppo_id']&.to_i
  user_id = body['user_id']&.to_i || 0
  gtin = DataManager.normalizza_gtin(body['gtin'])
  halt 400, { error: 'parametri mancanti' }.to_json if gruppo_id.nil? || gtin.nil?

  item = DB.get_first_row("SELECT id, nome FROM items WHERE id = ? AND gruppo_id = ?", [item_id, gruppo_id])
  halt 404, { error: 'item non trovato' }.to_json unless item
  if gruppo_id != 0
    halt 403, { error: 'accesso negato' }.to_json unless DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
  end

  imposta_gtin(item_id, gtin, item['nome'])
  { ok: true, gtin: gtin }.to_json
end

patch '/lista/:id/toggle' do
  item_id   = params[:id].to_i
  body      = json_body
  gruppo_id = body['gruppo_id']&.to_i
  user_id   = body['user_id']&.to_i || 0

  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  voluto = [true, false].include?(body['comprato']) ? body['comprato'] : nil
  altro = Lista.gia_preso_da(gruppo_id, item_id, user_id) if voluto
  result = Lista.toggle_comprato(gruppo_id, item_id, user_id, voluto)
  halt 404, { error: 'item non trovato' }.to_json if result.nil?
  { comprato: result.to_s, gia_preso: altro }.compact.to_json
end

# Voci di Alexa: tap sulle iniziali AX per intestarsele, secondo tap per restituirle.
patch '/lista/:id/autore' do
  body    = json_body
  user_id = body['user_id']&.to_i || 0
  item    = item_accessibile!(params[:id].to_i, user_id)
  halt 400, { error: 'prendi mancante' }.to_json unless [true, false].include?(body['prendi'])

  autore = Lista.cambia_autore_ax(item['id'], user_id, body['prendi'], Ospiti.trova('AX'))
  halt 422, { error: 'non è una voce di Alexa' }.to_json if autore.nil?

  gia_preso = Lista.iniziali_acquirente(autore) if body['prendi'] && autore != user_id
  { ok: true, creato_da: autore, gia_preso: gia_preso }.compact.to_json
end

# Sposta articoli in un'unica lista (gruppo:topic). Valida tutto prima di muovere, poi sposta in transazione.
# Per gli utenti non esiste lo "spostamento": un solo messaggio "eliminato" per ogni lista di partenza e
# uno "aggiunto" per quella di arrivo, con i nomi separati da virgola (come l'immissione multipla).
def sposta_articoli!(item_ids, user_id, target_gruppo_id, topic_id)
  halt 400, { error: 'topic_id mancante' }.to_json if topic_id.nil?
  halt 400, { error: 'gruppo_id mancante' }.to_json if target_gruppo_id.nil?
  ids = Array(item_ids).map(&:to_i).uniq.reject(&:zero?)
  halt 400, { error: 'items non validi' }.to_json if ids.empty? || ids.size > 100

  items = ids.map { |id| item_accessibile!(id, user_id) }

  if target_gruppo_id == 0
    halt 400, { error: 'La lista personale usa topic_id 0' }.to_json unless topic_id == 0
    halt 403, { error: 'accesso negato alla lista personale' }.to_json unless items.all? { |i| i['creato_da'].to_i == user_id.to_i }
  else
    halt 404, { error: 'gruppo di destinazione non trovato' }.to_json unless DB.get_first_value("SELECT 1 FROM gruppi WHERE id = ?", [target_gruppo_id])
    halt 403, { error: 'accesso negato al gruppo di destinazione' }.to_json unless DataManager.utente_ha_accesso_al_gruppo?(user_id, target_gruppo_id)

    if topic_id != 0
      chat_id = DB.get_first_value("SELECT chat_id FROM gruppi WHERE id = ?", [target_gruppo_id])
      topic_valido = DB.get_first_value(
        "SELECT 1 FROM topics WHERE chat_id = ? AND topic_id = ?",
        [chat_id, topic_id]
      )
      halt 404, { error: 'topic non trovato' }.to_json unless topic_valido
    end
  end

  da_spostare = items.reject { |i| i['gruppo_id'].to_i == target_gruppo_id && i['topic_id'].to_i == topic_id }
  return 0 if da_spostare.empty?

  halt 404, { error: 'item non trovato' }.to_json unless Lista.sposta_topic_multipla(da_spostare.map { |i| i['id'] }, target_gruppo_id, topic_id) == da_spostare.size

  utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || 'Utente'
  da_spostare.group_by { |i| [i['gruppo_id'].to_i, i['topic_id'].to_i] }.each do |(gruppo, topic), gruppo_items|
    notifica_gruppo(gruppo, topic, DataManager.build_item_action_message(utente, gruppo_items.map { |i| i['nome'] }.join(', '), 'soft_delete'))
  end
  notifica_gruppo(target_gruppo_id, topic_id, DataManager.build_item_action_message(utente, da_spostare.map { |i| i['nome'] }.join(', '), 'aggiunto'))
  da_spostare.size
end

# Rotta specifica PRIMA di quella parametrica /lista/:id
patch '/lista/sposta' do
  body = json_body
  sposta_articoli!(body['item_ids'], body['user_id']&.to_i || 0, body['gruppo_id']&.to_i, body['topic_id']&.to_i)
  { ok: true, gruppo_id: body['gruppo_id'].to_i, topic_id: body['topic_id'].to_i }.to_json
end

patch '/lista/:id' do
  item_id = params[:id].to_i
  body = json_body
  user_id = body['user_id']&.to_i || 0
  nome_in = body['nome'].to_s.strip
  categoria_id = body['categoria_id']
  halt 400, { error: 'nome mancante' }.to_json if nome_in.empty?

  item = item_accessibile!(item_id, user_id)
  parsed = DataManager.parse_nome_categoria(nome_in, categoria_id, item['categoria_id'], item['gruppo_id'], item['topic_id'])
  nome_finale = parsed[:nome_db] || parsed[:nome].to_s.strip
  categoria_finale = parsed[:categoria_id]

  halt 400, { error: 'nome mancante dopo parsing' }.to_json if nome_finale.empty?
  halt 404, { error: 'item non trovato' }.to_json unless Lista.modifica_nome(item_id, nome_finale)

  # dati ricavati da un link di negozio (barcode e foto); un barcode non valido si ignora
  gtin = DataManager.normalizza_gtin(body['gtin'])
  imposta_gtin(item_id, gtin, nome_finale) if gtin
  foto_allegata = allega_foto_da_url([item_id], user_id, body['foto_url'].to_s.strip)

  if categoria_finale
    categoria = DB.get_first_row("SELECT id FROM categorie WHERE id = ?", [categoria_finale.to_i])
    Lista.aggiorna_categoria(item_id, categoria_finale.to_i) if categoria
  else
    Lista.aggiorna_categoria(item_id, nil)
  end

  if item['gruppo_id'].to_i != 0
    utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || 'Utente'
    vecchia_categoria = item['categoria_id'] ? DB.get_first_value("SELECT nome FROM categorie WHERE id = ?", [item['categoria_id']]) : nil
    nuova_categoria = categoria_finale && categoria_finale.to_i > 0 ? DB.get_first_value("SELECT nome FROM categorie WHERE id = ?", [categoria_finale.to_i]) : nil

    notifica_gruppo(
      item['gruppo_id'], item['topic_id'],
      DataManager.build_item_edit_message(utente, nome_finale, item['nome'].to_s, nome_finale, vecchia_categoria, nuova_categoria)
    )
  end

  { ok: true, nome: nome_finale, gtin: gtin, foto: foto_allegata }.to_json
end

patch '/lista/:id/topic' do
  body = json_body
  topic_id = body['topic_id']&.to_i
  gruppo_id = body['gruppo_id']&.to_i
  sposta_articoli!([params[:id]], body['user_id']&.to_i || 0, gruppo_id, topic_id)
  { ok: true, gruppo_id: gruppo_id, topic_id: topic_id }.to_json
end

# Rotta specifica PRIMA di quella parametrica per evitare conflitti
post '/cron/cronoscopetta' do
  # Solo dall'A51 stesso: nessun token da custodire nello script, e da fuori non si può far scattare.
  halt 401, { error: 'Unauthorized' }.to_json unless richiesta_locale?

  eseguiti = esegui_cronoscopetta
  { ok: true, eseguiti: eseguiti, trigger: 'cronoscopetta' }.to_json
end

delete '/lista/comprati' do
  gruppo_id = params[:gruppo_id]&.to_i
  topic_id  = params[:topic_id]&.to_i || 0
  user_id   = params[:user_id]&.to_i  || 0
  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  acquistati = if gruppo_id == 0 && user_id != 0
    DB.execute(
      "SELECT id, nome, categoria_id FROM items WHERE gruppo_id=0 AND topic_id=? AND comprato!='' AND creato_da=?",
      [topic_id, user_id]
    )
  else
    DB.execute(
      "SELECT id, nome, categoria_id FROM items WHERE gruppo_id=? AND topic_id=? AND comprato!=''",
      [gruppo_id, topic_id]
    )
  end

  cancellati = if gruppo_id == 0 && user_id != 0
    DB.execute(
      "SELECT id, nome, categoria_id FROM items WHERE gruppo_id=0 AND topic_id=? AND deleted = 1 AND creato_da=?",
      [topic_id, user_id]
    )
  else
    DB.execute(
      "SELECT id, nome, categoria_id FROM items WHERE gruppo_id=? AND topic_id=? AND deleted = 1",
      [gruppo_id, topic_id]
    )
  end

  # Lista Personale: scopetta solo i propri articoli comprati
  mantenuti = if gruppo_id == 0 && user_id != 0
    DB.execute(
      "SELECT nome, categoria_id FROM items WHERE gruppo_id = 0 AND topic_id = ? AND creato_da = ? AND deleted = 0 AND TRIM(COALESCE(comprato, '')) = '' AND COALESCE(disponibile, 1) = 0 ORDER BY id",
      [topic_id, user_id]
    ).map { |item| DataManager.etichetta_scopetta(item, gruppo_id, topic_id) }
  else
    DB.execute(
      "SELECT nome, categoria_id FROM items WHERE gruppo_id = ? AND topic_id = ? AND deleted = 0 AND TRIM(COALESCE(comprato, '')) = '' AND COALESCE(disponibile, 1) = 0 ORDER BY id",
      [gruppo_id, topic_id]
    ).map { |item| DataManager.etichetta_scopetta(item, gruppo_id, topic_id) }
  end

  rimossi = if gruppo_id == 0 && user_id != 0
    target = (acquistati + cancellati).map { |r| r['id'] }
    target.any? ? DataManager.esegui_scopetta(0, topic_id, target) : 0
  else
    DataManager.esegui_scopetta(gruppo_id, topic_id)
  end

  if rimossi > 0
    notifica_scopetta(
      gruppo_id,
      topic_id,
      user_id,
      comprati: acquistati.map { |item| DataManager.etichetta_scopetta(item, gruppo_id, topic_id) },
      cancellati: cancellati.map { |item| DataManager.etichetta_scopetta(item, gruppo_id, topic_id) },
      mantenuti: mantenuti,
      force: gruppo_id != 0 && user_id != 0
    )
  end

  { ok: true, rimossi: rimossi }.to_json
end

# Superscopetta: cancella in ogni gruppo gli articoli marcati dall'utente
delete '/lista/comprati/ovunque' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0

  da_rimuovere = DataManager.articoli_da_superscopetta(user_id, false)
  halt 200, { ok: true, rimossi: 0 }.to_json if da_rimuovere.empty?

  # Raggruppa per (gruppo_id, topic_id) e chiama esegui_scopetta per ognuno
  per_gruppo = da_rimuovere.group_by { |i| [i['gruppo_id'], i['topic_id']] }
  rimossi = per_gruppo.sum do |(g_id, t_id), items|
    ids = items.map { |i| i['id'] }
    eliminati = DataManager.esegui_scopetta(g_id, t_id, ids)
    if eliminati > 0
      comprati = items.select { |i| i['comprato'].to_s.strip != '' }.map { |item| DataManager.etichetta_scopetta(item, g_id, t_id) }
      cancellati = items.reject { |i| i['comprato'].to_s.strip != '' }.map { |item| DataManager.etichetta_scopetta(item, g_id, t_id) }
      notifica_scopetta(g_id, t_id, user_id, comprati: comprati, cancellati: cancellati)
    end
    eliminati
  end

  { ok: true, rimossi: rimossi }.to_json
end

get '/storico/acquisti' do
  gruppo_id = params[:gruppo_id]&.to_i
  topic_id  = params[:topic_id]&.to_i || 0
  limite    = [[params[:limite].to_i, 1].max, 50].min
  limite    = 20 if params[:limite].nil?
  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  acquisti = StoricoManager.ultimi_acquisti(gruppo_id, topic_id, limite)
  storico_ids = acquisti.map { |acquisto| acquisto['id'] }
  prodotti_per_storico = if storico_ids.empty?
    {}
  else
    placeholders = storico_ids.map { '?' }.join(',')
    DB.execute(<<~SQL, storico_ids).group_by { |prodotto| prodotto['storico_articolo_id'] }
      SELECT sap.storico_articolo_id, sap.gtin, sap.utilizzi, sap.acquisti_confermati,
             sap.ultimo_utilizzo, sap.ultimo_acquisto, p.descrizione
      FROM storico_articolo_prodotti sap
      JOIN prodotti p ON p.gtin = sap.gtin
      WHERE sap.storico_articolo_id IN (#{placeholders})
      ORDER BY sap.ultimo_acquisto DESC, sap.acquisti_confermati DESC
    SQL
  end

  acquisti.map { |acquisto|
    categoria = DataManager.categoria_da_storico(acquisto, gruppo_id, topic_id)
    {
      id:           acquisto['id'],
      nome:         acquisto['nome'],
      nome_display: categoria[:nome],
      link_url:     acquisto['link_url'],
      categoria_id: categoria[:categoria_id],
      categoria_nome: categoria[:categoria_nome],
      categoria_effimera: categoria[:effimera],
      creatore:     acquisto['creato_da'] ? acquisto['creatore'] : nil,
      acquirente:   acquisto['comprato_da'] ? acquisto['acquirente'] : nil,
      updated_at:   acquisto['updated_at'],
      conteggio:    acquisto['conteggio'],
      prodotti:     Array(prodotti_per_storico[acquisto['id']]).map { |prodotto|
        {
          gtin: prodotto['gtin'],
          descrizione: prodotto['descrizione'].to_s,
          utilizzi: prodotto['utilizzi'].to_i,
          acquisti_confermati: prodotto['acquisti_confermati'].to_i,
          ultimo_acquisto: prodotto['ultimo_acquisto']
        }
      },
      in_lista:     !acquisto['in_lista'].nil?
    }
  }.to_json
end

# Unisce articoli doppi della stessa lista (anteprima: true = solo il risultato previsto)
post '/lista/unisci' do
  body = json_body
  gruppo_id = body['gruppo_id']&.to_i
  user_id = body['user_id']&.to_i || 0
  ids = Array(body['ids']).map(&:to_i)
  halt 400, { error: 'parametri mancanti' }.to_json if gruppo_id.nil? || ids.size < 2
  if gruppo_id != 0
    halt 403, { error: 'accesso negato' }.to_json unless DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
  end
  fuori_lista = ids.any? { |id| DB.get_first_value("SELECT 1 FROM items WHERE id = ? AND gruppo_id = ?", [id, gruppo_id]).nil? }
  halt 404, { error: 'item non trovato' }.to_json if fuori_lista
  halt 403, { error: 'accesso negato' }.to_json if gruppo_id == 0 && ids.any? { |id| DB.get_first_value("SELECT creato_da FROM items WHERE id = ?", [id]).to_i != user_id }

  anteprima = body['anteprima'] == true
  risultato = DataManager.unisci_articoli(ids, tieni_id: body['tieni_id'], nome: body['nome'], applica: !anteprima)
  { ok: true, anteprima: anteprima }.merge(risultato).to_json
rescue DataManager::UnioneError => e
  halt 422, { error: e.message }.to_json
end

delete '/lista/:id/rimuovi' do
  item_id   = params[:id].to_i
  gruppo_id = params[:gruppo_id]&.to_i
  user_id   = params[:user_id]&.to_i || 0

  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  item = DB.get_first_row("SELECT id, nome, topic_id, creato_da FROM items WHERE id = ? AND gruppo_id = ?", [item_id, gruppo_id])
  halt 404, { error: 'item non trovato' }.to_json unless item
  halt 403, { error: 'accesso negato' }.to_json unless item['creato_da'].to_i == user_id || DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)

  removed = DataManager.rimuovi_da_lista(item_id)
  if gruppo_id != 0 && user_id != 0
    nome_utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || 'Utente'
    notifica_gruppo(gruppo_id, item['topic_id'], DataManager.build_item_action_message(nome_utente, item['nome'], 'rimosso_dalla_lista'))
  end

  { ok: true, removed: removed }.to_json
end

delete '/lista/:id' do
  item_id   = params[:id].to_i
  gruppo_id = params[:gruppo_id]&.to_i
  user_id   = params[:user_id]&.to_i || 0

  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  item = DB.get_first_row("SELECT id, nome, topic_id FROM items WHERE id = ? AND gruppo_id = ?", [item_id, gruppo_id])
  halt 404, { error: 'item non trovato' }.to_json unless item

  DataManager.soft_delete_item(item_id)

  if gruppo_id != 0 && user_id != 0
    nome_utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || 'Utente'
    notifica_gruppo(gruppo_id, item['topic_id'], DataManager.build_item_action_message(nome_utente, item['nome'], 'soft_delete'))
  end

  { ok: true, soft_deleted: true }.to_json
end

post '/lista/:id/restore' do
  item_id   = params[:id].to_i
  gruppo_id = params[:gruppo_id]&.to_i

  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  item = DB.get_first_row("SELECT id FROM items WHERE id = ? AND gruppo_id = ?", [item_id, gruppo_id])
  halt 404, { error: 'item non trovato' }.to_json unless item

  item = DB.get_first_row("SELECT id, nome, topic_id FROM items WHERE id = ? AND gruppo_id = ?", [item_id, gruppo_id])
  DataManager.undo_delete_item(item_id)

  if gruppo_id != 0 && item
    nome_utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [item['creato_da']]) || 'Utente'
    notifica_gruppo(gruppo_id, item['topic_id'], DataManager.build_item_action_message(nome_utente, item['nome'], 'rimesso_in_lista'))
  end

  { ok: true, restored: true }.to_json
end

patch '/lista/:id/disponibile' do
  item_id = params[:id].to_i
  body = json_body
  gruppo_id = body['gruppo_id']&.to_i
  user_id = body['user_id']&.to_i || 0
  disponibile = body['disponibile']

  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id
  halt 400, { error: 'stato mancante' }.to_json if disponibile.nil?

  item = DB.get_first_row("SELECT id, nome, topic_id, gruppo_id FROM items WHERE id = ? AND gruppo_id = ?", [item_id, gruppo_id])
  halt 404, { error: 'item non trovato' }.to_json unless item

  value = (disponibile == true || disponibile == 1 || disponibile.to_s == 'true')
  DataManager.set_disponibile(item_id, value)

  if gruppo_id != 0 && user_id != 0
    nome_utente = DB.get_first_value("SELECT first_name FROM user_names WHERE user_id = ?", [user_id]) || 'Utente'
    notifica_gruppo(gruppo_id, item['topic_id'], DataManager.build_item_action_message(nome_utente, item['nome'], value ? 'disponibile' : 'non_disponibile'))
  end

  { ok: true, disponibile: value }.to_json
end

patch '/lista/:id/oggi' do
  item_id = params[:id].to_i
  body = json_body
  gruppo_id = body['gruppo_id']&.to_i
  user_id = body['user_id']&.to_i || 0
  oggi = body['oggi']

  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id
  halt 400, { error: 'stato mancante' }.to_json if oggi.nil?

  item = DB.get_first_row("SELECT id FROM items WHERE id = ? AND gruppo_id = ?", [item_id, gruppo_id])
  halt 404, { error: 'item non trovato' }.to_json unless item

  value = (oggi == true || oggi == 1 || oggi.to_s == 'true')
  DataManager.set_oggi(item_id, value, user_id)

  { ok: true, oggi: value }.to_json
end

# Checklist: suggerimenti dallo storico (top articoli del gruppo)
get '/checklist' do
  gruppo_id = params[:gruppo_id]&.to_i
  topic_id  = params[:topic_id]&.to_i || 0
  user_id   = params[:user_id]&.to_i || 0
  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  top_items = StoricoManager.suggerimenti_per_checklist(gruppo_id, topic_id)
  item_ids = top_items.map { |item| item['id'] }
  placeholders = item_ids.map { '?' }.join(',')
  esclusione = item_ids.empty? ? '' : "AND s.id NOT IN (#{placeholders})"
  product_items = DB.execute(<<~SQL, [gruppo_id, topic_id, *item_ids])
    SELECT s.id, s.nome, s.link_url, s.conteggio, s.last_categoria_id, s.metadata_json,
      (SELECT 1 FROM items i
       WHERE i.gruppo_id = s.gruppo_id
       AND i.topic_id = s.topic_id
       AND LOWER(i.nome) = LOWER(s.nome)
       AND (i.comprato IS NULL OR i.comprato = '')) AS in_lista
    FROM storico_articoli s
    WHERE s.gruppo_id = ? AND s.topic_id = ?
      AND EXISTS (
        SELECT 1 FROM storico_articolo_prodotti sap
        WHERE sap.storico_articolo_id = s.id
      )
      #{esclusione}
    ORDER BY s.conteggio DESC, s.ultima_aggiunta DESC
    LIMIT 15
  SQL
  items = top_items + product_items
  storico_ids = items.map { |item| item['id'] }
  prodotti_per_storico = if storico_ids.empty?
    {}
  else
    placeholders = storico_ids.map { '?' }.join(',')
    DB.execute(<<~SQL, storico_ids).group_by { |prodotto| prodotto['storico_articolo_id'] }
      SELECT sap.storico_articolo_id, sap.gtin
      FROM storico_articolo_prodotti sap
      WHERE sap.storico_articolo_id IN (#{placeholders})
      ORDER BY sap.ultimo_acquisto DESC, sap.acquisti_confermati DESC, sap.utilizzi DESC
    SQL
  end
  yuka_links = link_yuka_per_gtin(user_id)
  items.map { |i|
    categoria = DataManager.categoria_da_storico(i, gruppo_id, topic_id)
    prodotto = Array(prodotti_per_storico[i['id']]).first
    gtin = prodotto && prodotto['gtin']
    yuka = yuka_links[gtin]
    {
      id: i['id'].to_i,
      nome: i['nome'],
      nome_display: categoria[:nome],
      conteggio: i['conteggio'].to_i,
      categoria_id: categoria[:categoria_id],
      categoria_nome: categoria[:categoria_nome],
      categoria_effimera: categoria[:effimera],
      gtin: gtin.to_s,
      yuka_url: yuka && yuka[:url],
      in_lista: !i['in_lista'].nil?
    }
  }.to_json
end

patch '/checklist/:id/categoria' do
  body = json_body
  storico = DB.get_first_row("SELECT id, gruppo_id, topic_id FROM storico_articoli WHERE id = ?", [params[:id].to_i])
  halt 404, { error: 'articolo storico non trovato' }.to_json unless storico

  user_id = body['user_id']&.to_i || 0
  categoria_id = body['categoria_id']&.to_i
  categoria_nome = body['categoria_nome'].to_s.strip
  effimera = body['categoria_effimera'] == true
  if categoria_id.to_i > 0 || effimera
    consentita = DataManager.categorie_assegnabili(storico['gruppo_id'], storico['topic_id'], user_id).any? do |categoria|
      if effimera
        categoria[:effimera] && categoria[:nome].to_s.casecmp?(categoria_nome)
      else
        !categoria[:effimera] && categoria[:id].to_i == categoria_id
      end
    end
    halt 400, { error: 'categoria non assegnabile' }.to_json unless consentita
  end

  ok = DataManager.aggiorna_categoria_storico(
    storico['id'],
    categoria_id: categoria_id,
    categoria_nome: categoria_nome,
    effimera: effimera
  )
  halt 422, { error: 'categoria non aggiornata' }.to_json unless ok
  { ok: true }.to_json
end

# Checklist toggle: aggiunge o rimuove dalla lista attiva
post '/checklist/toggle' do
  body      = json_body
  gruppo_id = body['gruppo_id']&.to_i
  topic_id  = body['topic_id']&.to_i || 0
  nome      = body['nome'].to_s.strip
  in_lista  = body['in_lista'] == true
  user_id   = body['user_id']&.to_i || 0
  gtin      = body['gtin'].to_s.strip

  halt 400, { error: 'parametri mancanti' }.to_json if gruppo_id.nil? || nome.empty?

  if in_lista
    item_id = DB.get_first_value(
      "SELECT id FROM items WHERE gruppo_id = ? AND topic_id = ? AND LOWER(nome) = ? AND (comprato IS NULL OR comprato = '')",
      [gruppo_id, topic_id, nome.downcase]
    )
    DataManager.rimuovi_item_diretto(item_id) if item_id
  else
    DataManager.ripristina_da_checklist(gruppo_id, topic_id, nome, user_id, gtin)
  end

  { ok: true, in_lista: !in_lista }.to_json
end

def contenuto_foto(file_id, file_unique_id)
  cache_dir  = File.join(File.dirname(__FILE__), 'data', 'foto_cache')
  cache_path = File.join(cache_dir, "#{file_unique_id}.jpg")

  unless File.exist?(cache_path)
    # I file locali non richiedono chiamate Telegram
    if file_id.to_s.start_with?('local:')
      halt 404, { error: 'foto locale non trovata' }.to_json
    end

    # I file_id sono specifici del bot che li ha ricevuti: proviamo prima token_dev poi token
    tokens = ['token_dev', 'token']
      .map { |k| DB.get_first_value("SELECT value FROM config WHERE key = ?", [k]) }
      .compact
    tokens << ENV['TELEGRAM_BOT_TOKEN'] if ENV['TELEGRAM_BOT_TOKEN']
    halt 503, { error: 'Token bot non configurato' }.to_json if tokens.empty?

    tg   = Faraday.new('https://api.telegram.org')
    meta = nil
    tokens.each do |tok|
      res = JSON.parse(tg.get("/bot#{tok}/getFile", { file_id: file_id }).body)
      if res['ok']
        meta = res.merge('_token' => tok)
        break
      end
    end
    halt 502, { error: 'Nessun token può accedere al file' }.to_json unless meta

    FileUtils.mkdir_p(cache_dir)
    bytes = tg.get("/file/bot#{meta['_token']}/#{meta['result']['file_path']}").body
    File.binwrite(cache_path, bytes)
  end

  content_type 'image/jpeg'
  File.binread(cache_path)
end

get '/foto/preferito/:file_unique_id' do
  file_id = params[:file_id].to_s
  file_unique_id = params[:file_unique_id].to_s
  halt 400, { error: 'parametri mancanti' }.to_json if file_id.empty? || file_unique_id.empty?

  contenuto_foto(file_id, file_unique_id)
end

get '/foto/:item_id' do
  item_id = params[:item_id].to_i

  img = DB.get_first_row(
    "SELECT file_id, file_unique_id FROM item_images WHERE item_id = ? ORDER BY id DESC LIMIT 1",
    [item_id]
  )
  halt 404, { error: 'Nessuna foto' }.to_json unless img

  contenuto_foto(img['file_id'], img['file_unique_id'])
end

post '/lista/:item_id/foto' do
  item_id = params[:item_id].to_i
  user_id = params[:user_id].to_i

  item_accessibile!(item_id, user_id)

  image_data = params[:file] ? params[:file][:tempfile].read : request.body.read
  halt 400, { error: 'nessun file ricevuto' }.to_json if image_data.nil? || image_data.empty?

  begin
    allega_foto(item_id, user_id, image_data)
  rescue FotoError => e
    halt e.status, { error: e.message }.to_json
  end
  status 201
  { ok: true }.to_json
end

delete '/lista/:item_id/foto' do
  item_id = params[:item_id].to_i
  user_id = params[:user_id]&.to_i || 0
  item_accessibile!(item_id, user_id)

  immagini = Lista.rimuovi_immagine(item_id)
  cache_dir = File.join(File.dirname(__FILE__), 'data', 'foto_cache')
  immagini.each do |immagine|
    unique_id = immagine['file_unique_id'].to_s
    FileUtils.rm_f(File.join(cache_dir, "#{unique_id}.jpg")) unless unique_id.empty?
  end

  { ok: true, rimosse: immagini.size }.to_json
end

# Dati utente per il collegamento app (esentato da auth: usato anche per recupero nome)
get '/me' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  row = DB.get_first_row(
    "SELECT first_name, last_name, initials FROM user_names WHERE user_id = ?", [user_id]
  )
  halt 404, { error: 'utente non trovato' }.to_json unless row
  {
    first_name: row['first_name'].to_s,
    last_name:  row['last_name'].to_s,
    initials:   row['initials'].to_s,
    is_creator: Whitelist.is_creator?(user_id)
  }.to_json
end

# --- Helper admin: verifica che il chiamante sia il Creatore ---
def richiedi_creator!(user_id)
  halt 403, { error: 'Solo il Creatore può eseguire questa operazione' }.to_json unless Whitelist.is_creator?(user_id)
end

# --- Ospiti (persone senza Telegram) dei gruppi dell'A51: stesso lavoro di /ospite, /pausa, /ospiti ---
get '/ospiti' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  richiedi_creator!(user_id)
  ospiti = Ospiti.elenco
  DB.execute("SELECT id, nome FROM gruppi ORDER BY nome").map do |g|
    { id: g['id'], nome: g['nome'],
      ospiti: ospiti.select { |o| o[:gruppi_id].include?(g['id']) }.map { |o| o.slice(:user_id, :nome, :reale, :dispositivi, :ultimo_uso) } }
  end.then { |gruppi| { gruppi: gruppi, in_pausa: ospiti.select { |o| o[:gruppi_id].empty? }.map { |o| o.slice(:user_id, :nome, :reale) } }.to_json }
end

# Aggiunge o riammette un ospite e prepara link + PIN da girargli
post '/ospiti' do
  corpo = JSON.parse(request.body.read) rescue {}
  user_id = corpo['user_id'].to_i
  halt 400, { error: 'user_id mancante' }.to_json if user_id.zero?
  richiedi_creator!(user_id)
  begin
    esito = Ospiti.aggiungi(corpo['nome'], corpo['gruppo_id'].to_i, user_id, telegram_id: corpo['telegram_id'])
  rescue Ospiti::Errore => e
    halt 422, { error: e.message }.to_json
  end
  base = PwaLink.base
  halt 500, { error: 'Indirizzo della PWA non configurato: ospite aggiunto, ma senza link.' }.to_json unless base
  { user_id: esito[:user_id], nome: esito[:nome], nuovo: esito[:nuovo], pin: esito[:pin],
    link: "#{base}#pin=#{esito[:pin]}", minuti: Ospiti::VALIDITA_PIN,
    messaggio: PwaLink.messaggio_ospite(base, esito[:pin], esito[:nome], minuti: Ospiti::VALIDITA_PIN) }.to_json
end

# Elimina un ospite (non gli utenti normali)
post '/ospiti/elimina' do
  corpo = JSON.parse(request.body.read) rescue {}
  user_id = corpo['user_id'].to_i
  halt 400, { error: 'user_id mancante' }.to_json if user_id.zero?
  richiedi_creator!(user_id)
  nome = Ospiti.elimina(corpo['ospite_id'])
  halt 404, { error: 'Ospite non trovato' }.to_json unless nome
  { ok: true, nome: nome }.to_json
end

# Pausa: l'ospite non vede più il gruppo
post '/ospiti/pausa' do
  corpo = JSON.parse(request.body.read) rescue {}
  user_id = corpo['user_id'].to_i
  halt 400, { error: 'user_id mancante' }.to_json if user_id.zero?
  richiedi_creator!(user_id)
  begin
    { ok: Ospiti.metti_in_pausa(corpo['nome'], corpo['gruppo_id'].to_i) }.to_json
  rescue Ospiti::Errore => e
    halt 422, { error: e.message }.to_json
  end
end

# --- Alexa: dove finiscono le voci della lista della spesa di Alexa (le importa il poller sull'A51) ---
ALEXA_DESTINAZIONE_STANDARD = { 'gruppo_id' => 17, 'topic_id' => 0 }.freeze

def alexa_destinazione
  grezzo = DB.get_first_value("SELECT value FROM config WHERE key = 'alexa_destinazione'")
  scelta = grezzo ? JSON.parse(grezzo) : {}
  { 'gruppo_id' => scelta['gruppo_id'] || ALEXA_DESTINAZIONE_STANDARD['gruppo_id'],
    'topic_id' => scelta['topic_id'] || ALEXA_DESTINAZIONE_STANDARD['topic_id'] }
rescue JSON::ParserError
  ALEXA_DESTINAZIONE_STANDARD.dup
end

# Gruppi su cui il poller può scrivere (non quelli instradati su Altervista) con i loro topic
def alexa_destinazioni_possibili
  DB.execute("SELECT id, nome, chat_id FROM gruppi ORDER BY nome").reject { |g| Ponte.esterno?(g['id']) }.map do |g|
    topics = DB.execute("SELECT topic_id, nome FROM topics WHERE chat_id = ? ORDER BY nome", [g['chat_id']])
                .map { |t| { topic_id: t['topic_id'], nome: t['nome'].to_s } }
    topics.unshift({ topic_id: 0, nome: 'Principale' }) unless topics.any? { |t| t[:topic_id] == 0 }
    { id: g['id'], nome: g['nome'], topics: topics }
  end
end

get '/alexa/destinazione' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  richiedi_creator!(user_id)
  scelta = alexa_destinazione
  { gruppo_id: scelta['gruppo_id'], topic_id: scelta['topic_id'], gruppi: alexa_destinazioni_possibili }.to_json
end

post '/alexa/destinazione' do
  corpo = JSON.parse(request.body.read) rescue {}
  user_id = corpo['user_id'].to_i
  halt 400, { error: 'user_id mancante' }.to_json if user_id.zero?
  richiedi_creator!(user_id)
  gruppo_id = corpo['gruppo_id'].to_i
  topic_id = corpo['topic_id'].to_i
  gruppo = alexa_destinazioni_possibili.find { |g| g[:id] == gruppo_id }
  halt 422, { error: 'Gruppo non valido (o su Altervista: lì il poller non scrive)' }.to_json unless gruppo
  halt 422, { error: 'Topic non valido per questo gruppo' }.to_json unless gruppo[:topics].any? { |t| t[:topic_id] == topic_id }
  # AX (l'autore delle voci di Alexa) deve poter scrivere nel gruppo scelto; resta anche negli altri
  ax = Ospiti.trova('AX')
  DB.execute("INSERT OR IGNORE INTO memberships (user_id, gruppo_id) VALUES (?, ?)", [ax, gruppo_id]) if ax
  DB.execute("INSERT OR REPLACE INTO config (key, value) VALUES ('alexa_destinazione', ?)", [{ gruppo_id: gruppo_id, topic_id: topic_id }.to_json])
  { ok: true, gruppo_id: gruppo_id, topic_id: topic_id, gruppo: gruppo[:nome],
    topic: gruppo[:topics].find { |t| t[:topic_id] == topic_id }[:nome], ax_presente: !ax.nil? }.to_json
end

# Lista richieste di accesso in sospeso
get '/admin/pending' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  richiedi_creator!(user_id)
  rows = Whitelist.get_pending_requests
  rows.map { |r| { user_id: r['user_id'], username: r['username'].to_s, full_name: r['full_name'].to_s, requested_at: r['requested_at'].to_s } }.to_json
end

# Approva una richiesta di accesso
post '/admin/pending/:target_id/approva' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  richiedi_creator!(user_id)
  target_id = params[:target_id].to_i
  pending = Whitelist.get_pending_requests.find { |r| r['user_id'] == target_id }
  halt 404, { error: 'Richiesta non trovata' }.to_json unless pending
  begin
    Whitelist.approve_user(target_id, pending['username'].to_s, pending['full_name'].to_s)
  rescue Whitelist::Conflitto => e
    halt 409, { error: e.message }.to_json
  end
  { ok: true, user_id: target_id }.to_json
end

# Rifiuta (elimina) una richiesta di accesso
delete '/admin/pending/:target_id' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  richiedi_creator!(user_id)
  Whitelist.remove_pending_request(params[:target_id].to_i)
  { ok: true }.to_json
end

# Lista utenti autorizzati
get '/admin/utenti' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  richiedi_creator!(user_id)
  rows = Whitelist.all_users
  creator_id = Whitelist.get_creator_id
  rows.map { |r| { user_id: r['user_id'], username: r['username'].to_s, full_name: r['full_name'].to_s, added_at: r['added_at'].to_s, is_creator: r['user_id'] == creator_id } }.to_json
end

# Revoca accesso a un utente (il Creatore non può revocare se stesso)
delete '/admin/utenti/:target_id' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  richiedi_creator!(user_id)
  target_id = params[:target_id].to_i
  halt 400, { error: 'Il Creatore non può revocare se stesso' }.to_json if target_id == user_id
  DB.execute("DELETE FROM whitelist WHERE user_id = ?", [target_id])
  { ok: true, user_id: target_id }.to_json
end

# Link di un articolo come lo vedono i client
def campi_link(url) = { link_url: url.to_s, link_negozio: RecipeImporter.shop_link?(url) }

# Helper condiviso per serializzare un item verso l'app Android
def serializza_item(i, nome_gruppo: '')
  # Combina gruppo e topic in un'unica etichetta
  t_nome = i['nome_topic'].to_s.strip
  gruppo_label = nome_gruppo.empty? ? '' : (t_nome.empty? ? nome_gruppo : "#{nome_gruppo} \u2022 #{t_nome}")
  categoria_id = i['categoria_id']
  parsed = DataManager.parse_nome_categoria(i['nome'].to_s, categoria_id, categoria_id, i['gruppo_id'], i['topic_id'])
  categoria_nome = parsed[:categoria_nome].to_s.strip
  categoria_nome = i['categoria_nome'].to_s.strip if categoria_nome.empty?
  nome_ritornato = parsed[:nome].to_s.strip
  nome_ritornato = i['nome'].to_s.strip if nome_ritornato.empty?
  {
    id:            i['id'],
    gruppo_id:     i['gruppo_id'],
    topic_id:      i['topic_id'],
    nome_topic:    i['nome_topic'].to_s,
    nome:          nome_ritornato,
    gtin:          i['gtin'].to_s,
    **campi_link(i['link_url']),
    categoria_id:  categoria_id.nil? ? nil : categoria_id.to_i,
    categoria_nome: categoria_nome,
    comprato:      i['comprato'].to_s.empty? ? '' : i['buyer_initials'].to_s,
    buyer_initials: i['buyer_initials'].to_s,
    creato_da:     i['creato_da'],
    user_initials: i['user_initials'].to_s,
    ax:            Lista.stato_ax(i, Ospiti.trova('AX')),
    creato_il:     i['creato_il'],
    deleted:       i['deleted'].to_i == 1,
    disponibile:   i['disponibile'].to_i != 0,
    oggi:          i['oggi'].to_i == 1,
    has_foto:      i['ha_foto'].to_i > 0,
    nome_gruppo:   gruppo_label,
    nome_contesto: gruppo_label.empty? ? 'Lista Personale' : gruppo_label
  }
end

# Conteggi leggeri per le voci trasversali del menu Android.
# Lista in PDF B5 (stessa del comando /pdf del bot), da stampare o inoltrare
get '/lista/pdf' do
  gruppo_id = params[:gruppo_id].to_i
  topic_id  = params[:topic_id].to_i
  user_id   = params[:user_id].to_i
  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0
  if gruppo_id != 0 && !DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
    halt 403, { error: 'accesso negato' }.to_json
  end

  token = telegram_token_attivo
  bot = token ? Telegram::Bot::Client.new(token) : nil
  path = ListaPdf.genera(bot, gruppo_id, topic_id, user_id: user_id)
  halt 404, { error: 'Nessun articolo da comprare' }.to_json unless path

  begin
    bytes = File.binread(path)
  ensure
    File.delete(path) if File.exist?(path)
  end
  content_type 'application/pdf'
  headers 'Content-Disposition' => 'inline; filename="lista-spesa.pdf"'
  bytes
end

# Stessa lista come pagina HTML autosufficiente (caselle spuntabili in qualsiasi browser)
get '/lista/html' do
  gruppo_id = params[:gruppo_id].to_i
  topic_id  = params[:topic_id].to_i
  user_id   = params[:user_id].to_i
  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0
  if gruppo_id != 0 && !DataManager.utente_ha_accesso_al_gruppo?(user_id, gruppo_id)
    halt 403, { error: 'accesso negato' }.to_json
  end

  token = telegram_token_attivo
  bot = token ? Telegram::Bot::Client.new(token) : nil
  html = ListaHtml.genera(bot, gruppo_id, topic_id, user_id: user_id)
  halt 404, { error: 'Nessun articolo da comprare' }.to_json unless html

  content_type 'text/html;charset=utf-8'
  headers 'Content-Disposition' => 'inline; filename="lista-spesa.html"'
  html
end

get '/lista/conteggi' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0

  tutti = DB.get_first_value(<<~SQL, [user_id, user_id, CONFIG_PREFERITI_NOME]).to_i
    SELECT COUNT(*) FROM items i
    WHERE (i.gruppo_id IN (SELECT gruppo_id FROM memberships WHERE user_id = ?)
       OR (i.gruppo_id = 0 AND i.creato_da = ?)
    ) AND i.nome != ?
  SQL
  miei = DB.get_first_value(<<~SQL, [user_id, CONFIG_PREFERITI_NOME, user_id]).to_i
    SELECT COUNT(*) FROM items i
    WHERE i.creato_da = ?
      AND i.nome != ?
      AND (i.gruppo_id = 0 OR i.gruppo_id IN (
        SELECT gruppo_id FROM memberships WHERE user_id = ?
      ))
  SQL

  oggi = DB.get_first_value(<<~SQL, [user_id, user_id, CONFIG_PREFERITI_NOME]).to_i
    SELECT COUNT(*) FROM items i
    JOIN oggi o ON o.item_id = i.id
    WHERE (i.gruppo_id IN (SELECT gruppo_id FROM memberships WHERE user_id = ?)
       OR (i.gruppo_id = 0 AND i.creato_da = ?)
    ) AND i.nome != ? AND i.deleted = 0 AND TRIM(COALESCE(i.comprato, '')) = ''
  SQL

  # Conteggio per singola lista (gruppo:topic), stessa logica di Lista.tutti / Lista.personale
  liste = {}
  DB.execute(<<~SQL, [user_id, user_id, Lista::CONFIG_PREFERITI_PREFISSO, Lista::CONFIG_PREFERITI_PREFISSO]).each do |r|
    SELECT i.gruppo_id, i.topic_id, COUNT(*) AS n FROM items i
    WHERE (i.gruppo_id IN (SELECT gruppo_id FROM memberships WHERE user_id = ?)
       OR (i.gruppo_id = 0 AND i.creato_da = ?)
    ) AND SUBSTR(COALESCE(i.nome, ''), 1, LENGTH(?)) != ?
    GROUP BY i.gruppo_id, i.topic_id
  SQL
    liste["#{r['gruppo_id'].to_i}:#{r['topic_id'].to_i}"] = r['n'].to_i
  end

  { tutti: tutti, miei: miei, oggi: oggi, liste: liste }.to_json
end

# Vista trasversale: tutti gli articoli dei gruppi dell'utente (riusa DataManager)
get '/lista/tutti' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  items = DataManager.annota_oggi(DataManager.prendi_tutto_ovunque(user_id).reject { |item| item['nome'] == CONFIG_PREFERITI_NOME })
  items.map { |i| serializza_item(i, nome_gruppo: i['nome_gruppo'].to_s) }.to_json
end

# Vista trasversale: solo i miei articoli in tutti i gruppi
get '/lista/miei' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  items = DataManager.annota_oggi(DataManager.prendi_miei_ovunque(user_id).reject { |item| item['nome'] == CONFIG_PREFERITI_NOME })
  items.map { |i| serializza_item(i, nome_gruppo: i['nome_gruppo'].to_s) }.to_json
end

# Vista trasversale: solo gli articoli marcati "Oggi" (urgenti) in tutti i gruppi
get '/lista/oggi' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0
  items = DataManager.annota_oggi(DataManager.prendi_tutto_ovunque(user_id).reject { |item| item['nome'] == CONFIG_PREFERITI_NOME })
  items.select { |i| i['oggi'] == 1 }.map { |i| serializza_item(i, nome_gruppo: i['nome_gruppo'].to_s) }.to_json
end

# Collega account Telegram tramite PIN generato dal bot
COLLEGA_LIMITE = CollegaLimite.new

post '/collega' do
  body = json_body
  pin  = body['pin'].to_s.strip
  halt 400, { error: 'pin mancante' }.to_json if pin.empty?

  # REMOTE_ADDR e non request.ip: X-Forwarded-For lo può scrivere chiunque
  tentativo, attesa = COLLEGA_LIMITE.prova(request.env['REMOTE_ADDR'].to_s)
  unless tentativo
    headers 'Retry-After' => attesa.to_s
    halt 429, { error: "Troppi tentativi: riprova tra #{(attesa / 60.0).ceil} min" }.to_json
  end

  # Scade dopo 10 minuti
  row = DB.get_first_row(
    "SELECT user_id, first_name FROM link_pins WHERE pin = ? AND datetime(created_at, '+10 minutes') > datetime('now')",
    [pin]
  )
  halt 404, { error: 'PIN non valido o scaduto' }.to_json unless row

  COLLEGA_LIMITE.riuscito(tentativo)
  DB.execute("DELETE FROM link_pins WHERE pin = ?", [pin])
  { user_id: row['user_id'], first_name: row['first_name'],
    api_token: api_token_per_collegamento(row['user_id'], body['dispositivo'] || request.user_agent) }.to_json
end

# Token restituito a /collega così la PWA si collega con il solo PIN: personale, uno per dispositivo.
# Non si restituisce mai il token del bot Telegram né quello unico di prima.
def api_token_per_collegamento(user_id, dispositivo)
  return nil if api_tokens_compatibili.empty?  # auth disattivata

  ApiToken.emetti(user_id, dispositivo)
end

# Un dispositivo già collegato col token unico lo scambia con uno personale (migrazione silenziosa).
# Solo con il token unico: chi ne ha già uno personale non ne può coniare altri.
post '/token/personale' do
  halt 409, { error: 'token già personale' }.to_json if @token_utente
  body = json_body
  user_id = body['user_id'].to_i
  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0
  halt 403, { error: 'utente non autorizzato' }.to_json unless DB.get_first_value("SELECT 1 FROM whitelist WHERE user_id = ?", [user_id])

  { user_id: user_id, api_token: api_token_per_collegamento(user_id, body['dispositivo'] || request.user_agent) }.to_json
end

# --- PWA (public/app) ---
get '/app' do
  redirect '/app/'
end

get '/app/' do
  cache_control :no_cache
  send_file File.join(settings.public_folder, 'app', 'index.html'), type: :html
end

get '/carte' do
  gruppo_id = params[:gruppo_id]&.to_i
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  rows = if user_id && user_id != 0
    DB.execute(
      "SELECT c.id, c.nome, c.codice, c.formato, c.user_id,
              CASE WHEN c.user_id = ? THEN 1 ELSE 0 END AS mia,
              CASE WHEN g.carta_id IS NULL THEN 0 ELSE 1 END AS condivisa
       FROM carte_fedelta c
       LEFT JOIN gruppo_carte_collegamenti g
         ON g.carta_id = c.id AND g.gruppo_id = ?
       WHERE c.user_id = ? OR g.carta_id IS NOT NULL
       ORDER BY LOWER(c.nome)",
      [user_id, gruppo_id, user_id]
    )
  else
    DB.execute(
      "SELECT c.id, c.nome, c.codice, c.formato, c.user_id,
              0 AS mia,
              1 AS condivisa
       FROM carte_fedelta c
       JOIN gruppo_carte_collegamenti g ON c.id = g.carta_id
       WHERE g.gruppo_id = ?
       ORDER BY LOWER(c.nome)",
      [gruppo_id]
    )
  end

  rows.map { |r|
    {
      id: r['id'],
      nome: r['nome'],
      codice: r['codice'],
      formato: r['formato'].to_s,
      mia: r['mia'].to_i == 1,
      condivisa: r['condivisa'].to_i == 1,
      owner_id: r['user_id']
    }
  }.to_json
end

# Le mie carte con flag condivisa per un gruppo (gruppo_id=0 → solo lista)
get '/carte/mie' do
  user_id   = params[:user_id]&.to_i
  gruppo_id = params[:gruppo_id]&.to_i || 0
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0

  rows = DB.execute(
    "SELECT c.id, c.nome, c.codice, c.formato, c.user_id,
       (SELECT 1 FROM gruppo_carte_collegamenti g WHERE g.carta_id = c.id AND g.gruppo_id = ?) AS condivisa
     FROM carte_fedelta c WHERE c.user_id = ? ORDER BY LOWER(c.nome) ASC",
    [gruppo_id, user_id]
  )
  rows.map { |r|
    { id: r['id'], nome: r['nome'], codice: r['codice'],
      formato: r['formato'].to_s,
      condivisa: !r['condivisa'].nil?,
      mia: true,
      owner_id: r['user_id'] }
  }.to_json
end

# Carte disponibili per l'utente (proprie + condivise nei gruppi)
get '/carte/disponibili' do
  user_id = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0

  carte = DataManager.prendi_tutte_le_carte_accessibili(user_id)
  
  carte.map { |r| 
    { id: r['id'], nome: r['nome_display'], codice: r['codice']||'', 
      formato: r['formato']||'CODE128', mia: r['is_mia'].to_i == 1, 
      condivisa: r['is_condivisa'].to_i == 1, owner_id: r['user_id'] }
  }.to_json
end

# PDF stampabile con i barcode delle carte scelte (ids=1,2,3), a misura di custodia del telefono
get '/carte/pdf' do
  user_id = params[:user_id].to_i
  ids = params[:ids].to_s.split(',').map(&:to_i).uniq
  halt 400, { error: 'parametri mancanti' }.to_json if user_id == 0 || ids.empty?

  accessibili = DataManager.prendi_tutte_le_carte_accessibili(user_id).to_h { |c| [c['id'], c] }
  halt 403, { error: 'accesso negato' }.to_json unless ids.all? { |id| accessibili.key?(id) }

  carte = ids.map do |id|
    c = accessibili[id]
    { nome: c['nome_display'], codice: c['codice'], formato: c['formato'] }
  end

  begin
    pdf = CartePdf.genera(carte)
  rescue CartePdf::Errore => e
    halt 422, { error: e.message }.to_json
  end
  content_type 'application/pdf'
  headers 'Content-Disposition' => 'inline; filename="carte-fedelta.pdf"'
  pdf
end

# Legge il barcode da un'immagine multipart; l'immagine viene eliminata dopo la scansione
post '/carte/scan' do
  img = params[:immagine]
  halt 400, { error: 'immagine mancante' }.to_json unless img

  dir = File.join(File.dirname(__FILE__), 'data', 'carte')
  FileUtils.mkdir_p(dir)
  ext      = File.extname(img[:filename].to_s.downcase)
  ext      = '.jpg' if ext.empty?
  tmp_path = File.join(dir, "scan_#{SecureRandom.hex(8)}#{ext}")
  File.open(tmp_path, 'wb') { |f| f.write(img[:tempfile].read) }

  result = BarcodeScanner.scan_image(tmp_path)
  File.delete(tmp_path) rescue nil

  halt 404, { error: 'nessun codice trovato' }.to_json unless result
  { codice: result[:data], formato: result[:format] }.to_json
end

post '/carte' do
  body    = json_body
  user_id = body['user_id']&.to_i
  nome    = body['nome'].to_s.strip
  codice  = body['codice'].to_s.strip
  halt 400, { error: 'parametri mancanti' }.to_json if user_id.nil? || nome.empty? || codice.empty?

  codice, formato = CarteFedelta.prepara_codice(codice, body['formato'])
  DB.execute("INSERT INTO carte_fedelta (user_id, nome, codice, formato) VALUES (?, ?, ?, ?)",
             [user_id, nome, codice, formato.to_s])
  carta_id = DB.last_insert_row_id

  result = CarteFedelta.genera_barcode_con_nome(codice, nome, user_id, formato)
  if result && result[:img_path]
    formato = result[:formato]
    DB.execute("UPDATE carte_fedelta SET immagine_path = ?, formato = ? WHERE id = ?", [result[:img_path], formato.to_s, carta_id])
  end

  status 201
  { ok: true, id: carta_id, formato: formato.to_s }.to_json
end

delete '/carte/:id/collega' do
  carta_id  = params[:id].to_i
  gruppo_id = params[:gruppo_id]&.to_i
  halt 400, { error: 'gruppo_id mancante' }.to_json unless gruppo_id

  DB.execute("DELETE FROM gruppo_carte_collegamenti WHERE carta_id = ? AND gruppo_id = ?",
             [carta_id, gruppo_id])
  { ok: true }.to_json
end

post '/carte/:id/collega' do
  carta_id  = params[:id].to_i
  body      = json_body
  gruppo_id = body['gruppo_id']&.to_i
  user_id   = body['user_id']&.to_i
  halt 400, { error: 'parametri mancanti' }.to_json if gruppo_id.nil? || user_id.nil?

  halt 403, { error: 'non autorizzato' }.to_json unless DB.get_first_value(
    "SELECT id FROM carte_fedelta WHERE id = ? AND user_id = ?", [carta_id, user_id]
  )
  DB.execute("INSERT OR IGNORE INTO gruppo_carte_collegamenti (gruppo_id, carta_id, added_by) VALUES (?, ?, ?)",
             [gruppo_id, carta_id, user_id])
  { ok: true }.to_json
end

delete '/carte/:id' do
  carta_id = params[:id].to_i
  user_id  = params[:user_id]&.to_i
  halt 400, { error: 'user_id mancante' }.to_json unless user_id && user_id != 0

  DB.execute("DELETE FROM gruppo_carte_collegamenti WHERE carta_id = ?", [carta_id])
  DataManager.elimina_carta(carta_id, user_id)
  { ok: true }.to_json
end

# Immagine del barcode (PNG), generata al volo se mancante. Sola lettura: la
# gestione (creazione/eliminazione/condivisione) resta su bot Telegram e app Android.
get '/carte/:id/immagine' do
  carta_id = params[:id].to_i
  user_id  = params[:user_id]&.to_i || 0
  halt 400, { error: 'user_id mancante' }.to_json if user_id == 0

  carta = DB.get_first_row("SELECT id, nome, codice, formato, user_id, immagine_path FROM carte_fedelta WHERE id = ?", [carta_id])
  halt 404, { error: 'carta non trovata' }.to_json unless carta
  halt 403, { error: 'accesso negato' }.to_json unless DataManager.puo_visualizzare?(user_id, carta_id, user_id)

  img_path = carta['immagine_path']
  if img_path.nil? || !File.exist?(img_path) || File.size(img_path) < 100
    result = CarteFedelta.genera_barcode_con_nome(carta['codice'], carta['nome'], carta['user_id'], carta['formato'])
    if result && result[:img_path]
      img_path = result[:img_path]
      DB.execute("UPDATE carte_fedelta SET immagine_path = ? WHERE id = ?", [img_path, carta_id])
    end
  end
  halt 404, { error: 'immagine non disponibile' }.to_json unless img_path && File.exist?(img_path)

  content_type 'image/png'
  File.binread(img_path)
end

# --- Avvio: HTTP per l'app Android + HTTPS opzionale per la PWA ---
# Se il certificato (scripts/setup_https_duckdns.sh) è presente, Puma ascolta
# su entrambe le porte; altrimenti avvio standard Sinatra, solo HTTP.
HTTPS_PORT = (ENV['SPESA_HTTPS_PORT'] || 4443).to_i
HTTPS_CERT = ENV['SPESA_HTTPS_CERT'] || File.join(__dir__, 'certs', 'fullchain.pem')
HTTPS_KEY  = ENV['SPESA_HTTPS_KEY']  || File.join(__dir__, 'certs', 'key.pem')

def https_disponibile?
  return false unless File.readable?(HTTPS_CERT) && File.readable?(HTTPS_KEY)

  require 'puma'
  return true if Puma.ssl?

  puts "⚠️  Certificato presente ma Puma è compilato senza SSL: avvio solo HTTP"
  false
end

if __FILE__ == $0 && https_disponibile?
  require 'puma/configuration'
  require 'puma/launcher'
  require 'puma/log_writer'

  set :run, false  # evita il secondo avvio di Sinatra all'uscita

  conf = Puma::Configuration.new do |user_config|
    user_config.bind "tcp://#{settings.bind}:#{settings.port}"
    user_config.ssl_bind settings.bind, HTTPS_PORT, cert: HTTPS_CERT, key: HTTPS_KEY
    user_config.app Sinatra::Application
  end
  puts "\u{1F512} HTTPS attivo sulla porta #{HTTPS_PORT}"
  Puma::Launcher.new(conf, log_writer: Puma::LogWriter.stdio).run
end

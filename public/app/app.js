// PWA Bot Spesa - fase 1: login con PIN, gruppi/topic, lista, aggiunta, spunta.
// Nessuna build: modulo ES servito così com'è da api_server.rb (public/app).

const POLL_MS = 30000;
const INSTALL_SNOOZE_MS = 14 * 24 * 3600 * 1000;

const $ = (sel) => document.querySelector(sel);

const state = {
  auth: load('spesa.auth'),            // { token, userId, firstName }
  // vista: '' = lista del gruppo/topic, 'oggi' / 'tutti' / 'miei' = viste trasversali.
  // gruppoId/topicId restano l'ultima lista aperta: lì vanno gli articoli aggiunti.
  sel: { vista: '', ...(load('spesa.sel') || { gruppoId: null, topicId: 0 }) },
  conteggi: { oggi: null, tutti: null, miei: null, liste: {} },
  selezione: null, // Set di id durante la selezione multipla, altrimenti null
  gruppi: [],
  topics: {},                          // gruppoId -> [{ topic_id, nome }]
  items: [],
  categorie: [],
  pending: new Set(),                  // id articoli con chiamata in corso
  installPrompt: null
};

// ---------- utilità ----------

function load(key) {
  try { return JSON.parse(localStorage.getItem(key)); } catch { return null; }
}

function save(key, value) {
  localStorage.setItem(key, JSON.stringify(value));
}

function esc(text) {
  return String(text ?? '').replace(/[&<>"']/g, (c) => (
    { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]
  ));
}

let toastTimer;
function toast(message) {
  // il server dice perché una funzione manca: meglio di "Errore 501"
  if (/^Errore 501$/.test(message) && window.__messaggio501) message = window.__messaggio501;
  const el = $('#toast');
  el.textContent = t(message);
  el.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { el.hidden = true; }, message.length > 50 ? 6000 : 3000);
}

function initialsOf(name) {
  return (name || '?').trim().slice(0, 2).toUpperCase();
}

class AuthError extends Error {}

async function api(path, { method = 'GET', body, query } = {}) {
  const url = new URL(path, location.origin);
  Object.entries(query || {}).forEach(([k, v]) => url.searchParams.set(k, v));
  const headers = {};
  if (state.auth?.token) headers.Authorization = `Bearer ${state.auth.token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';

  const res = await fetch(url, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
    cache: 'no-store'
  });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401) throw new AuthError(t('Non autorizzato'));
  if (!res.ok) throw Object.assign(new Error(data.error || t('Errore {0}', res.status)), { status: res.status });
  return data;
}

// Upload foto: multipart, niente Content-Type manuale (lo imposta il browser col boundary).
async function apiUpload(path, { query, file, field = 'file' } = {}) {
  const url = new URL(path, location.origin);
  Object.entries(query || {}).forEach(([k, v]) => url.searchParams.set(k, v));
  const headers = {};
  if (state.auth?.token) headers.Authorization = `Bearer ${state.auth.token}`;
  const form = new FormData();
  form.append(field, file, file.name || 'foto.jpg');

  const res = await fetch(url, { method: 'POST', headers, body: form, cache: 'no-store' });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401) throw new AuthError(t('Non autorizzato'));
  if (!res.ok) throw new Error(data.error || t('Errore {0}', res.status));
  return data;
}

// Le foto richiedono il bearer token: niente <img src> diretto, si scarica come blob.
// Scarica un'immagine protetta dal token e ne restituisce un URL locale (null se non c'è).
async function fetchBlobUrl(path) {
  const headers = {};
  if (state.auth?.token) headers.Authorization = `Bearer ${state.auth.token}`;
  const res = await fetch(path, { headers, cache: 'no-store' });
  if (res.status === 401) throw new AuthError(t('Non autorizzato'));
  if (!res.ok) return null;
  return URL.createObjectURL(await res.blob());
}

const fetchFotoBlobUrl = (itemId) => fetchBlobUrl(`/foto/${itemId}`);

// Scheda prodotto OpenFoodFacts (sola lettura): niente eccezione sui 404, solo un messaggio da mostrare.
async function fetchProductInfo(gtin) {
  const headers = {};
  if (state.auth?.token) headers.Authorization = `Bearer ${state.auth.token}`;
  const res = await fetch(`/prodotti/${encodeURIComponent(gtin)}/anteprima`, { headers, cache: 'no-store' });
  if (res.status === 401) throw new AuthError(t('Non autorizzato'));
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const message = data.found === false
      ? t('Prodotto non trovato su OpenFoodFacts.')
      : (data.error || t('Errore {0}', res.status));
    return { ok: false, message };
  }
  return { ok: true, data };
}

function handleError(err) {
  if (err instanceof AuthError) {
    logout();
    return;
  }
  toast(navigator.onLine ? err.message : t('Sei offline'));
}

// ---------- login ----------

// Link mandato dal bot con /pwa: .../app/#pin=123456. Si collega solo premendo "Collega": il PIN vale una volta
// e il browser interno di Telegram (dove l'accesso andrebbe perso) non deve consumarlo da solo.
const inCasaDelBot = document.querySelector('meta[name=spesa-fonte]')?.content === 'bot';
let pinDaLink = '';
function leggiPinDaLink() {
  const pin = inCasaDelBot && location.hash.match(/^#pin=(\d{6})$/)?.[1];
  if (pin) pinDaLink = pin;
  return Boolean(pin);
}

// Il link aperto dove c'è già un accesso (app installata o scheda già aperta).
function pinConAccesso() {
  const bot = Fonti.bot();
  if (bot?.token) { // il PIN resta da parte: serve se l'accesso salvato non vale più
    history.replaceState(null, '', location.pathname);
    toast(t('Questo dispositivo è già collegato come {0}', bot.utente || '?'));
  } else showLogin(); // collegato solo ad Altervista: si aggiunge l'A51
}

function showLogin(invito) {
  $('#login-nota').hidden = !pinDaLink || isStandalone();
  // L'app sulla Home di iOS non vede l'accesso fatto in Safari: il codice va usato lì, non qui.
  $('#login-ios').hidden = !isIos() || isStandalone();
  if (pinDaLink) $('#login-pin').value = pinDaLink;
  if ($('#dlg-login').open) return;
  $('#login-error').hidden = true;
  if (!pinDaLink) $('#login-pin').value = location.hash.startsWith('#invito=') ? location.href : '';
  if (typeof invito === 'string') $('#login-pin').value = invito;
  $('#login-pin').focus();
  $('#dlg-login').showModal();
}

$('#dlg-login').addEventListener('cancel', (e) => { if (!Fonti.primaria()) e.preventDefault(); }); // senza alcun accesso non si chiude
window.showLogin = showLogin;

// ---- accesso: ogni server (fonte) ha il suo. PIN di 6 cifre = bot, link d'invito o chiave = Altervista ----
async function apiLight(azione, parametri = {}, token = '') {
  const light = Fonti.light();
  if (!light) throw new Error('Nessun server Altervista configurato');
  let res;
  try {
    res = await fetch(new URL('api.php', light.url), {
      method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Token': token },
      body: JSON.stringify({ azione, ...parametri }), cache: 'no-store'
    });
  } catch (err) { // "Failed to fetch" non dice nulla: si mostra cosa si è provato, basta una schermata per capire
    throw new Error(`Altervista non raggiungibile (${err.message}). Indirizzo: ${light.url} - App aperta da: ${location.origin}`);
  }
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.errore || t('Errore {0}', res.status));
  return data;
}

async function collegaLight(token) {
  const { utente } = await apiLight('sincronizza', {}, token);
  Fonti.imposta(Fonti.light().indice, { token, userId: utente.id, utente: utente.nome, gestore: utente.gestore });
}

async function collegaBot(pin) {
  const bot = Fonti.bot();
  if (!bot) throw new Error('Nessun server A51 configurato');
  if (!bot.url && document.querySelector('meta[name=spesa-fonte]')?.content !== 'bot') throw new Error('Scrivi prima l\'indirizzo del server A51 in Altro → Server');
  const res = await Fonti.originale(new URL('/collega', bot.url || location.origin), {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ pin })
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || t('Errore {0}', res.status));
  Fonti.imposta(bot.indice, { token: data.api_token || '-', userId: data.user_id, utente: data.first_name });
}

// Dopo un accesso: la PWA considera "collegato" chi ha almeno un server, e si presenta col nome del primo.
function applicaAccesso() {
  const primaria = Fonti.primaria();
  state.auth = { token: '-', userId: primaria.userId, firstName: primaria.utente || '' };
  save('spesa.auth', state.auth);
  history.replaceState(null, '', location.pathname);
}

async function dopoAccesso() {
  pinDaLink = '';
  applicaAccesso();
  $('#dlg-login').close();
  await start();
}

function mostraErroreLogin(err) {
  $('#login-error').textContent = t(err.message);
  $('#login-error').hidden = false;
}

$('#login-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  $('#login-error').hidden = true;
  const testo = $('#login-pin').value.trim();
  try {
    const pin = testo.match(/(?:^|#pin=)(\d{6})$/)?.[1]; // il PIN scritto, o il link del bot incollato
    if (pin) {
      await collegaBot(pin);
    } else {
      const codice = (testo.match(/[a-f0-9]{32}/) || [])[0];
      if (!codice) throw new Error(t('Scrivi il PIN di 6 cifre (A51) o incolla il link di invito (Altervista)'));
      const info = await apiLight('invito_info', { codice });
      let nome = '';
      if (info.nuovo) {
        nome = (prompt(t('Come ti chiami?')) || '').trim();
        if (!nome) return;
      }
      await collegaLight((await apiLight('invito_accetta', { codice, nome })).token);
    }
    await dopoAccesso();
  } catch (err) {
    mostraErroreLogin(err);
  }
});

$('#login-creatore').addEventListener('click', async () => {
  $('#login-error').hidden = true;
  try {
    await collegaLight((await apiLight('gestore', { chiave: $('#login-chiave').value, nome: $('#login-nome').value })).token);
    await dopoAccesso();
  } catch (err) {
    mostraErroreLogin(err);
  }
});

// Chi usava già una versione precedente entra senza rifare l'accesso.
async function adottaAccessoPrecedente() {
  const light = Fonti.light();
  if (light?.token && !light.userId) { try { await collegaLight(light.token); } catch { Fonti.scollega(light.indice); } }
  if (!Fonti.primaria()) return false;
  await dopoAccesso();
  return true;
}

function logout() {
  Fonti.pulisci();
  localStorage.removeItem('spesa.auth');
  localStorage.removeItem('sl.token');
  localStorage.removeItem('spesa.sel');
  state.auth = null;
  state.sel = { vista: '', gruppoId: null, topicId: 0 };
  state.items = [];
  localStorage.removeItem('spesa.preferiti');
  setHelperOpen(false);
  render();
  showLogin();
}

// ---------- gruppi e topic ----------

const VISTE = { oggi: t('🔥 Oggi'), tutti: t('Tutti gli articoli'), miei: t('I miei articoli') };
const PALETTE = ['#1976D2', '#2E7D32', '#00695C', '#E65100', '#C62828', '#6A1B9A', '#283593', '#4E342E'];

function contextColor(gruppoId, topicId) {
  if (!gruppoId) return '#455A64'; // Lista Personale, come nell'app Android
  return PALETTE[Math.abs(gruppoId * 31 + topicId) % PALETTE.length];
}

async function loadGruppi() {
  // La lista personale (id 0) ha un nome fisso dato dal server: è l'unico da tradurre.
  state.gruppi = (await api('/gruppi', { query: { user_id: state.auth.userId } })).map((g) => (g.id === 0 ? { ...g, nome: t(g.nome) } : g));
  save('spesa.gruppi', state.gruppi);
  const entries = await Promise.all(state.gruppi.map(async (g) => {
    const topics = await api('/topics', { query: { gruppo_id: g.id } }).catch(() => []);
    // Il topic 0 senza nome proprio si chiama "Principale" (lo dà il server): si traduce solo quello.
    return [g.id, topics.map((x) => (x.topic_id === 0 && x.nome === 'Principale' ? { ...x, nome: t(x.nome) } : x))];
  }));
  state.topics = Object.fromEntries(entries);
  save('spesa.topics', state.topics);

  const valid = state.gruppi.some((g) => g.id === state.sel.gruppoId);
  if (!valid) {
    // di default il primo gruppo reale, altrimenti la Lista Personale
    const first = state.gruppi.find((g) => g.id !== 0) || state.gruppi[0];
    state.sel = { ...state.sel, gruppoId: first ? first.id : 0, topicId: 0 };
    save('spesa.sel', state.sel);
  }
}

function currentGruppo() {
  return state.gruppi.find((g) => g.id === state.sel.gruppoId);
}

function currentTopic() {
  return (state.topics[state.sel.gruppoId] || []).find((t) => t.topic_id === state.sel.topicId);
}

function selectContext(gruppoId, topicId, reload = true) {
  esciSelezione();
  state.sel = { vista: '', gruppoId, topicId };
  save('spesa.sel', state.sel);
  document.body.classList.remove('nav-open');
  $('#nav-backdrop').hidden = true;
  state.items = load(cacheKey()) || [];
  render();
  if (reload) {
    refreshLista();
    loadCategorie();
    if (helper.open) loadHelper();
  }
}

function selectVista(vista) {
  esciSelezione();
  state.sel = { ...state.sel, vista };
  save('spesa.sel', state.sel);
  toggleNav(false);
  state.items = load(cacheKey()) || [];
  render();
  refreshLista();
}

function listCount(gruppoId, topicId) {
  const n = (state.conteggi.liste || {})[`${gruppoId}:${topicId}`];
  return n === undefined ? '' : `<span class="count">${n}</span>`;
}

function renderNav() {
  $('#nav-user').textContent = state.auth ? t('Collegato come {0}', state.auth.firstName) : '';
  const viste = Object.entries(VISTE).map(([key, label]) => {
    const n = state.conteggi[key];
    const count = n === null || n === undefined ? '' : `<span class="count">${n}</span>`;
    return `<li><button class="${state.sel.vista === key ? 'active' : ''}" data-vista="${key}">${label}${count}</button></li>`;
  }).join('');
  $('#nav-list').innerHTML = `<li><div class="gruppo">${t('Viste')}</div><ul>${viste}</ul></li>` + state.gruppi.map((g) => {
    const topics = state.topics[g.id] || [{ topic_id: 0, nome: 'Principale' }];
    if (topics.length === 1) {
      const t = topics[0];
      const active = !state.sel.vista && g.id === state.sel.gruppoId && t.topic_id === state.sel.topicId;
      return `<li><button class="solo ${active ? 'active' : ''}" data-gruppo="${g.id}" data-topic="${t.topic_id}">${esc(g.nome)}${listCount(g.id, t.topic_id)}</button></li>`;
    }
    const buttons = topics.map((t) => {
      const active = !state.sel.vista && g.id === state.sel.gruppoId && t.topic_id === state.sel.topicId;
      return `<li><button class="${active ? 'active' : ''}" data-gruppo="${g.id}" data-topic="${t.topic_id}">${esc(t.nome)}${listCount(g.id, t.topic_id)}</button></li>`;
    }).join('');
    return `<li><div class="gruppo">${esc(g.nome)}</div><ul>${buttons}</ul></li>`;
  }).join('');
}

$('#nav-list').addEventListener('click', (e) => {
  const vista = e.target.closest('button[data-vista]');
  if (vista) return selectVista(vista.dataset.vista);
  const btn = e.target.closest('button[data-gruppo]');
  if (btn) selectContext(Number(btn.dataset.gruppo), Number(btn.dataset.topic));
});

function toggleNav(open) {
  document.body.classList.toggle('nav-open', open);
  $('#nav-backdrop').hidden = !open;
}
$('#btn-nav').addEventListener('click', () => toggleNav(true));
$('#nav-backdrop').addEventListener('click', () => toggleNav(false));

// ---------- lista ----------

function cacheKey() {
  if (state.sel.vista) return `spesa.lista.${state.sel.vista}`;
  return `spesa.lista.${state.sel.gruppoId}.${state.sel.topicId}`;
}

let refreshing = null;
let refreshAgain = false;
// Un solo refresh alla volta; se ne arriva un altro durante il volo (es. dopo una modifica)
// viene ripetuto alla fine, così il risultato non è mai precedente alla modifica.
async function refreshLista() {
  if (!state.auth || state.sel.gruppoId === null) return;
  if (refreshing) {
    refreshAgain = true;
    return refreshing;
  }
  refreshing = doRefresh();
  try {
    await refreshing;
  } finally {
    refreshing = null;
  }
  if (refreshAgain) {
    refreshAgain = false;
    await refreshLista();
  }
}

// In pausa o tolto dal gruppo aperto: si dice perché, si toglie dal menu e si passa a un altro.
async function gruppoNonPiuMio(sel, err) {
  if (sel.gruppoId !== state.sel.gruppoId || sel.topicId !== state.sel.topicId) return;
  localStorage.removeItem(cacheKey());
  state.items = [];
  await loadGruppi().catch(() => {});
  const cambiato = state.sel.gruppoId !== sel.gruppoId || state.sel.topicId !== sel.topicId;
  const avviso = state.gruppi.length ? err.message : t('Nessun gruppo attivo: sei in pausa o non sei ancora in un gruppo. Chiedi al gestore.');
  $('#offline').textContent = t(avviso);
  $('#offline').hidden = state.gruppi.length > 0;
  if (cambiato && state.gruppi.length) {
    toast(t('{0}: passo a un altro gruppo', t(err.message)));
    refreshAgain = true;
  }
  render();
}

async function doRefresh() {
  const sel = { ...state.sel };
  const user = state.auth.userId;
  try {
    const items = sel.vista
      ? await api(`/lista/${sel.vista}`, { query: { user_id: user } })
      : await api('/lista', { query: { gruppo_id: sel.gruppoId, topic_id: sel.topicId, user_id: user } });
    loadConteggi();
    if (sel.vista !== state.sel.vista || sel.gruppoId !== state.sel.gruppoId ||
        sel.topicId !== state.sel.topicId) return; // cambiato nel frattempo
    state.items = items;
    save(cacheKey(), items);
    save(`${cacheKey()}.at`, Date.now());
    $('#offline').hidden = true;
    renderLista();
  } catch (err) {
    if (err instanceof AuthError) return handleError(err);
    // il server ha risposto: non è un problema di rete
    if (err.status === 403 || err.status === 404) return gruppoNonPiuMio(sel, err);
    const at = load(`${cacheKey()}.at`);
    $('#offline').textContent = at
      ? t('Server non raggiungibile: lista aggiornata alle {0}', new Date(at).toLocaleTimeString(LOCALE, { hour: '2-digit', minute: '2-digit' }))
      : t('Server non raggiungibile');
    $('#offline').hidden = false;
  }
}

async function loadConteggi() {
  try {
    const conteggi = await api('/lista/conteggi', { query: { user_id: state.auth.userId } });
    if (JSON.stringify(conteggi) === JSON.stringify(state.conteggi)) return;
    state.conteggi = conteggi;
    renderNav();
  } catch {
    // i conteggi sono solo informativi
  }
}

function categoriaLabel(item) {
  const nome = item.categoria_nome || '';
  const effimera = !item.categoria_id && nome;
  return effimera ? nome.toLowerCase() : nome;
}

function sectionLabel(item) {
  if (item.deleted) return t('Cancellati');
  if (item.comprato) return t('Nel carrello');
  if (!item.disponibile) return t('Non disponibili');
  return categoriaLabel(item) || t('Senza categoria');
}

function itemClass(item) {
  if (item.deleted) return 'deleted';
  if (!item.disponibile) return 'unavailable';
  if (item.comprato) return 'bought';
  return '';
}

function renderItem(item) {
  const cls = itemClass(item);
  const mark = { deleted: '↺', unavailable: '✕', bought: '✓' }[cls] || '🗑️';
  const sameUser = item.user_initials === item.buyer_initials;
  // voce di Alexa: il tap sulle iniziali la intesta a chi tocca, un secondo tap la restituisce ad AX
  const autoreAx = item.ax === 'libero' ? 'prendi' : (item.ax === 'preso' && item.creato_da === state.auth?.userId ? 'rendi' : '');
  const showCreator = cls !== 'bought' || !sameUser || autoreAx === 'rendi';
  const creator = showCreator ? `<span class="initials"${autoreAx ? ` data-autore="${autoreAx}"` : ''}>${esc(item.user_initials || '?')}</span>` : '';
  const buyer = cls === 'bought'
    ? `<span class="initials buyer">${esc(item.buyer_initials || item.comprato)}</span>`
    : '';
  // nelle viste trasversali la sezione è il gruppo/topic: la categoria va sulla riga
  const categoria = state.sel.vista && categoriaLabel(item)
    ? `<div class="item-cat">${item.categoria_id ? '▣' : '◌'} ${esc(categoriaLabel(item))}</div>`
    : '';

  const check = state.selezione ? `<span class="sel-check">${state.selezione.has(item.id) ? '☑' : '☐'}</span>` : '';
  return `<li class="item ${cls} ${state.pending.has(item.id) ? 'pending' : ''}${state.selezione?.has(item.id) ? ' selected' : ''}" data-id="${item.id}">
    <button class="item-main" data-action="tap">
      ${check}${creator}
      <span class="item-text"><div class="item-nome">${item.oggi ? `<span class="oggi-badge" title="${t('Oggi')}">🔥</span> ` : ''}${esc(item.nome)}</div>${categoria}</span>
      <span class="mark${cls === 'deleted' || cls === '' ? ' mark-del' : ''}">${mark}</span>
      ${buyer}
    </button>
    ${item.has_foto ? `<button class="icon-btn item-foto" data-action="foto" aria-label="${t('Foto')}">🖼️</button>` : ''}
    ${(item.gtin || isWebLink(item.link_url)) ? `<button class="icon-btn item-info" data-action="info" aria-label="${t('Info prodotto')}">ℹ️</button>` : ''}
    <button class="icon-btn item-more" data-action="more" aria-label="${t('Azioni')}">⋯</button>
  </li>`;
}

function renderLista() {
  let html = '';
  let lastSection = null;
  for (const item of state.items) {
    if (state.sel.vista) {
      const section = `${item.gruppo_id}.${item.topic_id}`;
      if (section !== lastSection) {
        const color = contextColor(item.gruppo_id, item.topic_id);
        html += `<li><button class="context" style="background:${color}" data-gruppo="${item.gruppo_id}" data-topic="${item.topic_id}">▸ ${esc(item.nome_contesto)}</button></li>`;
        lastSection = section;
      }
    } else {
      const section = sectionLabel(item);
      if (section !== lastSection) {
        html += `<li class="section">${esc(section)}</li>`;
        lastSection = section;
      }
    }
    html += renderItem(item);
  }
  $('#lista').innerHTML = html;
  $('#empty').hidden = state.items.length > 0 || !state.auth;
}

// Lista in cui finiscono gli articoli aggiunti (anche dalle viste Tutti / Miei)
function destinazioneLabel() {
  const gruppo = currentGruppo();
  const topic = currentTopic();
  if (!gruppo) return '';
  return `${gruppo.nome}${gruppo.id !== 0 && topic ? ` • ${topic.nome}` : ''}`;
}

function render() {
  const gruppo = currentGruppo();
  const topic = currentTopic();
  const destinazione = destinazioneLabel();
  if (state.sel.vista) {
    $('#title-main').textContent = VISTE[state.sel.vista];
    $('#title-sub').textContent = '';
    $('#add-input').placeholder = destinazione ? t('Aggiungi a {0}…', destinazione) : t('Aggiungi…');
  } else {
    $('#title-main').textContent = gruppo ? gruppo.nome : 'Spesa';
    $('#title-sub').textContent = gruppo && gruppo.id !== 0 && topic ? topic.nome : '';
    $('#add-input').placeholder = t('Aggiungi… (più articoli separati da virgola)');
  }
  renderNav();
  renderLista();
}

function findItem(id) {
  return state.items.find((i) => i.id === id);
}

async function runOnItem(item, request) {
  state.pending.add(item.id);
  renderLista();
  try {
    await request();
  } catch (err) {
    handleError(err);
  } finally {
    state.pending.delete(item.id);
    await refreshLista();
    renderLista();
  }
}

function tapItem(item) {
  const user = state.auth.userId;
  if (item.deleted) {
    return runOnItem(item, () => api(`/lista/${item.id}/restore`, {
      method: 'POST', query: { gruppo_id: item.gruppo_id, user_id: user }
    }));
  }
  if (!item.disponibile) {
    return runOnItem(item, () => api(`/lista/${item.id}/disponibile`, {
      method: 'PATCH', body: { gruppo_id: item.gruppo_id, user_id: user, disponibile: true }
    }));
  }
  // si manda lo stato voluto, non "inverti": la spunta di chi arriva secondo non rimette l'articolo da comprare
  const comprato = !item.comprato;
  // spunta ottimistica: il risultato vero arriva dal refresh
  item.comprato = item.comprato ? '' : initialsOf(state.auth.firstName);
  item.buyer_initials = item.comprato;
  return runOnItem(item, async () => {
    const esito = await api(`/lista/${item.id}/toggle`, {
      method: 'PATCH', body: { gruppo_id: item.gruppo_id, user_id: user, comprato }
    });
    if (esito.gia_preso) toast(t('Già preso da {0}', esito.gia_preso));
  });
}

function cambiaAutore(item, prendi) {
  return runOnItem(item, async () => {
    const esito = await api(`/lista/${item.id}/autore`, {
      method: 'PATCH', body: { gruppo_id: item.gruppo_id, user_id: state.auth.userId, prendi }
    });
    if (esito.gia_preso) toast(t('Già preso da {0}', esito.gia_preso));
  });
}

let menuItem = null;
// ---------- preferiti: stesso backup (GET/PUT /utente/config/preferiti) dell'app Android ----------
// Un preferito coincide con un articolo solo se hanno lo stesso nome, categoria, link e barcode (come FavoritesStore.kt):
// un articolo scritto a mano resta generico e non è "il" preferito specifico solo perché il nome è uguale.
const preferitoCoincide = (f, item) => (
  f.description === item.nome &&
  (f.categoryId || 0) === (item.categoria_id || 0) &&
  (f.yukaLink || '') === (item.link_url || '') &&
  (f.gtin || '') === (item.gtin || '')
);

async function leggiPreferiti() {
  try {
    const backup = await api('/utente/config/preferiti', { query: { user_id: state.auth.userId } });
    save('spesa.preferiti', backup);
    return backup;
  } catch (err) {
    if (err.status !== 404) throw err;
    return { schemaVersion: 1, kind: 'favorites-backup', userId: state.auth.userId, lastBackupAt: '', favorites: [] };
  }
}

function aggiornaVocePreferito(item, backup) {
  const preferito = (backup?.favorites || []).some((f) => preferitoCoincide(f, item));
  $('#item-preferito').textContent = preferito ? t('★ Togli dai preferiti') : t('☆ Aggiungi ai preferiti');
}

function nuovoPreferito(item) {
  return {
    id: crypto.randomUUID(),
    description: item.nome,
    categoryId: item.categoria_id || 0,
    categoryName: item.categoria_nome || '',
    categoryEphemeral: !item.categoria_id && Boolean(item.categoria_nome),
    yukaLink: item.link_url || '',
    gtin: item.gtin || undefined,
    telegramPhotoId: item.picture_id || undefined,
    telegramPhotoFileName: item.picture_file_name || undefined,
    telegramPhotoDate: item.picture_date || undefined
  };
}

async function salvaBackupPreferiti(backup) {
  backup.lastBackupAt = new Date().toISOString();
  await api('/utente/config/preferiti', { method: 'PUT', body: { user_id: state.auth.userId, backup } });
  save('spesa.preferiti', backup);
}

async function togglePreferito(item) {
  const backup = await leggiPreferiti();
  // Con nomi uguali ma prodotti diversi se ne toglie UNO solo: prima quello con stesso GTIN/link, poi il primo che coincide.
  const vicinanza = (f) => (f.gtin && f.gtin === item.gtin ? 2 : 0) + (f.yukaLink && f.yukaLink === item.link_url ? 1 : 0);
  const candidati = backup.favorites.filter((f) => preferitoCoincide(f, item));
  const daTogliere = candidati.sort((a, b) => vicinanza(b) - vicinanza(a))[0];
  const rimasti = daTogliere ? backup.favorites.filter((f) => f !== daTogliere) : backup.favorites;
  const aggiunto = !daTogliere;
  backup.favorites = aggiunto ? [...rimasti, nuovoPreferito(item)] : rimasti;
  await salvaBackupPreferiti(backup);
  toast(aggiunto ? t('Aggiunto ai preferiti') : t('Rimosso dai preferiti'));
  if (helper.open && helper.tab === 'preferiti') loadHelper();
}

function openItemMenu(item) {
  menuItem = item;
  $('#item-title').textContent = item.nome;
  $('#item-foto').textContent = item.has_foto ? t('🖼️ Vedi/cambia foto') : t('📷 Aggiungi foto');
  $('#item-disponibile').textContent = item.disponibile ? t('🚫 Segna non disponibile') : t('✅ Segna disponibile');
  aggiornaVocePreferito(item, load('spesa.preferiti'));
  leggiPreferiti().then((backup) => {
    if (menuItem === item && $('#dlg-item').open) aggiornaVocePreferito(item, backup);
  }).catch(() => {});
  $('#item-oggi').textContent = item.oggi ? t('❎ Togli da Oggi') : t('🔥 Segna Oggi (urgente)');
  $('#item-delete').textContent = item.deleted ? t('↺ Rimetti in lista') : t('🗑️ Elimina');
  $('#dlg-item').showModal();
}

$('#dlg-item').addEventListener('close', () => {
  const action = $('#dlg-item').returnValue;
  const item = menuItem;
  $('#dlg-item').returnValue = '';
  if (!item || !action) return;
  const user = state.auth.userId;

  if (action === 'modifica') {
    openEditItemDialog(item);
  } else if (action === 'foto') {
    openFotoDialog(item);
  } else if (action === 'info') {
    openInfoDialog(item);
  } else if (action === 'disponibile') {
    runOnItem(item, () => api(`/lista/${item.id}/disponibile`, {
      method: 'PATCH', body: { gruppo_id: item.gruppo_id, user_id: user, disponibile: !item.disponibile }
    }));
  } else if (action === 'preferito') {
    runOnItem(item, () => togglePreferito(item));
  } else if (action === 'oggi') {
    runOnItem(item, () => api(`/lista/${item.id}/oggi`, {
      method: 'PATCH', body: { gruppo_id: item.gruppo_id, user_id: user, oggi: !item.oggi }
    }));
  } else if (action === 'delete') {
    const path = item.deleted ? `/lista/${item.id}/restore` : `/lista/${item.id}`;
    runOnItem(item, () => api(path, {
      method: item.deleted ? 'POST' : 'DELETE', query: { gruppo_id: item.gruppo_id, user_id: user }
    }));
  }
});

$('#lista').addEventListener('click', (e) => {
  const context = e.target.closest('button.context');
  if (context) {
    const gruppoId = Number(context.dataset.gruppo), topicId = Number(context.dataset.topic);
    if (state.sel.vista) {
      // in Tutti/Miei: solo destinazione di default per i nuovi articoli, vista invariata
      state.sel = { ...state.sel, gruppoId, topicId };
      save('spesa.sel', state.sel);
      loadCategorie();
      render();
      return;
    }
    return selectContext(gruppoId, topicId);
  }
  const btn = e.target.closest('button[data-action]');
  const li = e.target.closest('.item');
  if (!btn || !li) return;
  const item = findItem(Number(li.dataset.id));
  if (!item || state.pending.has(item.id)) return;
  if (state.selezione) return toggleSelezione(item.id);
  const autore = e.target.closest('[data-autore]');
  if (autore) return cambiaAutore(item, autore.dataset.autore === 'prendi');
  if (btn.dataset.action === 'tap' && e.target.closest('.mark-del')) {
    // icona cestino/ripristino: toggle cancellazione
    runOnItem(item, () => item.deleted
      ? api(`/lista/${item.id}/restore`, { method: 'POST', query: { gruppo_id: item.gruppo_id, user_id: state.auth.userId } })
      : api(`/lista/${item.id}`, { method: 'DELETE', query: { gruppo_id: item.gruppo_id, user_id: state.auth.userId } }));
  } else if (btn.dataset.action === 'tap') tapItem(item);
  else if (btn.dataset.action === 'foto') openFotoDialog(item);
  else if (btn.dataset.action === 'info') openInfoDialog(item);
  else openItemMenu(item);
});

// ---------- modifica articolo: nome, categoria, sposta gruppo/topic ----------

let editItem = null;
let editItems = null; // modifica multipla: articoli selezionati della stessa lista

// Un solo menu con tutti i record "Gruppo · Topic" visibili dall'utente (niente cascata gruppo->topic).
function populateDestinazioni(select, gruppoIdSelezionato, topicIdSelezionato) {
  select.innerHTML = state.gruppi.map((g) => {
    if (g.id === 0) return `<option value="0:0">${esc(g.nome)}</option>`;
    const topics = state.topics[g.id] || [{ topic_id: 0, nome: 'Principale' }];
    return topics.map((t) => (
      `<option value="${g.id}:${t.topic_id}">${esc(g.nome)} · ${esc(t.nome)}</option>`
    )).join('');
  }).join('');
  select.value = `${gruppoIdSelezionato}:${topicIdSelezionato}`;
}

function populateEditDestinazioni(gruppoIdSelezionato, topicIdSelezionato) {
  populateDestinazioni($('#edit-item-destinazione'), gruppoIdSelezionato, topicIdSelezionato);
}

function destinazioneEditSelezionata() {
  const [gruppoId, topicId] = $('#edit-item-destinazione').value.split(':').map(Number);
  return { gruppoId, topicId };
}

// <option> delle categorie: valore "e:nome" per le effimere, id per le fisse
function categoriaOptions(categorie) {
  return [...categorie].sort((a, b) => a.nome.localeCompare(b.nome, 'it')).map((c) => (
    c.effimera
      ? `<option value="e:${esc(c.nome)}">◌ ${esc(c.nome.toLowerCase())}</option>`
      : `<option value="${c.id}">${esc(c.nome)}</option>`
  )).join('');
}

// Preseleziona la categoria suggerita da un negozio (es. "(Para)farmacia") se la lista ne ha una con quel nome
function preselezionaCategoria(select, nome) {
  const cerca = String(nome || '').trim().toLowerCase();
  if (!cerca) return false;
  const opzione = [...select.options].find((o) => o.value && o.textContent.replace(/^◌\s*/, '').trim().toLowerCase() === cerca);
  if (opzione) select.value = opzione.value;
  return Boolean(opzione);
}

// Applica la categoria scelta a un nuovo articolo: effimera = sintassi "nome & categoria" del bot
function applicaCategoria(body, nome, categoria) {
  if (categoria.startsWith('e:')) return { ...body, nome: `${nome} & ${categoria.slice(2)}` };
  return { ...body, nome, ...(categoria && { categoria_id: Number(categoria) }) };
}

async function populateEditCategorie(gruppoId, topicId, selected) {
  const sel = $('#edit-item-categoria');
  sel.innerHTML = `<option value="">${editItems ? t('— invariata —') : t('Nessuna categoria')}</option>`;
  try {
    const categorie = await api('/categorie', { query: { gruppo_id: gruppoId, topic_id: topicId, user_id: state.auth.userId } });
    sel.innerHTML += categoriaOptions(categorie);
  } catch {
    // il selettore resta con la sola opzione t("Nessuna categoria")
  }
  // la categoria di partenza resta selezionabile anche se la destinazione non la elenca
  if (selected && ![...sel.options].some((o) => o.value === selected) && editItem?.categoria_nome) {
    const effimera = selected.startsWith('e:');
    sel.innerHTML += `<option value="${esc(selected)}">${effimera ? '◌ ' : ''}${esc(editItem.categoria_nome)}</option>`;
  }
  sel.value = selected || '';
}

// Nessuna categoria selezionata = non si invia categoria_id (come l'app Android):
// l'endpoint non supporta la rimozione esplicita di una categoria già assegnata.
function categoriaValueDiItem(item) {
  if (item.categoria_id) return String(item.categoria_id);
  if (item.categoria_nome) return `e:${item.categoria_nome}`;
  return '';
}

async function openEditItemDialog(item) {
  editItem = item;
  editItems = null;
  $('#edit-item-nome').hidden = false;
  $('#edit-item-nome').value = item.nome;
  populateEditDestinazioni(item.gruppo_id, item.topic_id);
  const { gruppoId, topicId } = destinazioneEditSelezionata();
  await populateEditCategorie(gruppoId, topicId, categoriaValueDiItem(item));
  $('#dlg-edit-item').showModal();
}

$('#edit-item-destinazione').addEventListener('change', async () => {
  const { gruppoId, topicId } = destinazioneEditSelezionata();
  // cambiare destinazione non deve azzerare la categoria già scelta
  await populateEditCategorie(gruppoId, topicId, $('#edit-item-categoria').value);
});

$('#edit-item-close').addEventListener('click', () => $('#dlg-edit-item').close());
$('#edit-item-cancel').addEventListener('click', () => $('#dlg-edit-item').close());

// Se il testo è un link a una scheda prodotto (CoopShop, Tigros, ...) restituisce l'anteprima;
// per qualsiasi altro testo, o se il link non si decodifica, null e il testo resta com'è.
async function prodottoDaLink(testo) {
  if (!/^https:\/\/\S+$/i.test(testo)) return null;
  toast(t('Leggo il link…'));
  try {
    const r = await api('/import/recipe/preview', { method: 'POST', body: { url: testo } });
    return r.kind === 'product' ? r : null;
  } catch (err) {
    if (err instanceof AuthError) throw err;
    return null;
  }
}

$('#edit-item-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const item = editItem;
  if (!item) return;

  let nomeNuovo = $('#edit-item-nome').value.trim();
  if (!nomeNuovo) return toast(t('Inserisci un nome'));
  // un link di negozio al posto del nome diventa nome, barcode e foto del prodotto
  const prodotto = editItems ? null : await prodottoDaLink(nomeNuovo);
  if (prodotto) nomeNuovo = prodotto.title;
  const { gruppoId: gruppoNuovo, topicId: topicNuovo } = destinazioneEditSelezionata();
  const categoriaValue = $('#edit-item-categoria').value;

  let nomeBody = nomeNuovo;
  let categoriaIdBody;
  if (categoriaValue.startsWith('e:')) {
    nomeBody = `${nomeNuovo} & ${categoriaValue.slice(2)}`;
  } else if (categoriaValue) {
    categoriaIdBody = Number(categoriaValue);
  }

  $('#dlg-edit-item').close();
  const extra = prodotto ? { gtin: prodotto.gtin || undefined, foto_url: prodotto.image_url || undefined } : {};
  const modifica = { gruppoId: gruppoNuovo, topicId: topicNuovo, categoriaValue, nomeNuovo, nomeBody, categoriaIdBody, extra };
  if (editItems) return applicaMultipla(editItems, modifica);
  if (!modificaNecessaria(item, modifica)) return;
  await runOnItem(item, () => applicaModifica(item, modifica));
});

function modificaNecessaria(item, m) {
  return m.gruppoId !== item.gruppo_id || m.topicId !== item.topic_id ||
    m.nomeNuovo !== item.nome || m.categoriaValue !== categoriaValueDiItem(item);
}

// Applica a un articolo le due PATCH esistenti (sposta, poi nome/categoria), solo se servono.
async function applicaModifica(item, m) {
  const user = state.auth.userId;
  if (m.gruppoId !== item.gruppo_id || m.topicId !== item.topic_id) {
    await api(`/lista/${item.id}/topic`, {
      method: 'PATCH', body: { gruppo_id: m.gruppoId, topic_id: m.topicId, user_id: user }
    });
    item.gruppo_id = m.gruppoId;
    item.topic_id = m.topicId;
  }
  if (m.nomeNuovo !== item.nome || m.categoriaValue !== categoriaValueDiItem(item)) {
    const body = { nome: m.nomeBody, user_id: user, ...m.extra };
    if (m.categoriaIdBody !== undefined) body.categoria_id = m.categoriaIdBody;
    const r = await api(`/lista/${item.id}`, { method: 'PATCH', body });
    if (m.extra?.foto_url && !r.foto) toast(t('Aggiornato, ma la foto non è stata salvata'));
  }
}

// ---------- selezione multipla (stessa lista): assegna categoria e/o lista ----------

function aggiornaBarraSelezione() {
  document.body.classList.toggle('selecting', Boolean(state.selezione));
  $('#sel-count').textContent = state.selezione ? t('{0} selezionati', state.selezione.size) : '';
  $('#sel-edit').disabled = !state.selezione?.size;
  $('#sel-unisci').disabled = (state.selezione?.size || 0) < 2;
}

function entraSelezione() {
  state.selezione = new Set();
  aggiornaBarraSelezione();
  renderLista();
}

function esciSelezione() {
  if (!state.selezione) return;
  state.selezione = null;
  aggiornaBarraSelezione();
  renderLista();
}

function toggleSelezione(id) {
  if (state.selezione.has(id)) state.selezione.delete(id);
  else state.selezione.add(id);
  aggiornaBarraSelezione();
  renderLista();
}

async function openEditMultiplaDialog() {
  const items = state.items.filter((i) => state.selezione.has(i.id));
  if (!items.length) return;
  editItems = items;
  editItem = items[0];
  $('#edit-item-nome').hidden = true;
  $('#edit-item-nome').value = items[0].nome; // non modificato: il campo è nascosto
  populateEditDestinazioni(items[0].gruppo_id, items[0].topic_id);
  await populateEditCategorie(items[0].gruppo_id, items[0].topic_id, '');
  $('#dlg-edit-item').showModal();
}

async function applicaMultipla(items, m) {
  items.forEach((i) => state.pending.add(i.id));
  renderLista();
  let ok = 0;
  // la selezione è di una sola lista: se cambia destinazione si sposta tutto con una sola richiesta
  // (il server manda un solo messaggio per lista), poi restano solo le eventuali categorie
  if (m.gruppoId !== items[0].gruppo_id || m.topicId !== items[0].topic_id) {
    try {
      await api('/lista/sposta', {
        method: 'PATCH',
        body: { item_ids: items.map((i) => i.id), gruppo_id: m.gruppoId, topic_id: m.topicId, user_id: state.auth.userId }
      });
      items.forEach((i) => { i.gruppo_id = m.gruppoId; i.topic_id = m.topicId; });
    } catch (err) {
      items.forEach((i) => state.pending.delete(i.id));
      renderLista();
      return handleError(err);
    }
  }
  for (const item of items) {
    try {
      // categoria "invariata" (valore vuoto) = categoria attuale dell'articolo
      const categoriaValue = m.categoriaValue || categoriaValueDiItem(item);
      const nome = categoriaValue.startsWith('e:') ? `${item.nome} & ${categoriaValue.slice(2)}` : item.nome;
      await applicaModifica(item, {
        ...m, categoriaValue, nomeNuovo: item.nome, nomeBody: nome,
        categoriaIdBody: m.categoriaValue && !m.categoriaValue.startsWith('e:') ? Number(m.categoriaValue) : undefined
      });
      ok += 1;
    } catch (err) {
      if (err instanceof AuthError) return handleError(err);
    }
  }
  items.forEach((i) => state.pending.delete(i.id));
  if (ok < items.length) toast(t('{0} su {1} aggiornati', ok, items.length));
  esciSelezione();
  await refreshLista();
}

$('#sel-edit').addEventListener('click', openEditMultiplaDialog);

// Unisci due articoli doppi: il server calcola il risultato (anteprima), si conferma o si cambia il nome
let unisciIds = null;

async function openUnisciDialog() {
  const items = state.items.filter((i) => state.selezione?.has(i.id));
  if (items.length < 2) return;
  const { gruppo_id: gruppoId } = items[0];
  unisciIds = items.map((i) => i.id);
  try {
    const r = await api('/lista/unisci', {
      method: 'POST',
      body: { gruppo_id: gruppoId, user_id: state.auth.userId, ids: unisciIds, anteprima: true }
    });
    $('#unisci-nome').value = r.nome;
    $('#unisci-nomi').innerHTML = items.map((i) => `<option value="${esc(i.nome)}">`).join('');
    const parti = [
      r.gtin ? t('Barcode {0}', r.gtin) : t('Nessun barcode'),
      r.link_url ? t('link') : '',
      r.foto ? t('foto') : '',
      r.categoria_id ? t('categoria') : ''
    ].filter(Boolean);
    $('#unisci-riepilogo').textContent = t('Risultato: {0}', parti.join(' · '));
    $('#dlg-unisci').showModal();
  } catch (err) {
    unisciIds = null;
    handleError(err);
  }
}

$('#sel-unisci').addEventListener('click', openUnisciDialog);
$('#unisci-close').addEventListener('click', () => $('#dlg-unisci').close());
$('#unisci-cancel').addEventListener('click', () => $('#dlg-unisci').close());
$('#unisci-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const items = state.items.filter((i) => unisciIds?.includes(i.id));
  if (items.length < 2) return;
  $('#dlg-unisci').close();
  try {
    await api('/lista/unisci', {
      method: 'POST',
      body: { gruppo_id: items[0].gruppo_id, user_id: state.auth.userId, ids: unisciIds, nome: $('#unisci-nome').value.trim() }
    });
    toast(t('Articoli uniti'));
    esciSelezione();
    await refreshLista();
  } catch (err) {
    handleError(err);
  }
});
$('#sel-cancel').addEventListener('click', esciSelezione);

// ---------- foto articolo: carica da file, trascina o incolla ----------

let fotoItem = null;
let fotoBlobUrl = null;

function resetFotoPreview() {
  if (fotoBlobUrl) { URL.revokeObjectURL(fotoBlobUrl); fotoBlobUrl = null; }
  $('#foto-img').hidden = true;
  $('#foto-img').src = '';
}

async function openFotoDialog(item) {
  fotoItem = item;
  resetFotoPreview();
  $('#foto-title').textContent = item.nome;
  $('#foto-delete').hidden = !item.has_foto;
  $('#foto-loading').hidden = !item.has_foto;
  $('#dlg-foto').showModal();
  if (item.has_foto) await showFotoPreview(item.id);
}

async function showFotoPreview(itemId) {
  $('#foto-loading').hidden = false;
  try {
    const url = await fetchFotoBlobUrl(itemId);
    if (!fotoItem || fotoItem.id !== itemId) return; // dialog chiuso o cambiato nel frattempo
    if (url) {
      fotoBlobUrl = url;
      $('#foto-img').src = url;
      $('#foto-img').hidden = false;
    }
  } catch (err) {
    handleError(err);
  } finally {
    $('#foto-loading').hidden = true;
  }
}

async function uploadFoto(file) {
  if (!fotoItem || !file.type.startsWith('image/')) return;
  const item = fotoItem;
  $('#foto-loading').hidden = false;
  try {
    await apiUpload(`/lista/${item.id}/foto`, { query: { user_id: state.auth.userId }, file });
    item.has_foto = true;
    resetFotoPreview();
    await showFotoPreview(item.id);
    $('#foto-delete').hidden = false;
    toast(t('📷 Foto salvata'));
    refreshLista();
  } catch (err) {
    $('#foto-loading').hidden = true;
    handleError(err);
  }
}

for (const id of ['#foto-input', '#foto-camera']) {
  $(id).addEventListener('change', () => {
    const file = $(id).files[0];
    $(id).value = '';
    if (file) uploadFoto(file);
  });
}

const fotoDrop = $('#foto-drop');
['dragenter', 'dragover'].forEach((ev) => fotoDrop.addEventListener(ev, (e) => {
  e.preventDefault();
  fotoDrop.classList.add('drag');
}));
['dragleave', 'drop'].forEach((ev) => fotoDrop.addEventListener(ev, (e) => {
  e.preventDefault();
  fotoDrop.classList.remove('drag');
}));
fotoDrop.addEventListener('drop', (e) => {
  const file = [...(e.dataTransfer?.files || [])].find((f) => f.type.startsWith('image/'));
  if (file) uploadFoto(file);
});

// incolla con Ctrl+V mentre il dialog foto è aperto
document.addEventListener('paste', (e) => {
  if (!$('#dlg-foto').open || !fotoItem) return;
  const item = [...(e.clipboardData?.items || [])].find((i) => i.type.startsWith('image/'));
  if (!item) return;
  e.preventDefault();
  const file = item.getAsFile();
  if (file) uploadFoto(file);
});

$('#foto-delete').addEventListener('click', async () => {
  if (!fotoItem || !confirm(t('Rimuovere la foto?'))) return;
  try {
    await api(`/lista/${fotoItem.id}/foto`, { method: 'DELETE', query: { user_id: state.auth.userId } });
    fotoItem.has_foto = false;
    resetFotoPreview();
    $('#foto-delete').hidden = true;
    toast(t('🗑️ Foto rimossa'));
    refreshLista();
  } catch (err) {
    handleError(err);
  }
});

$('#foto-close').addEventListener('click', () => $('#dlg-foto').close());
$('#dlg-foto').addEventListener('close', () => {
  resetFotoPreview();
  fotoItem = null;
});

// ---------- scanner barcode: fotocamera ----------
// Con BarcodeDetector (Chrome/Android) la lettura è continua sul video. Senza (Safari/iOS)
// si scatta un fotogramma o si sceglie una foto, e la decodifica la fa il server (POST /carte/scan).

const SCAN_FORMATI = ['ean_13', 'ean_8', 'upc_a', 'upc_e', 'code_128', 'code_39', 'itf', 'codabar', 'qr_code'];
let scanStream = null;
let scanTimer = null;
let scanResolve = null;
let scanResult = null;
let scanFormato = null; // formato rilevato dallo scanner dell'ultima scansione riuscita
let scanDetector = null;
let scanBusy = false;

async function getDetector() {
  if (!('BarcodeDetector' in window)) return null;
  try {
    const supported = await BarcodeDetector.getSupportedFormats();
    const formats = SCAN_FORMATI.filter((f) => supported.includes(f));
    return formats.length ? new BarcodeDetector({ formats }) : null;
  } catch { return null; }
}

function setScanStatus(text) { $('#scan-status').textContent = text || ''; }

function stopScan() {
  clearTimeout(scanTimer);
  scanTimer = null;
  if (scanStream) scanStream.getTracks().forEach((t) => t.stop());
  scanStream = null;
  $('#scan-video').srcObject = null;
}

function finishScan(code, formato = null) {
  scanResult = code;
  scanFormato = code ? formato : null;
  if ($('#dlg-scan').open) $('#dlg-scan').close();
}

async function detectLoop() {
  const video = $('#scan-video');
  if (!scanStream || !scanDetector) return;
  try {
    if (video.readyState >= 2) {
      const found = await scanDetector.detect(video);
      if (found.length && found[0].rawValue) return finishScan(found[0].rawValue, found[0].format);
    }
  } catch { /* fotogramma non leggibile: si riprova */ }
  scanTimer = setTimeout(detectLoop, 250);
}

// Decodifica un'immagine ferma: prima in locale se possibile, poi sul server.
async function decodeImage(blob) {
  if (scanDetector) {
    try {
      const bmp = await createImageBitmap(blob);
      const found = await scanDetector.detect(bmp);
      if (found.length && found[0].rawValue) return { codice: found[0].rawValue, formato: found[0].format };
    } catch { /* ripiego sul server */ }
  }
  const file = blob instanceof File ? blob : new File([blob], 'scan.jpg', { type: blob.type || 'image/jpeg' });
  const res = await apiUpload('/carte/scan', { file, field: 'immagine' });
  return { codice: res.codice, formato: res.formato };
}

async function decodeAndFinish(blob) {
  if (scanBusy) return;
  scanBusy = true;
  setScanStatus(t('Decodifico…'));
  try {
    const r = await decodeImage(blob);
    finishScan(r.codice, r.formato);
  } catch (err) {
    if (err instanceof AuthError) { finishScan(null); return handleError(err); }
    setScanStatus(t('Nessun codice trovato, riprova.'));
  } finally {
    scanBusy = false;
  }
}

// Apre lo scanner; risolve col testo del codice, o null se annullato.
async function scanBarcode(title = t('Scansiona barcode')) {
  scanResult = null;
  scanBusy = false;
  $('#scan-title').textContent = title;
  setScanStatus(t('Avvio la fotocamera…'));
  $('#scan-shot').hidden = true;
  $('#scan-video').hidden = false;
  $('#dlg-scan').showModal();

  scanDetector = await getDetector();
  try {
    if (!navigator.mediaDevices?.getUserMedia) throw new Error('no-camera-api');
    scanStream = await navigator.mediaDevices.getUserMedia({
      video: { facingMode: { ideal: 'environment' } },
      audio: false
    });
    if (!$('#dlg-scan').open) { stopScan(); return null; } // chiuso durante il consenso
    const video = $('#scan-video');
    video.srcObject = scanStream;
    await video.play().catch(() => {});
    if (scanDetector) {
      setScanStatus(t('Inquadra il codice a barre'));
      detectLoop();
    } else {
      setScanStatus(t('Inquadra il codice e premi Scatta'));
      $('#scan-shot').hidden = false;
    }
  } catch (err) {
    $('#scan-video').hidden = true;
    setScanStatus(err?.name === 'NotAllowedError'
      ? t('Permesso fotocamera negato: usa "Da foto".')
      : t('Fotocamera non disponibile: usa "Da foto".'));
  }

  return new Promise((resolve) => { scanResolve = resolve; });
}

$('#dlg-scan').addEventListener('close', () => {
  stopScan();
  const resolve = scanResolve;
  scanResolve = null;
  if (resolve) resolve(scanResult);
});
$('#scan-close').addEventListener('click', () => $('#dlg-scan').close());

$('#scan-shot').addEventListener('click', () => {
  const video = $('#scan-video');
  if (!video.videoWidth) return;
  const canvas = document.createElement('canvas');
  canvas.width = video.videoWidth;
  canvas.height = video.videoHeight;
  canvas.getContext('2d').drawImage(video, 0, 0);
  canvas.toBlob((blob) => { if (blob) decodeAndFinish(blob); }, 'image/jpeg', 0.9);
});

$('#scan-file').addEventListener('change', () => {
  const file = $('#scan-file').files[0];
  $('#scan-file').value = '';
  if (file) decodeAndFinish(file);
});

// Mentre si mostra una carta alla cassa lo schermo non deve spegnersi.
let wakeLock = null;
async function keepAwake(on) {
  try {
    if (on) {
      wakeLock = await navigator.wakeLock?.request('screen');
    } else if (wakeLock) {
      await wakeLock.release();
      wakeLock = null;
    }
  } catch { /* non supportato o negato: nessun problema */ }
}

// ---------- aggiungi prodotto da barcode ----------
// Il GTIN letto viene inviato con l'articolo; il nome è quello di OpenFoodFacts (modificabile).

let addGtin = '';
let addLink = '';
let addFotoUrl = '';

$('#add-input').addEventListener('input', () => {
  if (!$('#add-input').value.trim()) { addGtin = ''; addLink = ''; addFotoUrl = ''; }
});

// Un link di negozio (CoopShop, Tigros) incollato nella barra diventa nome, barcode, foto e link del prodotto:
// si sceglie la categoria e si preme Invio. Senza EAN valido il prodotto entra senza barcode.
async function leggiLinkNellaBarra() {
  const input = $('#add-input');
  const prodotto = await prodottoDaLink(input.value.trim());
  if (!prodotto) return false;
  input.value = prodotto.title;
  addGtin = prodotto.gtin || '';
  addLink = prodotto.source_url || '';
  addFotoUrl = prodotto.image_url || '';
  const categoriaScelta = preselezionaCategoria($('#add-categoria'), prodotto.categoria);
  toast(categoriaScelta ? t('Prodotto letto, categoria {0}: controlla e aggiungi', prodotto.categoria)
    : addGtin ? t('Prodotto letto: scegli la categoria e aggiungi') : t('Prodotto letto, senza barcode valido: scegli la categoria e aggiungi'));
  input.focus();
  return true;
}

$('#add-input').addEventListener('paste', () => setTimeout(() => {
  if (/^https:\/\/\S+$/i.test($('#add-input').value.trim())) leggiLinkNellaBarra().catch(handleError);
}, 0));

$('#add-scan').addEventListener('click', async () => {
  const code = await scanBarcode(t('Scansiona un prodotto'));
  if (!code) return;
  if (!/^\d{8,14}$/.test(code)) { toast(t('Non è un barcode di prodotto')); return; }
  addGtin = code;
  const input = $('#add-input');
  try {
    const result = await fetchProductInfo(code);
    if (result.ok) {
      const p = result.data;
      const nome = [p.name, p.brand, p.quantity].filter(Boolean)
        .filter((v, i, a) => a.findIndex((w) => w.toLowerCase() === v.toLowerCase()) === i).join(' ');
      input.value = nome;
      toast(t('Prodotto trovato: controlla il nome e aggiungi'));
    } else {
      toast(result.message || t('Prodotto non trovato: scrivi il nome'));
    }
  } catch (err) {
    handleError(err);
  }
  input.focus();
});

// ---------- carte fedeltà: elenco, visualizzazione e aggiunta ----------

let carteDisponibili = [];
let cartaBlobUrl = null;

// Il codice a barre si disegna sul telefono (SVG), anche senza rete.
function svgCarta(carta) {
  const rettangoli = (riquadri) => riquadri.map(([x, y, w, h]) => `M${x} ${y}h${w}v${h}h${-w}z`).join('');
  let larghezza, altezza, percorso;
  if (carta.formato === 'qrcode') {
    if (!carta.matrice) return null;
    larghezza = altezza = carta.matrice.length + 8;
    percorso = rettangoli(carta.matrice.flatMap((riga, y) => [...riga].map((c, x) => (c === '1' ? [x + 4, y + 4, 1, 1] : null))).filter(Boolean));
  } else {
    const moduli = window.codifica(carta.formato, carta.codice);
    if (!moduli) return null;
    larghezza = moduli.length + 20;
    altezza = 50;
    percorso = rettangoli([...moduli.matchAll(/1+/g)].map((m) => [m.index + 10, 0, m[0].length, 50]));
  }
  const px = carta.formato === 'qrcode' ? 'width="480" height="480"' : 'width="640" height="300"';
  return `<svg xmlns="http://www.w3.org/2000/svg" ${px} viewBox="0 0 ${larghezza} ${altezza}" preserveAspectRatio="${carta.formato === 'qrcode' ? 'xMidYMid meet' : 'none'}" shape-rendering="crispEdges"><rect width="100%" height="100%" fill="#fff"/><path d="${percorso}"/></svg>`;
}

const fetchCartaBlobUrl = async (carta) => {
  const svg = svgCarta(carta);
  if (svg) return URL.createObjectURL(new Blob([svg], { type: 'image/svg+xml' }));
  return fetchBlobUrl(`/carte/${carta.id}/immagine?user_id=${state.auth.userId}`);  // il bot disegna i QR sul server
};

// La stessa regola del server (DataManager.carte_visibili): dentro un gruppo si vedono le mie carte (🟡, 🟢 se messe a
// disposizione di quel gruppo) e quelle altrui messe a disposizione di quel gruppo (🔵); fuori, tutte, le mie in giallo.
const gruppoAperto = () => (!state.sel.vista && state.sel.gruppoId) || null;

function cartaNelGruppo(carta) {
  const g = gruppoAperto();
  if (g === null) return false;
  const indice = Math.floor(g / Fonti.SCARTO);  // gli id dei gruppi portano lo scarto del loro server
  return (carta.gruppiDi?.[indice] || []).includes(g % Fonti.SCARTO);
}

function cartaMarker(carta) {
  if (!carta.mia) return '🔵';
  return cartaNelGruppo(carta) ? '🟢' : '🟡';
}

window.ridisegnaCarte = () => renderCarteList();  // per gestione.js: questo è un modulo, le sue funzioni non si vedono fuori

// Selezione per la stampa: null = elenco normale, altrimenti gli id spuntati.
let carteDaStampare = null;
let cartePdfFile = null;

function renderCarteList() {
  const scelta = carteDaStampare;
  $('#carte-list').innerHTML = carteDisponibili.map((c) => (
    `<li><button data-id="${c.id}"${scelta ? ` aria-pressed="${scelta.has(c.id)}"` : ''}>
      ${scelta ? `<span>${scelta.has(c.id) ? '☑️' : '⬜'}</span>` : ''}
      <span>${cartaMarker(c)}</span>
      <span class="grow">${esc(c.nome)}</span>
    </button></li>`
  )).join('');
  $('#carte-stampa-bar').hidden = !scelta;
  $('#carte-stampa').hidden = Boolean(scelta) || carteDisponibili.length === 0;
  $('#carte-new').hidden = Boolean(scelta);
  if (scelta) {
    $('#carte-stampa-crea').textContent = t('Crea PDF ({0})', scelta.size);
    $('#carte-stampa-crea').disabled = scelta.size === 0;
  }
  $('#carte-pdf-pronto').hidden = !cartePdfFile;
}

function impostaSelezioneCarte(scelta) {
  carteDaStampare = scelta;
  cartePdfFile = null;
  renderCarteList();
}

$('#carte-stampa').addEventListener('click', () => impostaSelezioneCarte(new Set()));
$('#carte-stampa-annulla').addEventListener('click', () => impostaSelezioneCarte(null));
$('#carte-stampa-tutte').addEventListener('click', () => {
  const tutte = carteDaStampare.size === carteDisponibili.length;
  impostaSelezioneCarte(new Set(tutte ? [] : carteDisponibili.map((c) => c.id)));
});

$('#carte-stampa-crea').addEventListener('click', async () => {
  const scelta = carteDaStampare;
  const ids = carteDisponibili.filter((c) => scelta.has(c.id)).map((c) => c.id);
  if (!ids.length) return;
  try {
    const url = new URL('/carte/pdf', location.origin);
    url.searchParams.set('user_id', state.auth.userId);
    url.searchParams.set('ids', ids.join(','));
    const res = await fetch(url, { headers: { Authorization: `Bearer ${state.auth.token}` }, cache: 'no-store' });
    if (!res.ok) {
      const data = await res.json().catch(() => ({}));
      throw new Error(data.error || t('Errore {0}', res.status));
    }
    const blob = await res.blob();
    // la selezione può essere cambiata o chiusa mentre il server preparava il file
    if (carteDaStampare !== scelta) return;
    cartePdfFile = new File([blob], 'carte-fedelta.pdf', { type: 'application/pdf' });
    renderCarteList();
  } catch (e) {
    toast(e.message);
  }
});

// Apertura e condivisione partono da un tocco dedicato: dopo l'attesa del server il browser le bloccherebbe.
$('#carte-pdf-apri').addEventListener('click', () => {
  window.open(URL.createObjectURL(cartePdfFile), '_blank');
});

$('#carte-pdf-invia').addEventListener('click', async () => {
  const file = cartePdfFile;
  if (navigator.canShare?.({ files: [file] })) {
    try { await navigator.share({ files: [file], title: t('Carte fedeltà') }); return; }
    catch (e) { if (e.name === 'AbortError') return; }
  }
  const a = document.createElement('a');
  a.href = URL.createObjectURL(file);
  a.download = file.name;
  document.body.appendChild(a);
  a.click();
  a.remove();
});

async function openCarteDialog() {
  carteDisponibili = [];
  impostaSelezioneCarte(null);
  $('#carte-empty').hidden = true;
  $('#dlg-carte').showModal();
  try {
    const tutte = await api('/carte/disponibili', { query: { user_id: state.auth.userId } });
    carteDisponibili = gruppoAperto() === null ? tutte : tutte.filter((c) => c.mia || cartaNelGruppo(c));
    $('#carte-empty').hidden = carteDisponibili.length > 0;
    renderCarteList();
  } catch (err) {
    $('#dlg-carte').close();
    handleError(err);
  }
}

$('#carte-close').addEventListener('click', () => $('#dlg-carte').close());

$('#carte-new').addEventListener('click', () => {
  $('#carta-new-form').reset();
  $('#dlg-carte').close();
  $('#dlg-carta-new').showModal();
});

function chiudiNuovaCarta() {
  cartaNewFormato = null;
  $('#dlg-carta-new').close();
  openCarteDialog();
}
$('#carta-new-close').addEventListener('click', chiudiNuovaCarta);
$('#carta-new-cancel').addEventListener('click', chiudiNuovaCarta);

let cartaNewFormato = null; // formato rilevato dalla scansione, se il codice non è stato modificato a mano
$('#carta-new-scan').addEventListener('click', async () => {
  // dialog sovrapposti: showModal sopra quello aperto, che resta con i campi compilati
  const code = await scanBarcode(t('Scansiona la carta'));
  if (code) { $('#carta-new-codice').value = code; cartaNewFormato = scanFormato; }
});
$('#carta-new-codice').addEventListener('input', () => { cartaNewFormato = null; });

$('#carta-new-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  try {
    await api('/carte', {
      method: 'POST',
      body: {
        user_id: state.auth.userId,
        nome: $('#carta-new-nome').value.trim(),
        codice: $('#carta-new-codice').value.trim(),
        formato: cartaNewFormato
      }
    });
    toast(t('Carta salvata'));
    chiudiNuovaCarta();
  } catch (err) {
    handleError(err);
  }
});

$('#carte-list').addEventListener('click', (e) => {
  const btn = e.target.closest('button[data-id]');
  if (!btn) return;
  const carta = carteDisponibili.find((c) => c.id === Number(btn.dataset.id));
  if (!carta) return;
  if (!carteDaStampare) { openCartaDialog(carta); return; }
  const scelta = new Set(carteDaStampare);
  if (!scelta.delete(carta.id)) scelta.add(carta.id);
  const scorrimento = $('#carte-list').scrollTop;
  impostaSelezioneCarte(scelta);
  $('#carte-list').scrollTop = scorrimento;
});

function resetCartaPreview() {
  if (cartaBlobUrl) { URL.revokeObjectURL(cartaBlobUrl); cartaBlobUrl = null; }
  $('#carta-img').hidden = true;
  $('#carta-img').src = '';
}

async function openCartaDialog(carta) {
  $('#dlg-carte').close();
  resetCartaPreview();
  $('#carta-nome').textContent = carta.nome;
  $('#carta-codice').textContent = (carta.codice || '') + (carta.formato ? `\n${carta.formato}` : '');
  $('#carta-loading').hidden = false;
  $('#carta-condividi').hidden = !carta.mia;
  $('#carta-condividi').onclick = () => window.condividiCarta?.(carta);
  $('#dlg-carta').showModal();
  keepAwake(true);
  try {
    const url = await fetchCartaBlobUrl(carta);
    if (url) {
      cartaBlobUrl = url;
      $('#carta-img').src = url;
      $('#carta-img').hidden = false;
    }
  } catch (err) {
    handleError(err);
  } finally {
    $('#carta-loading').hidden = true;
  }
}

$('#carta-close').addEventListener('click', () => $('#dlg-carta').close());
$('#dlg-carta').addEventListener('close', () => { resetCartaPreview(); keepAwake(false); });

// ---------- info prodotto: Yuka / OpenFoodFacts (sola lettura) ----------

function isWebLink(url) {
  return /^https?:\/\//i.test(String(url || ''));
}

function isYukaLink(url) {
  return /^https:\/\/app\.yuka\.io\//i.test(String(url || ''));
}

const NUTRISCORE_LABEL = { a: 'A', b: 'B', c: 'C', d: 'D', e: 'E' };
const NOVA_LABEL = {
  1: t('NOVA 1 · non trasformato o minimo'),
  2: t('NOVA 2 · ingrediente culinario trasformato'),
  3: t('NOVA 3 · alimento trasformato'),
  4: t('NOVA 4 · alimento ultra-trasformato')
};

function fmtNum(n) {
  return Number(n).toLocaleString(LOCALE, { maximumFractionDigits: 1 });
}

function resetInfoPanel() {
  $('#info-yuka').hidden = true;
  $('#info-pagina').hidden = true;
  $('#info-loading').hidden = true;
  $('#info-empty').hidden = true;
  $('#info-off').hidden = true;
  $('#info-off-img').hidden = true;
  $('#info-off-img').src = '';
  $('#info-nutriscore').hidden = true;
  $('#info-nutriscore').className = 'badge nutriscore';
  $('#info-nova').hidden = true;
  $('#info-allergeni').hidden = true;
  $('#info-ingredienti').hidden = true;
  $('#info-nutrienti').innerHTML = '';
}

function renderProductInfo(p) {
  $('#info-off').hidden = false;
  if (p.image_url) {
    $('#info-off-img').src = p.image_url;
    $('#info-off-img').hidden = false;
  }
  $('#info-off-nome').textContent = p.name || '';
  $('#info-off-brand').textContent = [p.brand, p.quantity].filter(Boolean).join(' · ');

  if (p.nutriscore_grade && NUTRISCORE_LABEL[p.nutriscore_grade]) {
    $('#info-nutriscore').textContent = `Nutri-Score ${NUTRISCORE_LABEL[p.nutriscore_grade]}`;
    $('#info-nutriscore').className = `badge nutriscore nutriscore-${p.nutriscore_grade}`;
    $('#info-nutriscore').hidden = false;
  }
  if (p.nova_group && NOVA_LABEL[p.nova_group]) {
    $('#info-nova').textContent = NOVA_LABEL[p.nova_group];
    $('#info-nova').hidden = false;
  }

  const nutrienti = [
    p.energy_kcal_100g != null ? `Energia: ${fmtNum(p.energy_kcal_100g)} kcal/100g` : null,
    p.sugars_100g != null ? `Zuccheri: ${fmtNum(p.sugars_100g)} g/100g` : null,
    p.saturated_fat_100g != null ? t('Grassi saturi: {0} g/100g', fmtNum(p.saturated_fat_100g)) : null,
    p.salt_100g != null ? `Sale: ${fmtNum(p.salt_100g)} g/100g` : null
  ].filter(Boolean);
  $('#info-nutrienti').innerHTML = nutrienti.map((n) => `<li>${esc(n)}</li>`).join('');

  if (p.allergens?.length) {
    $('#info-allergeni-text').textContent = p.allergens.map((a) => a.replace(/^[a-z]{2}:/, '')).join(', ');
    $('#info-allergeni').hidden = false;
  }
  if (p.ingredients_text) {
    $('#info-ingredienti-text').textContent = p.ingredients_text;
    $('#info-ingredienti').hidden = false;
  }
  $('#info-off-link').href = p.source_url || `https://world.openfoodfacts.org/product/${encodeURIComponent(p.barcode || '')}`;
}

async function openInfoDialog(item) {
  resetInfoPanel();
  $('#info-title').textContent = item.nome;
  $('#dlg-info').showModal();

  const yuka = isYukaLink(item.link_url);
  if (yuka) {
    $('#info-yuka-link').href = item.link_url;
    $('#info-yuka').hidden = false;
  }
  // link di un negozio (IKEA, Decathlon, CoopShop, ...): la pagina del prodotto per saperne di più
  const pagina = !yuka && isWebLink(item.link_url);
  if (pagina) {
    $('#info-pagina').href = item.link_url;
    $('#info-pagina').hidden = false;
  }

  const gtin = (item.gtin || '').trim();
  if (!gtin) {
    if (!yuka && !pagina) {
      $('#info-empty').textContent = t('Nessuna informazione disponibile per questo articolo.');
      $('#info-empty').hidden = false;
    }
    return;
  }

  $('#info-loading').hidden = false;
  try {
    const result = await fetchProductInfo(gtin);
    if (!$('#dlg-info').open) return; // chiuso nel frattempo
    if (!result.ok) {
      $('#info-empty').textContent = result.message;
      $('#info-empty').hidden = false;
      return;
    }
    renderProductInfo(result.data);
  } catch (err) {
    handleError(err);
  } finally {
    $('#info-loading').hidden = true;
  }
}

$('#info-close').addEventListener('click', () => $('#dlg-info').close());
$('#dlg-info').addEventListener('close', resetInfoPanel);

// ---------- modelli di lista: CRUD completo (salvati nel DB) ----------

let modelli = [];
let modelloEditId = null; // null = nuovo modello
let modelloEditItems = [];

// POST/PUT non passano sempre 'error': normalizziamo qui il messaggio da mostrare.
async function saveModello({ id, nome, items }) {
  const user = state.auth.userId;
  const path = id ? `/modelli/${id}` : '/modelli';
  const body = id
    ? { user_id: user, nome, items }
    : { gruppo_id: state.sel.gruppoId, topic_id: state.sel.topicId, user_id: user, nome, items };
  const headers = { 'Content-Type': 'application/json' };
  if (state.auth?.token) headers.Authorization = `Bearer ${state.auth.token}`;

  const res = await fetch(path, { method: id ? 'PUT' : 'POST', headers, body: JSON.stringify(body), cache: 'no-store' });
  if (res.status === 401) throw new AuthError(t('Non autorizzato'));
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const message = data.messaggio ||
      (res.status === 409 ? t('Esiste già un modello con questo nome in questo contesto.') : (data.error || t('Errore {0}', res.status)));
    return { ok: false, message };
  }
  return { ok: true };
}

async function openModelliDialog() {
  $('#modelli-list').innerHTML = '';
  $('#modelli-empty').hidden = true;
  $('#dlg-modelli').showModal();
  try {
    modelli = await api('/modelli', {
      query: { gruppo_id: state.sel.gruppoId, topic_id: state.sel.topicId, user_id: state.auth.userId }
    });
    renderModelliList();
  } catch (err) {
    $('#dlg-modelli').close();
    handleError(err);
  }
}

function renderModelliList() {
  $('#modelli-empty').hidden = modelli.length > 0;
  $('#modelli-list').innerHTML = modelli.map((m) => `
    <li class="modello-row">
      <button class="modello-main" data-action="richiama" data-id="${m.id}">
        <div class="modello-nome">${esc(m.nome)}</div>
        <div class="modello-articoli muted">${esc(m.items.join(', '))}</div>
      </button>
      <button class="icon-btn" data-action="modifica" data-id="${m.id}" aria-label="${t('Modifica modello')}">✏️</button>
      <button class="icon-btn" data-action="elimina" data-id="${m.id}" aria-label="${t('Elimina modello')}">🗑️</button>
    </li>
  `).join('');
}

$('#modelli-list').addEventListener('click', async (e) => {
  const btn = e.target.closest('button[data-action]');
  if (!btn) return;
  const modello = modelli.find((m) => m.id === Number(btn.dataset.id));
  if (!modello) return;
  if (btn.dataset.action === 'richiama') await richiamaModello(modello);
  else if (btn.dataset.action === 'modifica') openModelloEdit(modello);
  else if (btn.dataset.action === 'elimina') await eliminaModello(modello);
});

async function richiamaModello(modello) {
  try {
    const res = await api(`/modelli/${modello.id}/richiama`, {
      method: 'POST',
      body: { gruppo_id: state.sel.gruppoId, topic_id: state.sel.topicId, user_id: state.auth.userId }
    });
    $('#dlg-modelli').close();
    toast(res.ids?.length ? t('📑 "{0}" aggiunto alla lista', modello.nome) : t('Nessun articolo inserito'));
    await refreshLista();
  } catch (err) {
    handleError(err);
  }
}

async function eliminaModello(modello) {
  if (!confirm(t('Eliminare il modello "{0}"?', modello.nome))) return;
  try {
    await api(`/modelli/${modello.id}`, { method: 'DELETE', query: { user_id: state.auth.userId } });
    modelli = modelli.filter((m) => m.id !== modello.id);
    renderModelliList();
    toast(t('🗑️ Modello eliminato'));
  } catch (err) {
    handleError(err);
  }
}

$('#modelli-close').addEventListener('click', () => $('#dlg-modelli').close());
$('#modelli-new').addEventListener('click', () => openModelloEdit(null));

function renderModelloEditItems() {
  $('#modello-items').innerHTML = modelloEditItems.map((item, i) => (
    `<li><span class="grow">${esc(item)}</span><button type="button" class="icon-btn" data-idx="${i}" aria-label="${t('Rimuovi articolo')}">✕</button></li>`
  )).join('');
}

function openModelloEdit(modello) {
  modelloEditId = modello ? modello.id : null;
  modelloEditItems = modello ? [...modello.items] : [];
  $('#modello-edit-title').textContent = modello ? t('Modifica modello') : t('Nuovo modello');
  $('#modello-nome').value = modello ? modello.nome : '';
  $('#modello-nuovo-item').value = '';
  renderModelloEditItems();
  $('#dlg-modelli').close();
  $('#dlg-modello-edit').showModal();
}

function aggiungiModelloItem() {
  const input = $('#modello-nuovo-item');
  const value = input.value.trim();
  if (!value) return;
  modelloEditItems.push(value);
  input.value = '';
  renderModelloEditItems();
  input.focus();
}

$('#modello-add-item').addEventListener('click', aggiungiModelloItem);
$('#modello-nuovo-item').addEventListener('keydown', (e) => {
  if (e.key !== 'Enter') return;
  e.preventDefault();
  aggiungiModelloItem();
});

$('#modello-items').addEventListener('click', (e) => {
  const btn = e.target.closest('button[data-idx]');
  if (!btn) return;
  modelloEditItems.splice(Number(btn.dataset.idx), 1);
  renderModelloEditItems();
});

$('#modello-edit-close').addEventListener('click', () => $('#dlg-modello-edit').close());
$('#modello-edit-cancel').addEventListener('click', () => $('#dlg-modello-edit').close());

$('#modello-edit-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const nome = $('#modello-nome').value.trim();
  if (!nome) return toast(t('Inserisci un nome modello'));
  if (!modelloEditItems.length) return toast(t('Il modello deve avere almeno un articolo'));
  try {
    const result = await saveModello({ id: modelloEditId, nome, items: modelloEditItems });
    if (!result.ok) return toast(result.message);
    $('#dlg-modello-edit').close();
    toast(t('📑 Modello salvato'));
    await openModelliDialog();
  } catch (err) {
    handleError(err);
  }
});

$('#btn-modelli').addEventListener('click', openModelliDialog);

// ---------- aggiunta ----------

async function loadCategorie() {
  const sel = { ...state.sel };
  try {
    const categorie = await api('/categorie', {
      query: { gruppo_id: sel.gruppoId, topic_id: sel.topicId, user_id: state.auth.userId }
    });
    if (sel.gruppoId !== state.sel.gruppoId || sel.topicId !== state.sel.topicId) return;
    state.categorie = categorie.sort((a, b) => a.nome.localeCompare(b.nome, 'it'));
  } catch {
    state.categorie = [];
  }
  $('#add-categoria').innerHTML = `<option value="">${t('Categoria')}</option>` + categoriaOptions(state.categorie);
}

$('#add-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const input = $('#add-input');
  const nome = input.value.trim();
  if (!nome || !state.auth || state.sel.gruppoId === null) return;
  // link scritto a mano: prima lo leggo, poi si conferma con un secondo Invio
  if (!addLink && await leggiLinkNellaBarra().catch((err) => { handleError(err); return true; })) return;

  const body = applicaCategoria({
    gruppo_id: state.sel.gruppoId,
    topic_id: state.sel.topicId,
    user_id: state.auth.userId,
    split_items: true
  }, nome, $('#add-categoria').value);
  if (addGtin) body.gtin = addGtin;
  if (addLink) body.link_url = addLink;
  if (addFotoUrl) body.foto_url = addFotoUrl;

  input.disabled = true;
  try {
    const r = await api('/lista', { method: 'POST', body });
    if (r.esistenti?.length) toast(t('Già in lista: completato'));
    input.value = '';
    addGtin = '';
    addLink = '';
    addFotoUrl = '';
    $('#add-categoria').value = '';
    await refreshLista();
  } catch (err) {
    handleError(err);
  } finally {
    input.disabled = false;
    input.focus();
  }
});

// ---------- aiuto compilazione: suggeriti, storico, preferiti, catalogo ----------
// Suggeriti (checklist) e storico condividono riga e toggle (POST /checklist/toggle).
// I preferiti sono il backup condiviso con l'app Android (si aggiungono/tolgono dal menu ⋯ dell'articolo).

const helper = {
  open: false,
  tab: load('spesa.helperTab') || 'checklist',
  rows: [],              // righe normalizzate della scheda attiva
  pending: new Set(),
  note: '',
  query: ''              // testo cercato nella scheda Catalogo
};

function formatData(value) {
  const m = /^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})/.exec(value || '');
  return m ? `${m[3]}/${m[2]}/${m[1]} ${m[4]}:${m[5]}` : (value || '');
}

function categoriaRow(nome, effimera) {
  if (!nome) return t('Senza categoria');
  return `${effimera ? '◌' : '▣'} ${effimera ? nome.toLowerCase() : nome}`;
}

// Una categoria effimera esiste solo finché almeno un articolo attivo la usa (vedi /categorie).
// Esporta i preferiti (solo nome, categoria e codice a barre) in un file JSON, per importarlo nell'artifact Basket Index.
$('#helper-export').addEventListener('click', async () => {
  try {
    const backup = await leggiPreferiti();
    const out = {
      kind: 'favorites-export',
      schemaVersion: 1,
      exportedAt: new Date().toISOString(),
      favorites: (backup?.favorites || []).map((f) => ({
        description: f.description || '',
        categoryName: f.categoryName || '',
        gtin: f.gtin || ''
      }))
    };
    const url = URL.createObjectURL(new Blob([JSON.stringify(out, null, 1)], { type: 'application/json' }));
    const a = document.createElement('a');
    a.href = url;
    a.download = `preferiti-${out.exportedAt.slice(0, 10)}.json`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
    toast(t('Esportati {0} preferiti', out.favorites.length));
  } catch (err) {
    handleError(err);
  }
});

// articoli ancora da comprare nella lista di destinazione (per i preferiti)
async function itemsDestinazione() {
  if (!state.sel.vista) return state.items;
  return api('/lista', {
    query: { gruppo_id: state.sel.gruppoId, topic_id: state.sel.topicId, user_id: state.auth.userId }
  });
}

function storicoMeta(a) {
  const parts = [formatData(a.updated_at)];
  if (a.creatore) parts.push(`↳ ${a.creatore}`);
  if (a.acquirente) parts.push(`↗ ${a.acquirente}`);
  parts.push(`${a.conteggio} volte`);
  return parts.join(' · ');
}

async function fetchHelperRows(tab) {
  const dest = { gruppo_id: state.sel.gruppoId, topic_id: state.sel.topicId };
  if (tab === 'checklist') {
    const items = await api('/checklist', { query: { ...dest, user_id: state.auth.userId } });
    return {
      rows: items.map((i) => ({
        key: `c${i.id}`,
        nome: i.nome,
        label: i.nome_display || i.nome,
        meta: i.conteggio > 0 ? t('acquistato {0}×', i.conteggio) : '',
        section: categoriaRow(i.categoria_nome, i.categoria_effimera),
        inLista: i.in_lista,
        gtin: i.gtin
      }))
    };
  }
  if (tab === 'catalogo') {
    const q = helper.query.trim();
    if (q.length < 2) return { rows: [], note: t('Scrivi almeno due caratteri per cercare nel catalogo') };
    const prodotti = await api('/prodotti', { query: { ...dest, user_id: state.auth.userId, query: q } });
    return {
      rows: prodotti.map((p) => ({
        key: `k${p.gtin || p.nome}`,   // preferiti e archivio possono non avere il GTIN
        nome: p.nome,
        label: p.nome,
        star: p.preferito,
        meta: [p.categoria_nome ? categoriaRow(p.categoria_nome, p.categoria_effimera) : '', p.gtin, p.yuka_url ? 'Yuka' : '']
          .filter(Boolean).join(' · '),
        inLista: p.in_lista,
        itemId: p.item_id,
        catalogo: p,
        info: { nome: p.nome, gtin: p.gtin, link_url: p.yuka_url || '', dim: !p.ha_scheda && !p.yuka_url },
        modifica: 'barra'
      })),
      note: prodotti.length >= 30 ? t('Primi 30 risultati: scrivi di più per restringere') : ''
    };
  }
  if (tab === 'storico') {
    const acquisti = await api('/storico/acquisti', { query: { ...dest, limite: 50 } });
    return {
      rows: acquisti.map((a) => ({
        key: `s${a.id}`,
        nome: a.nome,
        label: a.nome_display || a.nome,
        meta: [a.categoria_nome ? categoriaRow(a.categoria_nome, a.categoria_effimera) : '', storicoMeta(a)]
          .filter(Boolean).join(' · '),
        inLista: a.in_lista,
        // come l'app Android: se ci sono più prodotti si usa il più recente
        gtin: a.prodotti?.[0]?.gtin || ''
      }))
    };
  }

  // preferiti: ultimo backup, ordinati per categoria come nell'app Android
  let backup;
  try {
    backup = await api('/utente/config/preferiti', { query: { user_id: state.auth.userId } });
    save('spesa.preferiti', backup);
  } catch (err) {
    if (err instanceof AuthError) throw err;
    backup = load('spesa.preferiti');
    if (!backup) {
      return { rows: [], note: t('Nessun preferito: aggiungili dal menu ⋯ di un articolo.') };
    }
  }
  const inLista = new Map((await itemsDestinazione())
    .filter((i) => !i.comprato && !i.deleted)
    .map((i) => [i.nome.trim().toLowerCase(), i.id]));
  // come l'app Android: le categorie (anche effimere) sono quelle salvate nel preferito, ognuna fa da separatore
  const favorites = [...(backup.favorites || [])]
    .sort((a, b) => (
      (!a.categoryName - !b.categoryName) ||
      (Number(!!a.categoryEphemeral) - Number(!!b.categoryEphemeral)) ||
      (a.categoryName || '').localeCompare(b.categoryName || '', 'it') ||
      a.description.localeCompare(b.description, 'it')
    ));
  return {
    note: t('Ultimo salvataggio del {0} · si aggiungono dal menu ⋯ di un articolo', formatData((backup.lastBackupAt || '').replace('T', ' '))),
    rows: favorites.map((f) => {
      const itemId = inLista.get(f.description.trim().toLowerCase());
      return {
        key: `p${f.id}`,
        nome: f.description,
        label: f.description,
        meta: '',
        section: categoriaRow(f.categoryName || '', f.categoryEphemeral),
        inLista: itemId !== undefined,
        itemId,
        favorite: f,
        fotoPath: f.telegramPhotoId && f.telegramPhotoFileName
          ? `/foto/preferito/${encodeURIComponent(f.telegramPhotoFileName)}?file_id=${encodeURIComponent(f.telegramPhotoId)}` : '',
        info: { nome: f.description, gtin: f.gtin || '', link_url: f.yukaLink || '', dim: !f.gtin && !isWebLink(f.yukaLink) },
        modifica: 'preferito'
      };
    })
  };
}

let helperLoad = 0;
async function loadHelper() {
  if (!state.auth || state.sel.gruppoId === null) return;
  const ticket = ++helperLoad;
  const tab = helper.tab;
  $('#helper-dest').textContent = t('Aggiungi a: {0}', destinazioneLabel());
  try {
    const { rows, note } = await fetchHelperRows(tab);
    if (ticket !== helperLoad) return; // nel frattempo è cambiata scheda o lista
    helper.rows = rows;
    helper.note = note || '';
  } catch (err) {
    if (ticket !== helperLoad) return;
    if (err instanceof AuthError) return handleError(err);
    helper.rows = [];
    helper.note = navigator.onLine ? t('Errore: {0}', t(err.message)) : t('Sei offline');
  }
  renderHelper();
}

function renderHelper() {
  document.querySelectorAll('#helper .tabs button').forEach((b) => {
    b.classList.toggle('active', b.dataset.tab === helper.tab);
    b.setAttribute('aria-selected', b.dataset.tab === helper.tab);
  });
  $('#helper-note').textContent = helper.note;
  $('#helper-export-row').hidden = helper.tab !== 'preferiti';
  $('#helper-search-row').hidden = helper.tab !== 'catalogo';
  $('#helper-note').hidden = !helper.note;

  let html = '';
  let lastSection = null;
  for (const row of helper.rows) {
    if (row.section && row.section !== lastSection) {
      html += `<li class="section">${esc(row.section)}</li>`;
      lastSection = row.section;
    }
    const cls = `${row.inLista ? 'in-lista' : ''} ${helper.pending.has(row.key) ? 'pending' : ''}`;
    // catalogo e preferiti: ✏️ (modifica) e ℹ️ (Yuka/OpenFood, sbiadito senza dati né link), come nella lista
    const titoloModifica = row.modifica === 'preferito' ? t('Modifica il preferito (nome, categoria)') : t('Modifica prima di aggiungere');
    const info = row.info
      ? `<button class="icon-btn" data-edit="${esc(row.key)}" aria-label="${titoloModifica}" title="${titoloModifica}">✏️</button>
         ${row.fotoPath ? `<button class="icon-btn" data-foto="${esc(row.key)}" aria-label="Foto" title="Foto">🖼️</button>` : ''}
         <button class="icon-btn item-info${row.info.dim ? ' dim' : ''}" data-info="${esc(row.key)}" aria-label="${t('Info prodotto')}">ℹ️</button>`
      : '';
    html += `<li${row.info ? ' class="cat-row"' : ''}><button class="sugg ${cls}" data-key="${esc(row.key)}">
      <span class="status">${row.inLista ? '✓' : '+'}</span>
      <span class="sugg-text">
        <div class="sugg-nome">${row.star ? '★ ' : ''}${esc(row.label)}</div>
        ${row.meta ? `<div class="sugg-meta">${esc(row.meta)}</div>` : ''}
      </span>
    </button>${info}</li>`;
  }
  if (!helper.rows.length && !helper.note) html = `<li class="muted center">${helper.tab === 'catalogo' ? t('Nessun prodotto trovato') : t('Nessun articolo')}</li>`;
  $('#helper-list').innerHTML = html;
}

function toggleHelperRow(row) {
  const dest = { gruppo_id: state.sel.gruppoId, topic_id: state.sel.topicId };
  const user = state.auth.userId;
  if (row.catalogo) {
    // toggle come negli altri pannelli: già in lista -> si toglie; altrimenti si aggiunge con nome, GTIN e link Yuka noti
    if (row.inLista) return api(`/lista/${row.itemId}/rimuovi`, { method: 'DELETE', query: { ...dest, user_id: user } });
    // nome e categoria arrivano dal server (preferito dell'utente > archivio del gruppo), per GTIN esatto
    const body = applicaCategoria(
      { ...dest, user_id: user, split_items: false, ...(row.catalogo.gtin ? { gtin: row.catalogo.gtin } : {}) },
      row.catalogo.nome, categoriaValueDiItem(row.catalogo)
    );
    if (row.catalogo.yuka_url) body.link_url = row.catalogo.yuka_url;
    return api('/lista', { method: 'POST', body });
  }
  if (!row.favorite) {
    return api('/checklist/toggle', {
      method: 'POST',
      body: { ...dest, user_id: user, nome: row.nome, in_lista: row.inLista, gtin: row.gtin || '' }
    });
  }
  if (row.inLista) {
    return api(`/lista/${row.itemId}/rimuovi`, { method: 'DELETE', query: { ...dest, user_id: user } });
  }
  const f = row.favorite;
  const body = { ...dest, user_id: user, nome: f.description, split_items: false };
  if (f.yukaLink) body.link_url = f.yukaLink;
  if (f.gtin) body.gtin = f.gtin;
  if (f.categoryId > 0) body.categoria_id = f.categoryId;
  if (f.telegramPhotoId && f.telegramPhotoFileName) {
    body.picture_id = f.telegramPhotoId;
    body.picture_file_name = f.telegramPhotoFileName;
  }
  return api('/lista', { method: 'POST', body });
}

// 🖼️ su un preferito: la foto salvata nel preferito (stesso viewer di sola lettura dell'app Android)
let fotoSolaLetturaUrl = null;

async function openFotoSolaLettura(titolo, path) {
  if (fotoSolaLetturaUrl) { URL.revokeObjectURL(fotoSolaLetturaUrl); fotoSolaLetturaUrl = null; }
  $('#foto-sl-title').textContent = titolo;
  $('#foto-sl-img').hidden = true;
  $('#foto-sl-loading').hidden = false;
  $('#foto-sl-loading').textContent = t('Carico…');
  $('#dlg-foto-sl').showModal();
  try {
    fotoSolaLetturaUrl = await fetchBlobUrl(path);
    if (fotoSolaLetturaUrl) {
      $('#foto-sl-img').src = fotoSolaLetturaUrl;
      $('#foto-sl-img').hidden = false;
      $('#foto-sl-loading').hidden = true;
    } else {
      $('#foto-sl-loading').textContent = t('Foto non disponibile');
    }
  } catch (err) {
    $('#dlg-foto-sl').close();
    handleError(err);
  }
}

$('#foto-sl-close').addEventListener('click', () => $('#dlg-foto-sl').close());

// ✏️ su un preferito: se ne cambiano nome e categoria (restano GTIN, link Yuka e foto) e si salva il backup
let editPreferito = null;

async function openEditPreferitoDialog(favorite) {
  editPreferito = favorite;
  $('#edit-pref-nome').value = favorite.description;
  const valore = favorite.categoryId > 0 ? String(favorite.categoryId)
    : (favorite.categoryEphemeral && favorite.categoryName ? `e:${favorite.categoryName}` : '');
  const sel = $('#edit-pref-categoria');
  sel.innerHTML = `<option value="">${t('Nessuna categoria')}</option>` + categoriaOptions(state.categorie);
  if (valore && ![...sel.options].some((o) => o.value === valore)) {
    sel.insertAdjacentHTML('beforeend', `<option value="${esc(valore)}">${valore.startsWith('e:') ? '◌ ' : ''}${esc(favorite.categoryName)}</option>`);
  }
  sel.value = valore;
  $('#dlg-edit-pref').showModal();
}

$('#edit-pref-close').addEventListener('click', () => $('#dlg-edit-pref').close());
$('#edit-pref-cancel').addEventListener('click', () => $('#dlg-edit-pref').close());
$('#edit-pref-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  let nome = $('#edit-pref-nome').value.trim();
  if (!nome || !editPreferito) return;
  const sel = $('#edit-pref-categoria');
  let valore = sel.value;
  let nomeCat = valore ? sel.selectedOptions[0].textContent.replace(/^◌ /, '') : '';
  // come nel bot e nella modifica articolo: "nome & categoria" assegna la categoria (fissa se esiste, altrimenti effimera)
  const amp = nome.indexOf('&');
  if (amp >= 0) {
    const base = nome.slice(0, amp).replace(/\s+/g, ' ').trim();
    const label = nome.slice(amp + 1).replace(/\s+/g, ' ').trim();
    if (base && label) {
      const fissa = state.categorie.find((c) => !c.effimera && c.nome.toLowerCase() === label.toLowerCase());
      nome = base;
      valore = fissa ? String(fissa.id) : `e:${label}`;
      nomeCat = fissa ? fissa.nome : label.split(' ').map((w) => w[0].toUpperCase() + w.slice(1).toLowerCase()).join(' ');
    }
  }
  try {
    const backup = await leggiPreferiti();
    const f = backup.favorites.find((x) => x.id === editPreferito.id);
    if (!f) { toast(t('Preferito non trovato')); return; }
    f.description = nome;
    f.categoryId = valore && !valore.startsWith('e:') ? Number(valore) : 0;
    f.categoryName = nomeCat;
    f.categoryEphemeral = valore.startsWith('e:');
    await salvaBackupPreferiti(backup);
    $('#dlg-edit-pref').close();
    toast(t('Preferito aggiornato'));
    loadHelper();
  } catch (err) {
    handleError(err);
  }
});

// ✏️: porta nome, GTIN, link e categoria nella barra di inserimento per ritoccare la descrizione prima di aggiungere
function portaNellaBarra(prodotto) {
  const input = $('#add-input');
  input.value = prodotto.nome;
  addGtin = prodotto.gtin;
  addLink = prodotto.yuka_url || '';
  const valore = categoriaValueDiItem(prodotto);
  const sel = $('#add-categoria');
  if (valore && ![...sel.options].some((o) => o.value === valore)) {
    sel.insertAdjacentHTML('beforeend', `<option value="${esc(valore)}">${valore.startsWith('e:') ? '◌ ' : ''}${esc(prodotto.categoria_nome)}</option>`);
  }
  sel.value = valore;
  if (!isWide()) setHelperOpen(false);
  input.focus();
}

$('#helper-list').addEventListener('click', async (e) => {
  const fotoBtn = e.target.closest('[data-foto]');
  if (fotoBtn) {
    const r = helper.rows.find((x) => x.key === fotoBtn.dataset.foto);
    if (r?.fotoPath) openFotoSolaLettura(r.nome, r.fotoPath);
    return;
  }
  const editBtn = e.target.closest('[data-edit]');
  if (editBtn) {
    const r = helper.rows.find((x) => x.key === editBtn.dataset.edit);
    if (r?.modifica === 'barra') portaNellaBarra(r.catalogo);
    else if (r?.modifica === 'preferito') openEditPreferitoDialog(r.favorite);
    return;
  }
  const infoBtn = e.target.closest('[data-info]');
  if (infoBtn) {
    const r = helper.rows.find((x) => x.key === infoBtn.dataset.info);
    if (r?.info) openInfoDialog({ nome: r.info.nome, gtin: r.info.gtin, link_url: r.info.link_url });
    return;
  }
  const btn = e.target.closest('button.sugg');
  if (!btn) return;
  const row = helper.rows.find((r) => r.key === btn.dataset.key);
  if (!row || helper.pending.has(row.key)) return;
  helper.pending.add(row.key);
  renderHelper();
  try {
    await toggleHelperRow(row);
    await refreshLista(); // prima la lista: i preferiti la usano per lo stato ✓
  } catch (err) {
    handleError(err);
  } finally {
    helper.pending.delete(row.key);
    await loadHelper();
  }
});

function isWide() {
  return matchMedia('(min-width: 1200px)').matches;
}

function setHelperOpen(open) {
  helper.open = open;
  $('#helper').hidden = !open;
  $('#helper-backdrop').hidden = !open || isWide();
  document.body.classList.toggle('helper-open', open);
  save('spesa.helperOpen', open);
  if (open) loadHelper();
}

$('#btn-helper').addEventListener('click', () => setHelperOpen(!helper.open));
$('#helper-close').addEventListener('click', () => setHelperOpen(false));
$('#helper-backdrop').addEventListener('click', () => setHelperOpen(false));
let helperSearchTimer = null;
$('#helper-search').addEventListener('input', (e) => {
  helper.query = e.target.value;
  clearTimeout(helperSearchTimer);
  helperSearchTimer = setTimeout(loadHelper, 300);
});
document.querySelectorAll('#helper .tabs button').forEach((b) => b.addEventListener('click', () => {
  helper.tab = b.dataset.tab;
  save('spesa.helperTab', helper.tab);
  helper.rows = [];
  helper.note = '';
  renderHelper();
  loadHelper();
}));

// ---------- menu generale ----------

// Il browser non può avviare un'app dal nome del pacchetto: serve un indirizzo che Satispay accetta.
// Su Android, se l'app manca, Chrome va al Play Store. Sul PC la voce non compare.
function linkSatispay() {
  if (isIos()) return 'satispay://';
  if (!/Android/i.test(navigator.userAgent)) return '';
  const store = encodeURIComponent('https://play.google.com/store/apps/details?id=com.satispay.customer');
  // senza percorso: con "satispay://external/" (quello dei pagamenti) l'app si apre e si richiude
  return `intent://#Intent;scheme=satispay;package=com.satispay.customer;S.browser_fallback_url=${store};end`;
}

// Yuka accetta i propri indirizzi web: su Android l'intent apre l'app (se manca, Play Store); su iPhone lo stesso
// indirizzo porta all'app o alla pagina di installazione. Sul PC la voce non compare.
function linkYuka() {
  if (isIos()) return 'https://app.yuka.io/';
  if (!/Android/i.test(navigator.userAgent)) return '';
  const store = encodeURIComponent('https://play.google.com/store/apps/details?id=io.yuka.android');
  return `intent://app.yuka.io/#Intent;scheme=https;package=io.yuka.android;S.browser_fallback_url=${store};end`;
}

$('#btn-menu').addEventListener('click', () => {
  $('#menu-install').hidden = !state.installPrompt && !isIos();
  $('#menu-select').hidden = Boolean(state.sel.vista) || Boolean(state.selezione); // solo articoli della stessa lista
  $('#menu-gestione').hidden = !Fonti.light()?.gestore;
  $('#menu-ospiti').hidden = true;
  $('#menu-alexa').hidden = true;
  window.ospitiDisponibili?.().then((si) => { $('#menu-ospiti').hidden = !si; $('#menu-alexa').hidden = !si; });
  $('#menu-satispay').hidden = !linkSatispay();
  $('#menu-yuka').hidden = !linkYuka();
  $('#dlg-menu').showModal();
});

$('#dlg-menu').addEventListener('close', async () => {
  const action = $('#dlg-menu').returnValue;
  $('#dlg-menu').returnValue = '';
  if (action === 'logout') {
    if (confirm(t('Scollegare questo dispositivo?'))) logout();
  } else if (action === 'server') {
    window.apriServer?.();
  } else if (action === 'gestione') {
    window.apriGestione?.();
  } else if (action === 'ospiti') {
    window.apriOspiti?.();
  } else if (action === 'alexa') {
    window.apriAlexa?.();
  } else if (action === 'yuka') {
    location.href = linkYuka();
  } else if (action === 'satispay') {
    location.href = linkSatispay();
  } else if (action === 'dispositivo') {
    window.collegaDispositivo?.();
  } else if (action === 'install') {
    doInstall();
  } else if (action === 'modelli') {
    $('#btn-modelli').click();
  } else if (action === 'aggiorna') {
    $('#btn-refresh').click();
  } else if (action === 'select') {
    entraSelezione();
  } else if (action === 'ricetta') {
    openRicettaDialog();
  } else if (action === 'promemoria') {
    openPromemoriaDialog();
  } else if (action === 'pdf') {
    condividiPdf();
  } else if (action === 'html') {
    preparaListaHtml();
  }
});

// ---------- lista in PDF (B5): scarico dal server e condivido (o apro) il file ----------
async function condividiPdf() {
  if (state.sel.vista || state.sel.gruppoId === null || state.sel.gruppoId === undefined) {
    toast(t('Apri una lista specifica per creare il PDF'));
    return;
  }
  try {
    const url = new URL('/lista/pdf', location.origin);
    url.searchParams.set('gruppo_id', state.sel.gruppoId);
    url.searchParams.set('topic_id', state.sel.topicId || 0);
    url.searchParams.set('user_id', state.auth.userId);
    const res = await fetch(url, { headers: { Authorization: `Bearer ${state.auth.token}` }, cache: 'no-store' });
    if (res.status === 404) { toast(t('Nessun articolo da comprare')); return; }
    if (!res.ok) throw new Error(t('Errore {0}', res.status));
    const file = new File([await res.blob()], 'lista-spesa.pdf', { type: 'application/pdf' });
    if (navigator.canShare?.({ files: [file] })) {
      try { await navigator.share({ files: [file], title: t('Lista della spesa') }); return; }
      catch (e) { if (e.name === 'AbortError') return; }
    }
    window.open(URL.createObjectURL(file), '_blank');
  } catch (e) {
    toast(e.message);
  }
}

// ---------- lista in HTML: stessa lista del PDF come pagina autosufficiente ----------
let listaHtmlBlob = null;

async function preparaListaHtml() {
  if (state.sel.vista || state.sel.gruppoId === null || state.sel.gruppoId === undefined) {
    toast(t('Apri una lista specifica per creare la pagina'));
    return;
  }
  try {
    const url = new URL('/lista/html', location.origin);
    url.searchParams.set('gruppo_id', state.sel.gruppoId);
    url.searchParams.set('topic_id', state.sel.topicId || 0);
    url.searchParams.set('user_id', state.auth.userId);
    const res = await fetch(url, { headers: { Authorization: `Bearer ${state.auth.token}` }, cache: 'no-store' });
    if (res.status === 404) { toast(t('Nessun articolo da comprare')); return; }
    if (!res.ok) throw new Error(t('Errore {0}', res.status));
    listaHtmlBlob = await res.blob();
    $('#dlg-lista-html').showModal();
  } catch (e) {
    toast(e.message);
  }
}

$('#dlg-lista-html').addEventListener('close', async () => {
  const action = $('#dlg-lista-html').returnValue;
  $('#dlg-lista-html').returnValue = '';
  if (!listaHtmlBlob || !action) return;
  const blob = listaHtmlBlob;
  if (action === 'anteprima') {
    window.open(URL.createObjectURL(blob), '_blank');
  } else if (action === 'invia') {
    const file = new File([blob], 'lista-spesa.html', { type: 'text/html' });
    if (navigator.canShare?.({ files: [file] })) {
      try { await navigator.share({ files: [file], title: t('Lista della spesa') }); return; }
      catch (e) { if (e.name === 'AbortError') return; }
    }
    // niente condivisione di file: scarico il file
    const a = document.createElement('a');
    a.href = URL.createObjectURL(file);
    a.download = 'lista-spesa.html';
    document.body.appendChild(a);
    a.click();
    a.remove();
  }
});

// ---------- import da link: ricetta (Monsieur Cuisine, GialloZafferano) o prodotto (CoopShop, Tigros) ----------
// Il server legge il link (POST /import/recipe/preview). Una ricetta entra come articoli di una
// categoria effimera col suo nome (come nell'app Android); un prodotto come singolo articolo
// con barcode e foto (scaricata dal server: foto_url).

let importFotoUrl = '';
let importLinkUrl = '';

async function caricaCategorieImport() {
  const [gruppoId, topicId] = $('#ricetta-destinazione').value.split(':').map(Number);
  const sel = $('#prodotto-categoria');
  const scelta = sel.value;
  sel.innerHTML = `<option value="">${t('Nessuna categoria')}</option>`;
  try {
    sel.innerHTML += categoriaOptions(await api('/categorie', {
      query: { gruppo_id: gruppoId, topic_id: topicId, user_id: state.auth.userId }
    }));
    sel.value = scelta;
  } catch {
    // resta la sola opzione t("Nessuna categoria")
  }
}

$('#ricetta-destinazione').addEventListener('change', caricaCategorieImport);

function openRicettaDialog() {
  $('#ricetta-url').value = '';
  for (const id of ['ricetta-dettagli', 'prodotto-dettagli', 'ricetta-comune']) $(`#${id}`).hidden = true;
  populateDestinazioni($('#ricetta-destinazione'), state.sel.gruppoId, state.sel.topicId);
  $('#dlg-ricetta').showModal();
}

$('#ricetta-close').addEventListener('click', () => $('#dlg-ricetta').close());
$('#ricetta-cancel').addEventListener('click', () => $('#dlg-ricetta').close());

$('#ricetta-leggi').addEventListener('click', async () => {
  const url = $('#ricetta-url').value.trim();
  if (!url) return toast(t('Incolla il link'));
  const btn = $('#ricetta-leggi');
  btn.disabled = true;
  try {
    const r = await api('/import/recipe/preview', { method: 'POST', body: { url } });
    const prodotto = r.kind === 'product';
    $('#ricetta-dettagli').hidden = prodotto;
    $('#prodotto-dettagli').hidden = !prodotto;
    $('#ricetta-comune').hidden = false;
    if (prodotto) {
      importFotoUrl = r.image_url || '';
      importLinkUrl = r.source_url || '';
      $('#prodotto-nome').value = r.title;
      $('#prodotto-gtin').value = r.gtin || '';
      $('#prodotto-foto').hidden = !importFotoUrl;
      $('#prodotto-foto').src = importFotoUrl;
      $('#prodotto-categoria').value = '';
      await caricaCategorieImport();
      preselezionaCategoria($('#prodotto-categoria'), r.categoria);
    } else {
      $('#ricetta-categoria').value = r.title;
      $('#ricetta-ingredienti').value = r.ingredients.join('\n');
      const porzioni = [r.servings, r.serving_unit].filter(Boolean).join(' ');
      $('#ricetta-info').textContent = `${porzioni ? `${porzioni} · ` : ''}${t('{0} ingredienti', r.ingredients.length)}`;
    }
  } catch (err) {
    handleError(err);
  } finally {
    btn.disabled = false;
  }
});

function bodyImport() {
  if (!$('#prodotto-dettagli').hidden) {
    const nome = $('#prodotto-nome').value.trim();
    if (!nome) return toast(t('Inserisci un nome'));
    const body = applicaCategoria({}, nome, $('#prodotto-categoria').value);
    const gtin = $('#prodotto-gtin').value.trim();
    if (gtin) body.gtin = gtin;
    if (importFotoUrl) body.foto_url = importFotoUrl;
    if (importLinkUrl) body.link_url = importLinkUrl;
    return body;
  }
  const categoria = $('#ricetta-categoria').value.trim();
  const items = $('#ricetta-ingredienti').value.split('\n').map((r) => r.trim()).filter(Boolean);
  if (!categoria || categoria.includes('&')) return toast(t('Nome categoria non valido'));
  if (!items.length) return toast(t('Inserisci almeno un ingrediente'));
  return { items, categoria_effimera: categoria, split_items: false };
}

$('#ricetta-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  if ($('#ricetta-comune').hidden) return $('#ricetta-leggi').click();
  const dati = bodyImport();
  if (!dati) return;
  const [gruppoId, topicId] = $('#ricetta-destinazione').value.split(':').map(Number);

  $('#dlg-ricetta').close();
  try {
    const r = await api('/lista', {
      method: 'POST',
      body: { gruppo_id: gruppoId, topic_id: topicId, user_id: state.auth.userId, ...dati }
    });
    if (dati.items) {
      const doppi = dati.items.length - r.item_ids.length;
      toast(`${t('Importati {0} ingredienti', r.item_ids.length)}${doppi ? ` ${t('({0} già presenti)', doppi)}` : ''}`);
    } else {
      toast(r.esistenti?.length ? t('Già in lista: completato') : dati.foto_url && !r.foto ? t('Aggiunto, ma la foto non è stata salvata') : t('Prodotto aggiunto'));
    }
    await refreshLista();
  } catch (err) {
    handleError(err);
  }
});

// ---------- promemoria: evento una tantum inviato su Telegram come .ics ----------
// Il server (POST /promemoria) genera il file e lo manda al gruppo/topic scelto: chi lo riceve
// lo apre e lo salva nel calendario del telefono.

function openPromemoriaDialog() {
  $('#promemoria-form').reset();
  populateDestinazioni($('#promemoria-destinazione'), state.sel.gruppoId, state.sel.topicId);
  $('#dlg-promemoria').showModal();
}

$('#promemoria-close').addEventListener('click', () => $('#dlg-promemoria').close());
$('#promemoria-cancel').addEventListener('click', () => $('#dlg-promemoria').close());

$('#promemoria-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const [gruppoId, topicId] = $('#promemoria-destinazione').value.split(':').map(Number);
  const body = {
    gruppo_id: gruppoId,
    topic_id: topicId,
    user_id: state.auth.userId,
    titolo: $('#promemoria-titolo').value.trim(),
    inizio: $('#promemoria-inizio').value,
    luogo: $('#promemoria-luogo').value.trim(),
    descrizione: $('#promemoria-descrizione').value.trim(),
    messaggio: $('#promemoria-messaggio').value.trim(),
    preavviso: Number($('#promemoria-preavviso').value) || 0,
    preavviso_unita: $('#promemoria-unita').value
  };
  if (!body.titolo) return toast(t('Inserisci un titolo'));

  const btn = e.submitter;
  btn.disabled = true;
  try {
    await api('/promemoria', { method: 'POST', body });
    $('#dlg-promemoria').close();
    toast(t('📅 Promemoria inviato'));
  } catch (err) {
    handleError(err);
  } finally {
    btn.disabled = false;
  }
});

async function scopetta() {
  const daPulire = state.items.filter((i) => i.comprato || i.deleted).length;
  if (!daPulire) return toast(t('Nessun articolo comprato o cancellato'));
  const ovunque = Boolean(state.sel.vista);
  const domanda = ovunque
    ? t('Superscopetta: rimuovere da tutti i gruppi gli articoli comprati o già cancellati?')
    : t('Togliere dalla lista {0} articoli comprati o cancellati?', daPulire);
  if (!confirm(domanda)) return;
  try {
    if (ovunque) {
      await api('/lista/comprati/ovunque', { method: 'DELETE', query: { user_id: state.auth.userId } });
    } else {
      await api('/lista/comprati', {
        method: 'DELETE',
        query: { gruppo_id: state.sel.gruppoId, topic_id: state.sel.topicId, user_id: state.auth.userId }
      });
    }
    toast(t('🧹 Fatto'));
    await refreshLista();
  } catch (err) {
    handleError(err);
  }
}

$('#btn-carte').addEventListener('click', openCarteDialog);
$('#btn-scopetta').addEventListener('click', scopetta);

$('#btn-refresh').addEventListener('click', async () => {
  await refreshLista();
  toast(t('Lista aggiornata'));
});

// ---------- installazione ----------

function isStandalone() {
  return matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
}

function isIos() {
  return /iphone|ipad|ipod/i.test(navigator.userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
}

function maybeShowInstallBanner() {
  if (isStandalone()) return;
  const snoozed = load('spesa.installSnooze');
  if (snoozed && Date.now() - snoozed < INSTALL_SNOOZE_MS) return;
  if (!state.installPrompt && !isIos()) return;
  if (isIos()) {
    $('#install-text').textContent = t('Da Safari: Condividi → Aggiungi alla schermata Home.');
    $('#install-btn').textContent = t('Come fare');
  }
  $('#install-banner').hidden = false;
}

async function doInstall() {
  $('#install-banner').hidden = true;
  if (state.installPrompt) {
    state.installPrompt.prompt();
    await state.installPrompt.userChoice;
    state.installPrompt = null;
  } else if (isIos()) {
    $('#dlg-ios').showModal();
  }
}

window.addEventListener('beforeinstallprompt', (e) => {
  e.preventDefault();
  state.installPrompt = e;
  maybeShowInstallBanner();
});

window.addEventListener('appinstalled', () => {
  state.installPrompt = null;
  $('#install-banner').hidden = true;
});

$('#install-btn').addEventListener('click', doInstall);
$('#install-close').addEventListener('click', () => {
  save('spesa.installSnooze', Date.now());
  $('#install-banner').hidden = true;
});

// ---------- aggiornamento automatico e scorciatoie ----------

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible') refreshLista();
});
window.addEventListener('online', refreshLista);
setInterval(() => {
  if (document.visibilityState === 'visible') refreshLista();
}, POLL_MS);

document.addEventListener('keydown', (e) => {
  const typing = ['INPUT', 'SELECT', 'TEXTAREA'].includes(document.activeElement?.tagName);
  if (typing || document.querySelector('dialog[open]')) return;
  if (e.key === '/' || e.key === 'n') {
    e.preventDefault();
    $('#add-input').focus();
  } else if (e.key === 'r') {
    refreshLista();
  } else if (e.key === 'c') {
    setHelperOpen(!helper.open);
  } else if (e.key === 'Escape') {
    toggleNav(false);
    if (!isWide()) setHelperOpen(false);
  }
});

// ---------- avvio ----------

// Ponte dall'artifact "Basket Index": .../app/?aggiungi=ricotta,avocado precompila il campo
// t("Aggiungi…"); l'utente conferma lui (nessun invio automatico). Il parametro viene tolto dall'indirizzo.
let daAggiungere = '';
try {
  const q = new URLSearchParams(location.search).get('aggiungi');
  if (q) {
    daAggiungere = q.slice(0, 500);
    history.replaceState(null, '', location.pathname + location.hash);
  }
} catch (_) {}
function applicaDaAggiungere() {
  if (!daAggiungere) return;
  const input = $('#add-input');
  input.value = daAggiungere;
  daAggiungere = '';
  input.focus();
}

async function start() {
  // mostra subito i dati in cache, poi aggiorna dalla rete
  state.gruppi = load('spesa.gruppi') || [];
  state.topics = load('spesa.topics') || {};
  state.items = load(cacheKey()) || [];
  render();
  try {
    await loadGruppi();
    render();
    await Promise.all([refreshLista(), loadCategorie()]);
    applicaDaAggiungere();
    if (load('spesa.helperOpen') && isWide()) setHelperOpen(true);
  } catch (err) {
    if (err instanceof AuthError) return handleError(err);
    await refreshLista(); // mostra l'avviso offline
  }
}

if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('sw.js').catch(() => {});
}

leggiPinDaLink();
window.addEventListener('hashchange', () => { if (leggiPinDaLink()) pinConAccesso(); });
if (state.auth) {
  start();
  if (pinDaLink) pinConAccesso();
} else adottaAccessoPrecedente().then((entrato) => { if (!entrato) showLogin(); else if (pinDaLink) pinConAccesso(); });
maybeShowInstallBanner();

// L'indirizzo vecchio (nome Tailscale) funziona solo con Tailscale acceso: invita a passare a quello pubblico.
// Sono due app diverse (ogni indirizzo ha i suoi dati): sul nuovo si entra con un PIN di /pwa.
(() => {
  if (location.hostname !== 'bennyspesa.duckdns.org') return;
  const box = $('#nuovo-indirizzo');
  const nuovo = 'https://bennyspesapub.duckdns.org:4443/app/';
  box.innerHTML = '';
  box.append('Questa app funziona solo con Tailscale acceso. Per usarla da qualsiasi rete apri il ');
  const a = document.createElement('a');
  a.href = nuovo; a.target = '_blank'; a.rel = 'noopener'; a.textContent = 'nuovo indirizzo';
  box.append(a, ' e collegati con il PIN che ricevi scrivendo /pwa al bot su Telegram. Poi puoi togliere questa icona.');
  box.hidden = false;
})();

// La PWA del bot parla con "il server" usando percorsi come /lista o /gruppi. Qui il server può essere più d'uno:
// le fonti. Ogni gruppo vive su una sola fonte. Questo file instrada ogni richiesta alla fonte giusta, traduce i
// percorsi nel dialetto di quel server e riunisce le risposte, così il resto della PWA non se ne accorge.
//
// - fonte "bot":   percorsi diretti (/lista), accesso con Authorization: Bearer
// - fonte "light": rest.php?_r=/lista, accesso con X-Token (Altervista)
// I numeri (gruppo, topic, articolo...) possono coincidere tra server: quelli della fonte n si presentano alla PWA
// aumentati di n * SCARTO e vengono riportati com'erano prima di arrivare al server.
(() => {
  const SCARTO = 1e9;
  const CHIAVE = 'spesa.fonti';
  const originale = window.fetch.bind(window);
  const sito = document.querySelector('meta[name=spesa-fonte]')?.content || 'light';
  const leggi = (k) => { try { return JSON.parse(localStorage.getItem(k)); } catch { return null; } };

  const proprio = () => (sito === 'bot'
    ? { nome: 'A51', tipo: 'bot', url: '' }
    : { nome: 'Altervista', tipo: 'light', url: new URL('../', location.href).href });
  const altro = () => (sito === 'bot'
    ? { nome: 'Altervista', tipo: 'light', url: 'https://benny59.altervista.org/spesa/' }
    : { nome: 'A51', tipo: 'bot', url: '' });

  let fonti = leggi(CHIAVE);
  if (!fonti) {  // prima apertura: si porta dietro l'accesso della versione precedente
    const vecchio = leggi('spesa.auth');
    fonti = [{ ...proprio(), ...(vecchio?.token ? { token: vecchio.token, userId: vecchio.userId, utente: vecchio.firstName, gestore: vecchio.gestore } : {}) }, altro()];
    if (fonti[0].tipo === 'light' && !fonti[0].token) {
      const t = leggi('sl.token');
      if (t) fonti[0].token = t;
    }
  }
  const salva = () => localStorage.setItem(CHIAVE, JSON.stringify(fonti));
  // Un indirizzo di Altervista vuoto o senza "https://" (per esempio "/", salvato svuotando il campo) non serve a niente: si rimette quello giusto.
  for (const f of fonti) if (f.tipo === 'light' && !/^https?:\/\/\S+$/i.test(f.url || '')) { f.url = (sito === 'bot' ? altro() : proprio()).url; salva(); }
  // Un link d'invito finito nel campo "indirizzo del server" (…/app/#invito=…) lo rende irraggiungibile: si ripara.
  for (const f of fonti) if (f.tipo === 'light' && f.url?.includes('#')) { f.url = f.url.split('#')[0].replace(/app\/(index\.html)?$/, ''); salva(); }
  const connesse = () => fonti.map((f, i) => [f, i]).filter(([f]) => f.token);

  // ---- numeri ----
  const enc = (v, k) => (v && k ? v + k * SCARTO : v);
  const dec = (v) => (v >= SCARTO ? [v % SCARTO, Math.floor(v / SCARTO)] : [v, 0]);
  const CHIAVI_ID = new Set(['gruppo_id', 'topic_id']);
  const CHIAVI_ELENCO = new Set(['item_ids', 'ids', 'esistenti']);

  /** Aggiunge lo scarto agli id delle risposte; `conId` dice se il campo "id" è un numero da tradurre. */
  function codifica(dati, k, conId) {
    if (!k) return dati;
    const vai = (x) => {
      if (Array.isArray(x)) return x.map(vai);
      if (!x || typeof x !== 'object') return x;
      const r = {};
      for (const [c, v] of Object.entries(x)) {
        if (CHIAVI_ID.has(c) || (c === 'id' && conId)) r[c] = typeof v === 'number' ? enc(v, k) : v;
        else if (CHIAVI_ELENCO.has(c) && Array.isArray(v)) r[c] = v.map((n) => enc(n, k));
        else r[c] = c === 'liste' || c === 'items' ? v : vai(v);
      }
      return r;
    };
    return vai(dati);
  }

  /** Toglie lo scarto dai numeri di una richiesta e dice a quale fonte appartengono. */
  function decodifica(oggetto, trovata) {
    const r = {};
    for (const [c, v] of Object.entries(oggetto)) {
      if ((CHIAVI_ID.has(c) || c === 'id' || c === 'tieni_id') && typeof v === 'number') {
        const [n, k] = dec(v);
        if (v >= SCARTO) trovata.push(k);
        r[c] = n;
      } else if (CHIAVI_ELENCO.has(c) && Array.isArray(v)) {
        r[c] = v.map((x) => { const [n, k] = dec(x); if (x >= SCARTO) trovata.push(k); return n; });
      } else r[c] = v;
    }
    return r;
  }

  // ---- percorsi ----
  const IN_TUTTE = [/^\/gruppi$/, /^\/lista\/(tutti|miei|oggi)$/, /^\/lista\/conteggi$/, /^\/carte\/disponibili$/];
  const SENZA_ID = [/^\/categorie$/];               // gli id delle categorie restano quelli del server
  const GREZZE = [/^\/foto\//, /^\/lista\/\d+\/foto/, /\/immagine$/, /\/pdf$/, /\/html$/, /^\/carte\/scan$/, /^\/prodotti\//];
  const gemelle = new Map();                        // id carta presentato alla PWA -> [[fonte, id vero], ...]

  async function chiama(fonte, k, metodo, percorso, query, corpo, grezzo, init) {
    const intest = new Headers(grezzo ? init.headers || {} : {});
    const q = new URLSearchParams(query);
    if (fonte.userId && q.has('user_id')) q.set('user_id', fonte.userId);
    let url;
    if (fonte.tipo === 'bot') {
      url = new URL(percorso, fonte.url || location.origin);
      q.forEach((v, c) => url.searchParams.set(c, v));
      if (fonte.token) intest.set('Authorization', `Bearer ${fonte.token}`);
    } else {
      url = new URL('rest.php', fonte.url);
      url.searchParams.set('_r', percorso);
      q.forEach((v, c) => url.searchParams.set(c, v));
      intest.set('X-Token', fonte.token || '');
    }
    let body = init.body;
    if (corpo !== undefined) {
      if (fonte.userId && 'user_id' in corpo) corpo = { ...corpo, user_id: fonte.userId };
      body = JSON.stringify(corpo);
      intest.set('Content-Type', 'application/json');
    }
    return originale(url, { ...init, method: metodo, headers: intest, body });
  }

  const TEMPO_LETTURA = 6000;
  // Conteggi del menu: il server della lista aperta si interroga a ogni giro, gli altri al massimo ogni due minuti
  // (Altervista ha limiti di traffico, l'A51 può essere irraggiungibile). Una scrittura su un server rinfresca i suoi.
  const CONTEGGI_LENTI = 120000;
  const conteggiVisti = new Map();  // fonte -> { dati, quando }
  let fonteAperta = null;           // la fonte dell'ultima lista letta
  const comeJson = (risposta) => risposta.clone().json().catch(() => ({}));
  const rispondi = (dati, stato = 200) => new Response(JSON.stringify(dati), { status: stato, headers: { 'Content-Type': 'application/json' } });

  function unisciConteggi(parti) {
    const tot = { tutti: 0, miei: 0, oggi: 0, liste: {} };
    for (const [d, k] of parti) {
      for (const c of ['tutti', 'miei', 'oggi']) tot[c] += d[c] || 0;
      for (const [chiave, n] of Object.entries(d.liste || {})) {
        const [g, t] = chiave.split(':').map(Number);
        tot.liste[`${enc(g, k)}:${enc(t, k)}`] = n;
      }
    }
    return tot;
  }

  /** La stessa carta presente su più server si vede una volta (stesso nome e stesso codice). */
  function unisciCarte(parti) {
    const viste = new Map();
    const fuori = [];
    for (const [elenco, k] of parti) {
      for (const c of elenco) {
        const chiave = `${c.nome.trim().toLowerCase()}|${c.codice}`;
        const [vero] = dec(c.id);  // l'id arriva già con lo scarto della sua fonte
        if (!viste.has(chiave)) {
          const voce = { ...c, gemelle: [[k, vero]], gruppiDi: { [k]: c.gruppi }, gruppi: undefined };
          if (fonti[k].tipo === 'light') voce.gruppiLight = c.gruppi;
          viste.set(chiave, voce);
          fuori.push(voce);
        } else {
          const voce = viste.get(chiave);
          voce.gemelle.push([k, vero]);
          voce.matrice = voce.matrice || c.matrice;
          if (c.mia && !voce.mia) Object.assign(voce, { mia: true, id: c.id });  // quella mia comanda
          voce.gruppiDi[k] = [...(voce.gruppiDi[k] || []), ...(c.gruppi || [])];
          if (fonti[k].tipo === 'light') voce.gruppiLight = voce.gruppiLight || c.gruppi;
          voce.condivisa = voce.condivisa || c.condivisa;
        }
      }
    }
    fuori.forEach((v) => gemelle.set(v.id, v.gemelle));
    return fuori;
  }

  /** Un server non riconosce più l'accesso: si scollega solo quello. Se non resta nulla, la PWA torna al login. */
  function fonteScaduta(k) {
    const nome = fonti[k].nome;
    window.Fonti.scollega(k);
    return connesse().length ? rispondi({ error: `${nome}: accesso scaduto, ricollegati da Altro → Server` }, 409) : rispondi({ error: 'Non autorizzato' }, 401);
  }

  /** Un server spento (Tailscale chiuso) non deve bloccare la vista degli altri: dopo qualche secondo si va avanti senza. */
  const entroTempo = (promessa, k) => Promise.race([promessa, new Promise((_, no) =>
    setTimeout(() => no(new TypeError(`${fonti[k].nome} non risponde`)), TEMPO_LETTURA))]);

  async function instrada(input, init) {
    const url = new URL(input instanceof Request ? input.url : input, location.href);
    const metodo = (init.method || (input instanceof Request ? input.method : 'GET')).toUpperCase();
    const percorso = url.pathname;
    const query = {};
    url.searchParams.forEach((v, c) => { query[c] = v; });
    let corpo;
    if (typeof init.body === 'string') { try { corpo = JSON.parse(init.body); } catch { corpo = undefined; } }
    const grezzo = GREZZE.some((r) => r.test(percorso)) || (init.body && corpo === undefined);

    // a quale fonte appartiene? lo dicono i numeri della richiesta
    const trovata = [];
    const idPercorso = percorso.match(/^\/(?:lista|modelli|carte|foto)\/(\d+)/);
    let percorsoVero = percorso;
    if (idPercorso) {
      const [n, k] = dec(Number(idPercorso[1]));
      if (Number(idPercorso[1]) >= SCARTO) trovata.push(k);
      percorsoVero = percorso.replace(idPercorso[1], n);
    }
    const queryVera = decodifica(Object.fromEntries(Object.entries(query).map(([c, v]) => [c, /^\d+$/.test(v) ? Number(v) : v])), trovata);
    if (Array.isArray(corpo?.ids)) corpo.ids = corpo.ids.map(Number);
    const corpoVero = corpo && typeof corpo === 'object' ? decodifica(corpo, trovata) : corpo;
    if (query.ids) queryVera.ids = query.ids.split(',').map((x) => { const [n, k] = dec(Number(x)); if (Number(x) >= SCARTO) trovata.push(k); return n; }).join(',');

    const conId = !SENZA_ID.some((r) => r.test(percorsoVero));
    const una = async (k) => {
      const f = fonti[k];
      const r = await chiama(f, k, metodo, percorsoVero, queryVera, corpoVero, grezzo, init);
      if (grezzo || !r.headers.get('Content-Type')?.includes('json')) return [r, null];
      return [r, codifica(await comeJson(r), k, conId)];
    };

    // lettura da tutte le fonti collegate
    if (metodo === 'GET' && IN_TUTTE.some((r) => r.test(percorso))) {
      const conteggi = /conteggi$/.test(percorso);
      const risultati = await Promise.allSettled(connesse().map(async ([, k]) => {
        const visto = conteggi && conteggiVisti.get(k);
        if (visto && k !== fonteAperta && Date.now() - visto.quando < CONTEGGI_LENTI) return [{ ok: true }, visto.dati, k];
        const esito = await entroTempo(una(k), k);
        if (conteggi && esito[0].ok) conteggiVisti.set(k, { dati: esito[1], quando: Date.now() });
        return [...esito, k];
      }));
      const buoni = risultati.filter((x) => x.status === 'fulfilled' && x.value[0].ok).map((x) => x.value);
      if (!buoni.length) {
        const brutto = risultati.find((x) => x.status === 'fulfilled');
        if (brutto) return brutto.value[0];
        throw new TypeError('nessun server raggiungibile');
      }
      const parti = buoni.map(([, dati, k]) => [dati, k]);
      if (/conteggi$/.test(percorso)) return rispondi(unisciConteggi(parti));
      if (/carte\/disponibili$/.test(percorso)) return rispondi(unisciCarte(parti));
      return rispondi(parti.flatMap(([d]) => d));
    }
    // alcune scritture valgono per tutti i server: la carta nuova (la copia locale resta pronta), i preferiti e la superscopetta
    if (metodo !== 'GET') conteggiVisti.clear();
    if ((metodo === 'POST' && percorso === '/carte') || (metodo === 'PUT' && percorso === '/utente/config/preferiti') ||
        (metodo === 'DELETE' && percorso === '/lista/comprati/ovunque')) {
      const esiti = await Promise.allSettled(connesse().map(async ([, k]) => (await entroTempo(una(k), k))[0]));
      const buono = esiti.find((e) => e.status === 'fulfilled' && e.value.ok);
      return buono ? buono.value : (esiti.find((e) => e.status === 'fulfilled')?.value ?? Promise.reject(new TypeError('nessun server raggiungibile')));
    }
    // una carta presente su più server si toglie da tutti
    if (metodo === 'DELETE' && /^\/carte\/\d+$/.test(percorso) && gemelle.has(Number(idPercorso[1]))) {
      const esiti = await Promise.allSettled(gemelle.get(Number(idPercorso[1])).map(([k, id]) =>
        chiama(fonti[k], k, 'DELETE', `/carte/${id}`, queryVera, undefined, false, init)));
      return esiti.find((e) => e.status === 'fulfilled')?.value ?? Promise.reject(new TypeError('nessun server raggiungibile'));
    }

    // tutto il resto va a una sola fonte: quella dei numeri, altrimenti la prima collegata
    let k = trovata.length ? trovata[0] : null;
    if (k === null && (corpoVero?.gruppo_id === 0 || queryVera.gruppo_id === 0)) k = fonti.findIndex((f) => f.tipo === 'bot' && f.token);  // lista personale del bot
    if (k === null || k < 0) k = (connesse()[0] || [null, 0])[1];
    if (!fonti[k]?.token) return rispondi({ error: 'Non autorizzato' }, 401);
    if (metodo === 'GET' && percorso === '/lista') fonteAperta = k;
    const [r, dati] = await una(k);
    if (r.status === 401) return fonteScaduta(k);
    if (r.status === 501) {
      const d = dati || await comeJson(r);
      window.__messaggio501 = d.error || 'Funzione non disponibile su questo server.';
      const t = document.querySelector('#toast');
      if (t) { t.textContent = window.__messaggio501; t.hidden = false; setTimeout(() => { t.hidden = true; }, 6000); }
    }
    return dati === null ? r : new Response(JSON.stringify(dati), { status: r.status, headers: { 'Content-Type': 'application/json' } });
  }

  window.fetch = (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : input, location.href);
    // le pagine e i file della PWA, e le chiamate dirette alle API di Altervista (api.php), passano senza modifiche
    if (url.origin !== location.origin || /\.(php|js|css|json|png|svg)$/.test(url.pathname) || url.pathname.endsWith('/') || url.pathname.startsWith('/spesa/')) {
      return originale(input, init);
    }
    return instrada(input, init);
  };

  // Chi è su entrambi i server ha su Altervista le stesse iniziali dell'A51 (dove sono uniche e legate a Telegram).
  async function allineaIniziali() {
    const trova = (tipo) => fonti.find((f) => f.tipo === tipo && f.token);
    const bot = trova('bot');
    const light = trova('light');
    if (!bot?.userId || !light) return;
    const io = await (await originale(new URL(`/me?user_id=${bot.userId}`, bot.url || location.origin), { headers: { Authorization: `Bearer ${bot.token}` } })).json();
    if (io.initials) {
      await originale(new URL('api.php', light.url), { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Token': light.token }, body: JSON.stringify({ azione: 'iniziali', iniziali: io.initials }) });
    }
  }
  // Chi ha ancora il token unico (uguale per tutti) ne riceve uno personale, valido solo per questo dispositivo.
  // Se il server non lo offre o non risponde, resta quello di prima: si riprova alla prossima apertura.
  async function personalizzaToken() {
    const f = fonti.find((x) => x.tipo === 'bot' && x.token && x.token !== '-' && !x.token.startsWith('spt_') && x.userId);
    if (!f) return;
    const res = await originale(new URL('/token/personale', f.url || location.origin), {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${f.token}` },
      body: JSON.stringify({ user_id: f.userId, dispositivo: 'PWA' }),
      cache: 'no-store'
    });
    if (!res.ok) return;
    const nuovo = (await res.json().catch(() => ({}))).api_token;
    if (typeof nuovo === 'string' && nuovo.startsWith('spt_')) { f.token = nuovo; salva(); }
  }
  personalizzaToken().catch(() => {}).then(allineaIniziali).catch(() => {});

  // ---- interfaccia per il resto della PWA ----
  window.Fonti = {
    SCARTO, tutte: () => fonti, connesse,
    /** La fonte di Altervista (dialetto light), se c'è. */
    light: () => { const i = fonti.findIndex((f) => f.tipo === 'light'); return i < 0 ? null : { ...fonti[i], indice: i }; },
    bot: () => { const i = fonti.findIndex((f) => f.tipo === 'bot'); return i < 0 ? null : { ...fonti[i], indice: i }; },
    imposta(indice, valori) { Object.assign(fonti[indice], valori); salva(); },
    scollega(indice) { for (const c of ['token', 'userId', 'utente', 'gestore']) delete fonti[indice][c]; salva(); },
    /** Salva l'indirizzo di un server. Ritorna false (e non salva) se quello di Altervista non è un indirizzo web. */
    aggiungiUrl(indice, url) {
      const f = fonti[indice];
      if (f.tipo !== 'bot' && !/^https?:\/\/\S+$/i.test(url)) return false;
      f.url = url.endsWith('/') || f.tipo === 'bot' ? url : url + '/';
      salva();
      return true;
    },
    primaria: () => connesse()[0]?.[0] || null,
    gemelleDi: (id) => gemelle.get(id) || null,
    /** Il numero com'è sul server `indice`, o null se appartiene a un altro server. */
    vero: (id, indice) => (Math.floor(id / SCARTO) === indice ? id % SCARTO : null),
    pulisci() { fonti.forEach((f, i) => { for (const c of ['token', 'userId', 'utente', 'gestore']) delete f[c]; }); salva(); },
    originale,
  };
  salva();
})();

'use strict';
// Menu → Ospiti: il creatore aggiunge ai gruppi dell'A51 persone senza Telegram, le mette in pausa o le riammette.
// Parla con l'API del bot (token personale). Il server rifiuta comunque chi non è creatore.
(() => {
  const bot = () => Fonti.bot();
  let creatore = null;

  async function chiama(percorso, corpo) {
    const f = bot();
    const url = corpo ? percorso : `${percorso}?user_id=${encodeURIComponent(f.userId)}`;
    const r = await fetch(url, { method: corpo ? 'POST' : 'GET', cache: 'no-store',
      headers: { Authorization: `Bearer ${f.token}`, ...(corpo ? { 'Content-Type': 'application/json' } : {}) },
      body: corpo ? JSON.stringify({ user_id: f.userId, ...corpo }) : undefined });
    const d = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(d.error || `Errore ${r.status}`);
    return d;
  }

  /** Vero se l'utente collegato all'A51 è il creatore (chiede /me una volta sola). */
  window.ospitiDisponibili = async () => {
    const f = bot();
    if (!f || !f.token || !f.userId) return false;
    if (creatore === null) {
      try { creatore = Boolean((await chiama('/me')).is_creator); } catch { return false; }
    }
    return creatore;
  };

  function el(tag, attributi = {}, ...figli) {
    const n = document.createElement(tag);
    for (const [k, v] of Object.entries(attributi)) {
      if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
      else if (k === 'class') n.className = v;
      else if (k === 'value') n.value = v;
      else if (v !== false && v !== null) n.setAttribute(k, v);
    }
    n.append(...figli.flat().filter((f) => f !== null && f !== false && f !== undefined));
    return n;
  }
  const bottone = (testo, azione, classe = '') => el('button', { type: 'button', class: classe, onclick: azione }, testo);
  // Il toast della pagina resta sotto la finestra modale: l'avviso va scritto dentro la finestra aperta.
  const avvisa = (t) => {
    const aperte = document.querySelectorAll('dialog[open]');
    const d = aperte[aperte.length - 1];
    if (!d) return;
    let p = d.querySelector('.ospiti-avviso');
    if (!p) { p = document.createElement('p'); p.className = 'ospiti-avviso'; p.setAttribute('role', 'alert'); p.style.cssText = 'color:#b00020;font-weight:600;margin:8px 0'; d.insertBefore(p, d.children[1] || null); }
    p.textContent = t;
    clearTimeout(p._t); p._t = setTimeout(() => p.remove(), 6000);
  };

  function finestra(id, titolo, contenuto) {
    const viejo = document.getElementById(id); if (viejo) viejo.remove();
    const d = el('dialog', { id },
      el('div', { class: 'foto-head' }, el('h3', {}, titolo),
        el('button', { type: 'button', class: 'icon-btn', 'aria-label': 'Chiudi', onclick: () => d.close() }, '✕')),
      contenuto);
    d.addEventListener('close', () => d.remove());
    document.body.append(d);
    d.showModal();
    return d;
  }

  function mostraLink(r) {
    const campo = el('input', { value: r.link, readonly: '', onfocus: (e) => e.target.select() });
    finestra('dlg-ospite-link', `Link per ${r.nome}`, el('div', {},
      el('p', { class: 'muted' }, `Vale ${r.minuti} minuti, una volta sola. Il codice da solo è ${r.pin}.`), campo,
      el('div', { class: 'gestione-riga' },
        navigator.share ? bottone('Condividi', () => navigator.share({ text: r.messaggio }).catch(() => {}), 'primary') : null,
        bottone('Copia il messaggio', () => navigator.clipboard.writeText(r.messaggio).then(() => avvisa('Copiato'), () => campo.select())))));
  }

  async function disegna(dialogo) {
    const dati = await chiama('/ospiti');
    const azione = (percorso, corpo, conLink) => chiama(percorso, corpo).then((r) => { disegna(dialogo).catch(() => {}); if (conLink) mostraLink(r); }).catch((e) => avvisa(e.message));
    const nuovoLink = (g, o) => azione('/ospiti', { gruppo_id: g.id, nome: o.nome }, true);
    const elimina = (o) => { if (confirm(`Eliminare ${o.nome}? Perde l'accesso e i dispositivi collegati; gli articoli già inseriti restano.`)) azione('/ospiti/elimina', { ospite_id: o.user_id }); };
    const tutti = [...new Map([...dati.gruppi.flatMap((g) => g.ospiti), ...dati.in_pausa].map((o) => [o.user_id, o])).values()];
    const tipo = (o) => (o.reale ? 'ID Telegram' : 'senza Telegram');
    const blocchi = dati.gruppi.map((g) => {
      const altri = tutti.filter((o) => !g.ospiti.some((x) => x.user_id === o.user_id));
      const nome = el('input', { placeholder: 'Nome della persona', maxlength: '30' });
      const id = el('input', { placeholder: 'ID Telegram (facoltativo)', inputmode: 'numeric', pattern: '[0-9]*' });
      return el('div', { class: 'gestione-blocco' },
        el('h4', {}, g.nome),
        g.ospiti.length ? g.ospiti.map((o) => el('div', { class: 'gestione-riga' },
          el('span', { class: 'grow' }, o.nome, ' ', el('span', { class: 'muted' }, `· ${tipo(o)} · ${o.dispositivi ? 'app collegata' : 'app non ancora collegata'}`)),
          bottone('🔗 Nuovo link', () => nuovoLink(g, o)),
          bottone('⏸ Pausa', () => azione('/ospiti/pausa', { gruppo_id: g.id, nome: o.nome })),
          bottone('🗑', () => elimina(o)))) : el('p', { class: 'muted' }, 'Nessun ospite in questo gruppo.'),
        altri.length ? [el('p', { class: 'muted' }, 'Ospiti non in questo gruppo:'), ...altri.map((o) => el('div', { class: 'gestione-riga' },
          el('span', { class: 'grow' }, o.nome, ' ', el('span', { class: 'muted' }, `· ${tipo(o)}`)),
          bottone('➕ Aggiungi qui', () => azione('/ospiti', { gruppo_id: g.id, nome: o.nome }, true))))] : null,
        el('div', { class: 'gestione-riga' }, nome, id),
        el('div', { class: 'gestione-riga' },
          bottone('✉️ Aggiungi', () => { if (nome.value.trim()) azione('/ospiti', { gruppo_id: g.id, nome: nome.value, telegram_id: id.value.trim() }, true); }, 'primary')));
    });
    const inPausa = dati.in_pausa.length ? [el('div', { class: 'gestione-blocco' }, el('h4', {}, 'Senza gruppo (in pausa o appena registrati)'),
      ...dati.in_pausa.map((o) => el('div', { class: 'gestione-riga' }, el('span', { class: 'grow' }, o.nome, ' ', el('span', { class: 'muted' }, `· ${tipo(o)}`)), bottone('🗑', () => elimina(o)))))] : [];
    dialogo.querySelector('.ospiti-corpo').replaceChildren(...blocchi, ...inPausa);
  }

  window.apriOspiti = async () => {
    const corpo = el('div', { class: 'ospiti-corpo' }, el('p', { class: 'muted' }, 'Caricamento…'));
    const d = finestra('dlg-ospiti', '👥 Ospiti senza Telegram', el('div', {},
      el('p', { class: 'muted' }, 'Persone che usano l\'app o la PWA senza stare nel gruppo Telegram. L\'ID Telegram è facoltativo: con /ospite in chat privata col bot (tasto "Scegli la persona") la registri senza dover copiare l\'ID. Senza ID la persona non ha Telegram. In pausa non vedono più il gruppo.'), corpo));
    try { await disegna(d); } catch (e) { d.close(); avvisa(e.message); }
  };
})();

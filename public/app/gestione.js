'use strict';
// Parte "creatore": gruppi, liste, membri, inviti. Parla con ../api.php (stesso token della PWA).
// Chi non è creatore non vede la voce di menu e il server rifiuta comunque le azioni.
(() => {
  const light = () => Fonti.light();
  let cambiato = false;

  async function chiama(azione, parametri = {}) {
    const r = await fetch(new URL('api.php', light().url), { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Token': light().token },
      body: JSON.stringify({ azione, ...parametri }), cache: 'no-store' });
    const d = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(d.errore || `Errore ${r.status}`);
    return d;
  }

  function el(tag, attributi = {}, ...figli) {
    const n = document.createElement(tag);
    for (const [k, v] of Object.entries(attributi)) {
      if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
      else if (k === 'class') n.className = v;
      else if (k === 'checked' || k === 'value') n[k] = v;
      else if (v !== false && v !== null) n.setAttribute(k, v);
    }
    n.append(...figli.flat().filter((f) => f !== null && f !== false && f !== undefined));
    return n;
  }
  const bottone = (testo, azione, classe = '') => el('button', { type: 'button', class: classe, onclick: azione }, testo);
  const avvisa = (t) => { const x = document.querySelector('#toast'); if (x) { x.textContent = t; x.hidden = false; setTimeout(() => { x.hidden = true; }, 3000); } };

  function finestra(id, titolo, contenuto, alChiudere) {
    document.getElementById(id)?.remove();
    const d = el('dialog', { id },
      el('div', { class: 'foto-head' }, el('h3', {}, titolo),
        el('button', { type: 'button', class: 'icon-btn', 'aria-label': 'Chiudi', onclick: () => d.close() }, '✕')),
      contenuto);
    d.addEventListener('close', () => { d.remove(); alChiudere?.(); });
    document.body.append(d);
    d.showModal();
    return d;
  }

  // ---- link d'invito ----
  function mostraLink(codice, titolo) {
    const link = new URL(`#invito=${codice}`, new URL('app/', light().url)).href;
    const campo = el('input', { value: link, readonly: '', onfocus: (e) => e.target.select() });
    finestra('dlg-invito', titolo, el('div', {},
      el('p', { class: 'muted' }, 'Vale una sola volta, per 7 giorni.'), campo,
      el('div', { class: 'gestione-riga' },
        navigator.share ? bottone('Condividi', () => navigator.share({ text: link }).catch(() => {}), 'primary') : null,
        bottone('Copia', () => navigator.clipboard.writeText(link).then(() => avvisa('Copiato'), () => campo.select())))));
  }

  window.collegaDispositivo = () => chiama('mio_dispositivo').then((r) => mostraLink(r.codice, 'Il tuo nuovo dispositivo')).catch((e) => avvisa(e.message));

  // ---- condividere una mia carta con i gruppi ----
  window.condividiCarta = async (carta) => {
    try {
      if (!light()?.token) return avvisa('Per condividere con i gruppi di Altervista collega prima Altervista (menu → Server)');
      const k = light().indice;
      const gruppi = (await (await fetch('/gruppi')).json()).map((g) => ({ ...g, id: Fonti.vero(g.id, k) })).filter((g) => g.id !== null);
      if (!gruppi.length) return avvisa('Non hai gruppi su Altervista');
      const condivisi = carta.gruppiLight || carta.gruppi || [];
      const scelte = gruppi.map((g) => [g, el('input', { type: 'checkbox', checked: condivisi.includes(g.id) })]);
      const d = finestra('dlg-condividi-carta', `Condividi ${carta.nome}`, el('div', {},
        scelte.map(([g, c]) => el('label', { class: 'gestione-riga' }, c, g.nome)),
        el('div', { class: 'gestione-riga' }, bottone('Salva', async () => {
          try {
            // se la carta non c'è ancora su Altervista la si crea lì (copia locale), poi si condivide
            const gemella = (carta.gemelle || []).find(([i]) => i === k);
            const scelti = scelte.filter(([, c]) => c.checked).map(([g]) => g.id);
            await chiama('carta_salva', { id: gemella ? gemella[1] : Fonti.vero(carta.id, k) || 0, nome: carta.nome, codice: carta.codice, formato: carta.formato, gruppi: scelti });
            Object.assign(carta, { gruppiLight: scelti, gruppiDi: { ...carta.gruppiDi, [k]: scelti }, condivisa: carta.condivisa || scelti.length > 0 });
            window.ridisegnaCarte();
            d.close();
            avvisa('Condivisione salvata');
          } catch (e) { avvisa(e.message); }
        }, 'primary'))));
    } catch (e) { avvisa(e.message); }
  };

  // ---- gestione ----
  let dati = null;
  let dialogo = null;

  async function azione(nome, parametri) {
    try {
      dati = await chiama(nome, parametri);
      cambiato = true;
      disegna();
    } catch (e) { avvisa(e.message); }
  }

  const invito = (parametri, titolo) => chiama('invito_crea', parametri).then((r) => mostraLink(r.codice, titolo)).catch((e) => avvisa(e.message));

  function rinomina(oggetto, cosa) {
    const nome = prompt(`Nuovo nome ${cosa}`, oggetto.nome);
    if (nome?.trim()) azione('gruppo_rinomina', { gruppo: oggetto.id, nome });
  }

  function bloccoGruppo(g) {
    const fuori = dati.utenti.filter((u) => !g.membri.some((m) => m.id === u.id));
    const nomeUtente = (id) => dati.utenti.find((u) => u.id === id)?.nome;
    return el('div', { class: 'gestione-blocco' },
      el('h4', {}, g.nome, ' ', bottone('✎', () => rinomina(g, 'del gruppo'))),
      el('div', { class: 'gestione-riga' },
        el('span', { class: 'muted grow' }, g.riservato ? '🔒 Riservato: ognuno vede i propri articoli e quelli del creatore' : 'Aperto: tutti vedono tutto'),
        bottone(g.riservato ? 'Rendi aperto' : 'Rendi riservato', () => azione('gruppo_riservato', { gruppo: g.id, riservato: !g.riservato }))),
      g.membri.map((m) => el('div', { class: 'gestione-riga' },
        el('span', { class: 'grow' }, nomeUtente(m.id), m.pausa ? el('span', { class: 'muted' }, ' · in pausa') : null),
        bottone(m.pausa ? '▶ Riattiva' : '⏸ Pausa', () => azione('membro_pausa', { gruppo: g.id, utente: m.id, pausa: !m.pausa })),
        bottone('✕', () => { if (confirm('Togliere dal gruppo?')) azione('membro_togli', { gruppo: g.id, utente: m.id }); }))),
      fuori.length ? el('select', { onchange: (e) => e.target.value && azione('membro_aggiungi', { gruppo: g.id, utente: +e.target.value }) },
        el('option', { value: '' }, 'Aggiungi un utente…'), fuori.map((u) => el('option', { value: u.id }, u.nome))) : null,
      g.liste.length ? el('div', { class: 'gestione-riga' }, el('span', { class: 'muted grow' }, `Liste di ${g.nome} · principale: ${g.principale}`),
        bottone('✎', () => { const n = prompt('Nome della lista principale', g.principale); if (n?.trim()) azione('principale_rinomina', { gruppo: g.id, nome: n }); })) : null,
      g.liste.map((l) => el('div', { class: 'gestione-riga' },
        el('span', { class: 'grow' }, l.nome),
        bottone('✎', () => rinomina(l, 'della lista')),
        bottone('✕', () => { if (confirm(`Eliminare la lista ${l.nome}?`)) azione('gruppo_elimina', { gruppo: l.id }); }))),
      el('div', { class: 'gestione-riga' },
        bottone('+ Nuova lista', () => { const n = prompt(`Nome della nuova lista di ${g.nome}`); if (n?.trim()) azione('lista_crea', { gruppo: g.id, nome: n }); }),
        bottone('✉️ Invita una persona nuova', () => invito({ gruppo: g.id }, `Invito a ${g.nome}`)),
        bottone('Elimina gruppo', () => { if (confirm(`Eliminare ${g.nome} con tutte le sue liste?`)) azione('gruppo_elimina', { gruppo: g.id }); }, 'danger')));
  }

  function disegna() {
    const nome = el('input', { placeholder: 'Nuovo gruppo', maxlength: 60, required: '' });
    dialogo.querySelector('.gestione-corpo')?.remove();
    dialogo.append(el('div', { class: 'gestione-corpo' },
      el('form', { class: 'gestione-riga', onsubmit: (e) => { e.preventDefault(); azione('gruppo_crea', { nome: nome.value }); } },
        el('span', { class: 'grow' }, nome), el('button', { class: 'primary' }, 'Crea gruppo')),
      dati.gruppi.map(bloccoGruppo),
      el('h4', {}, 'Utenti'),
      dati.utenti.map((u) => el('div', { class: 'gestione-riga' },
        el('span', { class: 'grow' }, u.nome, u.gestore ? ' (creatore)' : ''),
        bottone(`✎ ${u.iniziali}`, () => { const i = prompt(`Iniziali di ${u.nome} (2 caratteri)`, u.iniziali); if (i?.trim()) azione('iniziali', { utente: u.id, iniziali: i }); }),
        u.gestore ? null : bottone('🔗 Nuovo accesso', () => chiama('utente_dispositivo', { utente: u.id }).then((r) => mostraLink(r.codice, `Accesso per ${u.nome}`)).catch((e) => avvisa(e.message))),
        u.gestore ? null : bottone('✕', () => { if (confirm(`Eliminare ${u.nome}? Perde l'accesso e le sue carte.`)) azione('utente_elimina', { utente: u.id }); })))));
  }

  window.apriGestione = async () => {
    cambiato = false;
    dialogo = finestra('dlg-gestione', '⚙️ Gestione', el('p', { class: 'muted gestione-corpo' }, 'Carico…'), () => { if (cambiato) location.reload(); });
    try { dati = await chiama('gestione'); disegna(); } catch (e) { dialogo.close(); avvisa(e.message); }
  };
})();

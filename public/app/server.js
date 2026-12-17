'use strict';
// Menu → Server: mostra i server (fonti) a cui la PWA è collegata e permette di collegarne o scollegarne uno.
(() => {
  const el = (tag, attributi = {}, ...figli) => {
    const n = document.createElement(tag);
    for (const [k, v] of Object.entries(attributi)) {
      if (k.startsWith('on')) n.addEventListener(k.slice(2), v);
      else if (k === 'class') n.className = v;
      else if (k === 'value') n.value = v;
      else if (v !== false && v !== null) n.setAttribute(k, v);
    }
    n.append(...figli.flat().filter((f) => f !== null && f !== false));
    return n;
  };

  window.apriServer = () => {
    document.getElementById('dlg-server')?.remove();
    const d = el('dialog', { id: 'dlg-server' },
      el('div', { class: 'foto-head' }, el('h3', {}, '🌐 Server'),
        el('button', { type: 'button', class: 'icon-btn', 'aria-label': 'Chiudi', onclick: () => d.close() }, '✕')),
      el('p', { class: 'muted' }, 'Ogni gruppo vive su un solo server. Collegandoli entrambi li vedi tutti nello stesso menu.'),
      ...Fonti.tutte().map((f, i) => {
        const url = el('input', { value: f.url || (f.tipo === 'bot' ? '(questo sito)' : ''), placeholder: 'https://…', readonly: f.tipo === 'bot' && !f.url && document.querySelector('meta[name=spesa-fonte]')?.content === 'bot' ? '' : null,
          onchange: (e) => {
            const v = e.target.value.trim();
            if (f.tipo !== 'light' || !v.includes('invito=')) { if (Fonti.aggiungiUrl(i, v) === false) e.target.value = f.url; return; }
            e.target.value = f.url; // è un invito, non un indirizzo: va alla schermata di accesso
            d.close();
            window.showLogin(v);
          } });
        return el('div', { class: 'gestione-blocco' },
          el('h4', {}, `${f.nome} `, el('span', { class: 'muted' }, f.token ? `· collegato come ${f.utente || '?'}` : '· non collegato')),
          f.url !== undefined && !(f.tipo === 'bot' && document.querySelector('meta[name=spesa-fonte]')?.content === 'bot') ? url : null,
          el('div', { class: 'gestione-riga' },
            f.token
              ? el('button', { type: 'button', onclick: () => { if (Fonti.connesse().length > 1 || confirm('È l\'unico server collegato: servirà un nuovo accesso. Continuare?')) { Fonti.scollega(i); d.close(); location.reload(); } } }, 'Scollega')
              : el('button', { type: 'button', class: 'primary', onclick: () => { d.close(); window.showLogin(); } },
                f.tipo === 'bot' ? 'Collega con il PIN' : 'Collega con un invito')));
      }));
    document.body.append(d);
    d.addEventListener('close', () => d.remove());
    d.showModal();
  };
})();

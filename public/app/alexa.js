'use strict';
// Menu → Alexa: il creatore sceglie in quale gruppo e topic entrano le voci della lista della spesa di Alexa.
// Le importa il poller sull'A51 (scripts/alexa_lista): legge la scelta dal database a ogni giro. Il server rifiuta chi non è creatore.
(() => {
  async function chiama(corpo) {
    const f = Fonti.bot();
    const url = corpo ? '/alexa/destinazione' : `/alexa/destinazione?user_id=${encodeURIComponent(f.userId)}`;
    const r = await fetch(url, { method: corpo ? 'POST' : 'GET', cache: 'no-store',
      headers: { Authorization: `Bearer ${f.token}`, ...(corpo ? { 'Content-Type': 'application/json' } : {}) },
      body: corpo ? JSON.stringify({ user_id: f.userId, ...corpo }) : undefined });
    const d = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(d.error || `Errore ${r.status}`);
    return d;
  }

  window.apriAlexa = async () => {
    const vecchio = document.getElementById('dlg-alexa'); if (vecchio) vecchio.remove();
    const gruppo = document.createElement('select');
    const topic = document.createElement('select');
    const esito = document.createElement('p'); esito.className = 'muted'; esito.setAttribute('role', 'status');
    const salva = document.createElement('button'); salva.type = 'button'; salva.className = 'primary'; salva.textContent = 'Salva';
    const chiudi = document.createElement('button'); chiudi.type = 'button'; chiudi.className = 'icon-btn'; chiudi.setAttribute('aria-label', 'Chiudi'); chiudi.textContent = '✕';
    const testa = document.createElement('div'); testa.className = 'foto-head';
    const titolo = document.createElement('h3'); titolo.textContent = '🔊 Alexa: lista di destinazione';
    testa.append(titolo, chiudi);
    const spiega = document.createElement('p'); spiega.className = 'muted';
    spiega.textContent = 'Le voci aggiunte a voce nella lista della spesa di Alexa entrano nel gruppo e nel topic scelti qui (con la categoria Alexa e autore AX). Vale dal prossimo controllo, entro un paio di minuti.';
    const riga = document.createElement('div'); riga.className = 'gestione-riga'; riga.append(gruppo, topic);
    const d = document.createElement('dialog'); d.id = 'dlg-alexa';
    d.append(testa, spiega, riga, esito, salva);
    chiudi.addEventListener('click', () => d.close());
    d.addEventListener('close', () => d.remove());
    document.body.append(d); d.showModal();
    let dati;
    try { dati = await chiama(); } catch (e) { esito.textContent = e.message; return; }
    const riempiTopic = (scelto) => {
      const g = dati.gruppi.find((x) => String(x.id) === gruppo.value);
      topic.replaceChildren(...(g ? g.topics : []).map((t) => new Option(t.nome, t.topic_id, false, t.topic_id === scelto)));
    };
    gruppo.replaceChildren(...dati.gruppi.map((g) => new Option(g.nome, g.id, false, g.id === dati.gruppo_id)));
    gruppo.addEventListener('change', () => riempiTopic(0));
    riempiTopic(dati.topic_id);
    salva.addEventListener('click', async () => {
      salva.disabled = true;
      try {
        const r = await chiama({ gruppo_id: Number(gruppo.value), topic_id: Number(topic.value) });
        esito.textContent = `Salvato: ${r.gruppo} › ${r.topic}`;
      } catch (e) { esito.textContent = e.message; }
      salva.disabled = false;
    });
  };
})();

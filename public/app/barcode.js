// Codici a barre disegnati sul telefono: le carte si leggono anche senza rete.
// codifica() restituisce una stringa di moduli: '1' barra, '0' spazio.
(function (radice) {
  'use strict';

  const alterna = (larghezze) => [...larghezze].map((n, i) => (i % 2 ? '0' : '1').repeat(+n)).join('');

  // --- EAN ---
  const EAN_L = ['0001101', '0011001', '0010011', '0111101', '0100011', '0110001', '0101111', '0111011', '0110111', '0001011'];
  const EAN_PARITA = ['LLLLLL', 'LLGLGG', 'LLGGLG', 'LLGGGL', 'LGLLGG', 'LGGLLG', 'LGGGLL', 'LGLGLG', 'LGLGGL', 'LGGLGL'];
  const inverti = (s) => [...s].map((c) => (c === '1' ? '0' : '1')).join('');
  const EAN_R = EAN_L.map(inverti);
  const EAN_G = EAN_R.map((s) => [...s].reverse().join(''));

  function conControllo(cifre, lunghezza) {
    if (!/^\d+$/.test(cifre) || cifre.length < lunghezza - 1 || cifre.length > lunghezza) return null;
    if (cifre.length === lunghezza) return cifre;
    const somma = [...cifre].reverse().reduce((s, c, i) => s + +c * (i % 2 ? 1 : 3), 0);
    return cifre + ((10 - (somma % 10)) % 10);
  }

  function ean13(codice) {
    const c = conControllo(codice, 13);
    if (!c) return null;
    const parita = EAN_PARITA[+c[0]];
    const sinistra = [...c.slice(1, 7)].map((d, i) => (parita[i] === 'L' ? EAN_L : EAN_G)[+d]).join('');
    const destra = [...c.slice(7)].map((d) => EAN_R[+d]).join('');
    return '101' + sinistra + '01010' + destra + '101';
  }

  function ean8(codice) {
    const c = conControllo(codice, 8);
    if (!c) return null;
    return '101' + [...c.slice(0, 4)].map((d) => EAN_L[+d]).join('') + '01010' +
      [...c.slice(4)].map((d) => EAN_R[+d]).join('') + '101';
  }

  // --- Code 128 (set B, oppure C per sole cifre in numero pari) ---
  const C128 = ('212222 222122 222221 121223 121322 131222 122213 122312 132212 221213 221312 231212 112232 122132 122231 ' +
    '113222 123122 123221 223211 221132 221231 213212 223112 312131 311222 321122 321221 312212 322112 322211 ' +
    '212123 212321 232121 111323 131123 131321 112313 132113 132311 211313 231113 231311 112133 112331 132131 ' +
    '113123 113321 133121 313121 211331 231131 213113 213311 213131 311123 311321 331121 312113 312311 332111 ' +
    '314111 221411 431111 111224 111422 121124 121421 141122 141221 112214 112412 122114 122411 142112 142211 ' +
    '241211 221114 413111 241112 134111 111242 121142 121241 114212 124112 124211 411212 421112 421211 212141 ' +
    '214121 412121 111143 111341 131141 114113 114311 411113 411311 113141 114131 311141 411131 211412 211214 ' +
    '211232 2331112').split(' ');

  function code128(codice) {
    if (!/^[\x20-\x7e]+$/.test(codice)) return null;
    const soloCoppie = /^(\d\d){2,}$/.test(codice);
    const valori = soloCoppie
      ? [105, ...codice.match(/\d\d/g).map(Number)]
      : [104, ...[...codice].map((c) => c.charCodeAt(0) - 32)];
    const controllo = valori.reduce((s, v, i) => s + v * (i || 1), 0) % 103;
    return [...valori, controllo, 106].map((v) => alterna(C128[v])).join('');
  }

  // --- Code 39 ---
  const C39_CAR = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ-. $/+%*';
  const C39 = ('000110100 100100001 001100001 101100000 000110001 100110000 001110000 000100101 100100100 001100100 ' +
    '100001001 001001001 101001000 000011001 100011000 001011000 000001101 100001100 001001100 000011100 ' +
    '100000011 001000011 101000010 000010011 100010010 001010010 000000111 100000110 001000110 000010110 ' +
    '110000001 011000001 111000000 010010001 110010000 011010000 010000101 110000100 011000100 010101000 ' +
    '010100010 010001010 000101010 010010100').split(' ');

  function code39(codice) {
    if (!/^[0-9A-Z .$/+%-]+$/.test(codice)) return null;
    return [...`*${codice}*`]
      .map((c) => alterna([...C39[C39_CAR.indexOf(c)]].map((b) => (b === '1' ? 3 : 1)).join('')))
      .join('0');
  }

  // --- Interleaved 2 of 5 ---
  const ITF = ['00110', '10001', '01001', '11000', '00101', '10100', '01100', '00011', '10010', '01010'];

  function itf(codice) {
    if (!/^(\d\d)+$/.test(codice)) return null;
    let larghezze = '1111';
    for (const [barre, spazi] of codice.match(/\d\d/g)) {
      for (let i = 0; i < 5; i++) larghezze += (ITF[barre][i] === '1' ? '3' : '1') + (ITF[spazi][i] === '1' ? '3' : '1');
    }
    return alterna(larghezze + '311');
  }

  const FORMATI = { ean13, ean8, code128, code39, code25interleaved: itf };
  const codifica = (formato, codice) => (FORMATI[formato] ? FORMATI[formato](codice) : null);

  if (typeof module !== 'undefined') module.exports = { codifica };
  else radice.codifica = codifica;
})(typeof window !== 'undefined' ? window : globalThis);

// Bank statement reading for Coin Diary, done entirely in this browser.
// The picked PDF is opened with pdf.js, its text is read with positions,
// and only the table rows go back to the app as JSON. The file itself is
// never uploaded or stored. pdf.js is downloaded on first use.
//
// The row reader (readStatement) is plain JavaScript so it can be tested
// with Node: node tool/check_statement.js <statement.pdf>
(function (root) {
  const AMOUNT = /^-?[\d,]+\.\d{2}$/;
  const DATE = /^(\d{4})-(\d{2})-(\d{2})$/;
  const money = (s) => Math.round(parseFloat(s.replace(/,/g, '')) * 100);

  function lines(items) {
    // Group text pieces that share a baseline (within 2.5 pt).
    const sorted = items.slice().sort((a, b) => b.y - a.y || a.x - b.x);
    const out = [];
    for (const it of sorted) {
      const last = out[out.length - 1];
      if (last && Math.abs(last.y - it.y) <= 2.5) last.items.push(it);
      else out.push({ y: it.y, items: [it] });
    }
    for (const l of out) l.items.sort((a, b) => a.x - b.x);
    return out;
  }

  // One line's pieces as text. Some PDFs (TRA receipt verification pages)
  // store text in tiny pieces — "150" "," "000" "." "00", "14" "/" "10":
  // pieces that touch are joined as they are, others with a space.
  function glue(items) {
    let s = '';
    let end = null;
    for (const it of items) {
      if (end != null) s += it.x - end < 1.5 ? '' : ' ';
      s += it.s;
      end = it.x + (it.w || 0);
    }
    return s;
  }

  /**
   * pages: [[{s, x, y, w}]] text pieces per page (PDF coordinates, y up).
   * Returns {bank, account, name, period, totalDebit, totalCredit, currency,
   *          rows: [{sn, date, valueDate, details, channel, ref, debit,
   *                  credit, balance}], checked}
   * Amounts are in cents. Rows come newest first, as on the statement.
   */
  function readStatement(pages) {
    const result = { bank: '', account: '', name: '', period: '', currency: 'TZS',
      totalDebit: null, totalCredit: null, rows: [], checked: false };
    const all = pages.flat();
    const text = all.map((i) => i.s).join(' ');
    if (/CRDB/i.test(text) || /TOMPESA|SIMAPP/.test(text)) result.bank = 'crdb';

    // Header facts: the value sits to the right of its label on the same line.
    const valueAfter = (label) => {
      for (const page of pages) {
        for (const l of lines(page)) {
          const i = l.items.findIndex((t) => t.s.trim().toLowerCase().startsWith(label));
          if (i >= 0 && l.items[i + 1]) return l.items[i + 1].s.trim();
        }
      }
      return '';
    };
    result.account = valueAfter('account no');
    result.name = valueAfter('account name');
    result.period = valueAfter('statement period');
    result.currency = valueAfter('currency') || 'TZS';
    const td = valueAfter('total debit');
    const tc = valueAfter('total credit');
    if (AMOUNT.test(td)) result.totalDebit = money(td);
    if (AMOUNT.test(tc)) result.totalCredit = money(tc);

    for (const page of pages) {
      const head = (name) => page.find((t) => t.s.trim().toUpperCase() === name);
      const hDebit = head('DEBIT');
      const hCredit = head('CREDIT');
      const hBal = head('BOOK BALANCE') || head('BALANCE');
      const hDate = head('TRANS DATE');
      const hChannel = head('CHANNEL ID');
      const hValue = head('VALUE DATE');
      if (!hDebit || !hCredit || !hBal || !hDate) continue;
      const headY = hDebit.y;
      const right = (t) => t.x + t.w;
      const cols = [
        ['debit', right(hDebit)],
        ['credit', right(hCredit)],
        ['balance', right(hBal)],
      ];
      const detailsFrom = right(hDate) + 2;
      const detailsTo = hChannel ? hChannel.x - 4 : hValue ? hValue.x - 4 : 1e9;
      const channelTo = hValue ? hValue.x - 4 : 1e9;

      const ls = lines(page.filter((t) => t.y < headY - 2));
      // A row starts on the line holding its serial number and date.
      const anchors = [];
      for (const l of ls) {
        const sn = l.items.find((t) => /^\d+$/.test(t.s.trim()) && t.x < hDate.x);
        const date = l.items.find((t) => DATE.test(t.s.trim()) && Math.abs(t.x - hDate.x) < 40);
        if (!sn || !date) continue;
        const row = { sn: +sn.s.trim(), date: date.s.trim(), valueDate: '', details: [],
          channel: [], debit: null, credit: null, balance: null, y: l.y };
        for (const t of l.items) {
          const s = t.s.trim();
          if (AMOUNT.test(s)) {
            // Amounts are right-aligned under their headings.
            let best = null;
            for (const [name, r] of cols) {
              const d = Math.abs(right(t) - r);
              if (!best || d < best[1]) best = [name, d];
            }
            row[best[0]] = money(s);
          } else if (DATE.test(s) && hValue && Math.abs(t.x - hValue.x) < 40) {
            row.valueDate = s;
          }
        }
        if (row.balance == null) continue;
        anchors.push(row);
      }
      if (!anchors.length) continue;

      // Detail lines are centred on their row: give each to the nearest row.
      for (const l of ls) {
        for (const t of l.items) {
          const s = t.s.trim();
          if (!s || AMOUNT.test(s) || DATE.test(s)) continue;
          if (t.x < detailsFrom - 30 && /^\d+$/.test(s)) continue; // serial number
          let near = null;
          for (const a of anchors) {
            const d = Math.abs(a.y - l.y);
            if (!near || d < near[1] - 0.01) near = [a, d];
          }
          if (!near || near[1] > 40) continue;
          if (t.x >= detailsFrom - 30 && t.x < detailsTo) near[0].details.push([l.y, t.x, s]);
          else if (t.x >= detailsTo && t.x < channelTo) near[0].channel.push(s);
        }
      }
      for (const a of anchors) {
        a.details = a.details.sort((p, q) => q[0] - p[0] || p[1] - q[1]).map((d) => d[2]).join(' ')
          .replace(/\s+/g, ' ').trim();
        a.channel = Array.from(new Set(a.channel)).join(' ');
        const ref = a.details.match(/REF:\s*([0-9a-z]{8,})/i);
        a.ref = ref ? ref[1] : '';
        delete a.y;
        result.rows.push(a);
      }
    }

    result.rows.sort((a, b) => a.sn - b.sn);
    // Trust the running balance over column positions: each row's balance
    // minus the (older) next row's balance is exactly what moved.
    const rows = result.rows;
    for (let i = 0; i < rows.length - 1; i++) {
      const r = rows[i];
      const amt = r.debit ?? r.credit;
      if (amt == null) continue;
      const delta = r.balance - rows[i + 1].balance;
      if (Math.abs(delta + amt) <= 1) { r.debit = amt; r.credit = null; }
      else if (Math.abs(delta - amt) <= 1) { r.credit = amt; r.debit = null; }
    }
    if (result.totalDebit != null && result.totalCredit != null) {
      const d = rows.reduce((s, r) => s + (r.debit || 0), 0);
      const c = rows.reduce((s, r) => s + (r.credit || 0), 0);
      result.checked = Math.abs(d - result.totalDebit) <= 1 && Math.abs(c - result.totalCredit) <= 1;
    }
    return result;
  }

  root.coinDiaryReadStatementItems = readStatement;
  if (typeof module !== 'undefined') module.exports = { readStatement };

  if (typeof window === 'undefined') return;

  // ---- Browser glue -------------------------------------------------------
  let picked = null;
  let libPromise = null;
  const PDFJS = 'https://cdn.jsdelivr.net/npm/pdfjs-dist@3.11.174/build/';

  function loadLib() {
    if (!libPromise) {
      libPromise = new Promise((resolve, reject) => {
        if (window.pdfjsLib) return resolve(window.pdfjsLib);
        const s = document.createElement('script');
        s.src = PDFJS + 'pdf.min.js';
        s.onload = () => {
          window.pdfjsLib.GlobalWorkerOptions.workerSrc = PDFJS + 'pdf.worker.min.js';
          resolve(window.pdfjsLib);
        };
        s.onerror = () => reject(new Error('Could not load pdf.js'));
        document.head.appendChild(s);
      });
      libPromise.catch(() => { libPromise = null; });
    }
    return libPromise;
  }

  // Resolves 'ok' when a PDF was chosen, '' when cancelled.
  window.coinDiaryPickPdf = function () {
    return new Promise((resolve) => {
      const input = document.createElement('input');
      input.type = 'file';
      input.accept = 'application/pdf,.pdf';
      let done = false;
      const finish = (v) => { if (!done) { done = true; resolve(v); } };
      input.addEventListener('change', () => {
        picked = (input.files && input.files[0]) || null;
        finish(picked ? 'ok' : '');
      });
      input.addEventListener('cancel', () => finish(''));
      input.click();
    });
  };

  // Reads the chosen PDF. Resolves JSON: the statement, or {error: 'password'}
  // when the file needs a password, or {error: '...'}.
  window.coinDiaryReadPickedPdf = async function (password) {
    if (!picked) return JSON.stringify({ error: 'none' });
    try {
      const lib = await loadLib();
      const data = new Uint8Array(await picked.arrayBuffer());
      let doc;
      try {
        doc = await lib.getDocument({ data, password: password || undefined }).promise;
      } catch (e) {
        if (e && e.name === 'PasswordException') return JSON.stringify({ error: 'password' });
        throw e;
      }
      const pages = [];
      for (let n = 1; n <= doc.numPages; n++) {
        const page = await doc.getPage(n);
        const tc = await page.getTextContent();
        pages.push(tc.items.filter((i) => i.str && i.str.trim()).map((i) => ({
          s: i.str, x: i.transform[4], y: i.transform[5], w: i.width,
        })));
      }
      // A scanned PDF (pictures of pages, no text in it): draw each page
      // and read it like a photo (web/ocr.js), up to 4 pages.
      let scanned = '';
      if (pages.every((p) => p.length < 3) && window.coinDiaryOcrCanvas) {
        const parts = [];
        for (let n = 1; n <= Math.min(doc.numPages, 4); n++) {
          const page = await doc.getPage(n);
          const vp = page.getViewport({ scale: 2.5 });
          const canvas = document.createElement('canvas');
          canvas.width = vp.width;
          canvas.height = vp.height;
          await page.render({ canvasContext: canvas.getContext('2d'), viewport: vp }).promise;
          parts.push(await window.coinDiaryOcrCanvas(canvas));
          canvas.width = 0;
          canvas.height = 0;
        }
        scanned = parts.join('\n');
      }
      await doc.destroy();
      const result = readStatement(pages);
      // The plain text too, line by line: a PDF that is not a statement
      // (a PDF receipt) is read from it like a scanned receipt.
      result.text = scanned || pages
        .map((p) => lines(p).map((l) => glue(l.items)).join('\n'))
        .join('\n');
      return JSON.stringify(result);
    } catch (e) {
      return JSON.stringify({ error: String((e && e.message) || e) });
    }
  };

  // A PDF chosen through "Scan receipt" (web/ocr.js) is handed over here.
  window.coinDiaryUsePdf = function (file) { picked = file; };

  // Forget the file once the app has the rows.
  window.coinDiaryForgetPdf = function () { picked = null; };
})(typeof window !== 'undefined' ? window : globalThis);

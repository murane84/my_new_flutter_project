// File downloads and printable reports for Coin Diary. Everything is made
// in this browser; nothing is sent anywhere.
(function () {
  // Saves text as a file in the browser's downloads.
  window.coinDiaryDownload = function (name, text, mime) {
    const blob = new Blob([text], { type: mime || 'text/plain' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = name;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 2000);
  };

  // Lets the user pick a text file (a backup) and resolves its text, or ''.
  window.coinDiaryPickText = function (accept) {
    return new Promise((resolve) => {
      const input = document.createElement('input');
      input.type = 'file';
      input.accept = accept || '.json,application/json';
      let done = false;
      const finish = (v) => { if (!done) { done = true; resolve(v); } };
      input.addEventListener('change', async () => {
        const f = input.files && input.files[0];
        finish(f ? await f.text() : '');
      });
      input.addEventListener('cancel', () => finish(''));
      input.click();
    });
  };

  // Opens a report in a new tab and shows the print dialog
  // (choose "Save as PDF" to keep it as a file).
  window.coinDiaryPrintHtml = function (html) {
    const w = window.open('', '_blank');
    if (!w) return 'blocked';
    w.document.open();
    w.document.write(html);
    w.document.close();
    w.focus();
    setTimeout(() => { try { w.print(); } catch (e) {} }, 600);
    return 'ok';
  };
})();

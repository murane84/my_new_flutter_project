// Receipt reading for Coin Diary, done entirely in this browser.
// The picked image is enlarged and turned grey (which reads better), passed
// to Tesseract.js, and then dropped. Only the recognised text and a SHA-256
// fingerprint of the file go back to the app; the image is never uploaded
// or stored. Tesseract and its English model are downloaded on first use.
(function () {
  // The images still to read, in the order they were chosen.
  let picked = [];
  let workerPromise = null;

  function loadScript(src) {
    return new Promise((resolve, reject) => {
      const s = document.createElement('script');
      s.src = src;
      s.onload = resolve;
      s.onerror = () => reject(new Error('Could not load ' + src));
      document.head.appendChild(s);
    });
  }

  function getWorker() {
    if (!workerPromise) {
      workerPromise = (async () => {
        if (!window.Tesseract) {
          await loadScript('https://cdn.jsdelivr.net/npm/tesseract.js@5/dist/tesseract.min.js');
        }
        return window.Tesseract.createWorker('eng');
      })();
      workerPromise.catch(() => { workerPromise = null; });
    }
    return workerPromise;
  }

  // Resolves the number of images chosen ('3'), or '' when cancelled.
  // Several receipts can be chosen at once.
  // [only]: 'images' (Gallery), 'pdf' (Document), or anything (both).
  window.coinDiaryPickImage = function (only) {
    return new Promise((resolve) => {
      const input = document.createElement('input');
      input.type = 'file';
      // Photos and screenshots of receipts, PDF receipts and statements.
      input.accept = only === 'images' ? 'image/*'
        : only === 'pdf' ? 'application/pdf,.pdf'
        : 'image/*,application/pdf,.pdf';
      input.multiple = true;
      let done = false;
      const finish = (v) => { if (!done) { done = true; resolve(v); } };
      input.addEventListener('change', () => {
        picked = input.files ? Array.from(input.files) : [];
        finish(picked.length ? String(picked.length) : '');
      });
      input.addEventListener('cancel', () => finish(''));
      input.click();
    });
  };

  // The camera, for a paper receipt (phones; a computer's browser shows its
  // file chooser instead). Resolves '1' when a photo was taken, '' if not.
  window.coinDiaryTakePhoto = function () {
    return new Promise((resolve) => {
      const input = document.createElement('input');
      input.type = 'file';
      input.accept = 'image/*';
      input.setAttribute('capture', 'environment');
      let done = false;
      const finish = (v) => { if (!done) { done = true; resolve(v); } };
      input.addEventListener('change', () => {
        picked = input.files && input.files[0] ? [input.files[0]] : [];
        finish(picked.length ? '1' : '');
      });
      input.addEventListener('cancel', () => finish(''));
      input.click();
    });
  };

  // A photo taken by the app hosting Coin Diary (Aluta's own camera):
  // it becomes the chosen image, read next by coinDiaryReadPicked.
  window.coinDiaryUsePhoto = function (bytes, name) {
    picked = [new File([bytes], name || 'receipt.jpg', { type: 'image/jpeg' })];
  };

  async function prepare(file) {
    const bmp = await createImageBitmap(file);
    const scale = bmp.width < 1400 ? 2 : 1;
    const canvas = document.createElement('canvas');
    canvas.width = bmp.width * scale;
    canvas.height = bmp.height * scale;
    const ctx = canvas.getContext('2d');
    ctx.filter = 'grayscale(1) contrast(1.15)';
    ctx.drawImage(bmp, 0, 0, canvas.width, canvas.height);
    if (bmp.close) bmp.close();
    return canvas;
  }

  // A scanned PDF page drawn by web/statement.js: its text.
  window.coinDiaryOcrCanvas = async function (canvas) {
    const worker = await getWorker();
    const { data } = await worker.recognize(canvas);
    return data.text || '';
  };

  // Resolves JSON {text, hash} for the next chosen image, or '' when
  // none are left.
  window.coinDiaryReadPicked = async function () {
    const file = picked.shift();
    if (!file) return '';
    const digest = await crypto.subtle.digest('SHA-256', await file.arrayBuffer());
    const hash = Array.from(new Uint8Array(digest))
      .map((b) => b.toString(16).padStart(2, '0')).join('');
    // A PDF is not photographed text: hand it to the PDF reader
    // (web/statement.js), which reads its text layer exactly.
    if (file.type === 'application/pdf' || /\.pdf$/i.test(file.name)) {
      if (window.coinDiaryUsePdf) window.coinDiaryUsePdf(file);
      return JSON.stringify({ pdf: true, text: '', hash, name: file.name });
    }
    const canvas = await prepare(file);
    const worker = await getWorker();
    const { data } = await worker.recognize(canvas);
    canvas.width = 0;
    canvas.height = 0;
    return JSON.stringify({ text: data.text, hash });
  };
})();

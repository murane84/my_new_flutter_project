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

  // Speech to text for the quick entry ("chai elfu mbili"): the browser's
  // own recognition (Chrome, Edge, Safari). No audio is kept.
  window.coinDiaryCanDictate = function () {
    return !!(window.SpeechRecognition || window.webkitSpeechRecognition);
  };
  window.coinDiaryDictate = function (lang) {
    return new Promise((resolve) => {
      const R = window.SpeechRecognition || window.webkitSpeechRecognition;
      if (!R) { resolve(''); return; }
      const r = new R();
      r.lang = lang || 'en-US';
      r.continuous = false;
      r.interimResults = false;
      r.maxAlternatives = 1;
      let heard = '';
      let done = false;
      const finish = () => { if (!done) { done = true; resolve(heard); } };
      r.onresult = (e) => {
        const res = e.results;
        if (res && res.length) heard = (res[res.length - 1][0] || {}).transcript || '';
      };
      r.onend = finish;
      r.onerror = (e) => {
        // The microphone refused: a mark the app turns into "allow it".
        const why = (e && e.error) || '';
        if (why === 'not-allowed' || why === 'service-not-allowed' || why === 'audio-capture') {
          heard = '\u0000unavailable';
        }
        finish();
      };
      // Never wait forever.
      setTimeout(() => { try { r.stop(); } catch (_) {} finish(); }, 15000);
      try { r.start(); } catch (_) { finish(); }
    });
  };

  // A phone or tablet: its browser opens the camera app itself.
  function isPhone() {
    return /Android|iPhone|iPad|iPod|Mobile/i.test(navigator.userAgent) ||
      (navigator.maxTouchPoints > 1 && /Macintosh/.test(navigator.userAgent));
  }

  // Whether a camera can be offered here: phones always; computers when the
  // browser can show the webcam (secure page, camera API present).
  window.coinDiaryHasCamera = function () {
    return isPhone() || !!(window.isSecureContext && navigator.mediaDevices &&
      navigator.mediaDevices.getUserMedia);
  };

  // A computer's webcam: a live view over the page with Take photo /
  // Cancel. The photo becomes the chosen image (read like a picked one).
  function webcam() {
    return new Promise(async (resolve) => {
      let stream;
      try {
        stream = await navigator.mediaDevices.getUserMedia({
          video: { facingMode: 'environment', width: { ideal: 1920 }, height: { ideal: 1080 } },
          audio: false,
        });
      } catch (e) {
        resolve('');
        return;
      }
      const accent = getComputedStyle(document.documentElement)
        .getPropertyValue('--cd-accent').trim() || '#0F766E';
      const back = document.createElement('div');
      back.style.cssText = 'position:fixed;inset:0;z-index:99999;background:rgba(0,0,0,.72);' +
        'display:flex;align-items:center;justify-content:center;padding:16px;' +
        'font-family:system-ui,Segoe UI,Roboto,sans-serif';
      const card = document.createElement('div');
      card.style.cssText = 'background:#111;border-radius:22px;overflow:hidden;width:min(760px,100%);' +
        'box-shadow:0 18px 48px rgba(0,0,0,.5);display:flex;flex-direction:column';
      const video = document.createElement('video');
      video.autoplay = true; video.playsInline = true; video.muted = true;
      video.srcObject = stream;
      video.style.cssText = 'width:100%;max-height:70vh;background:#000;object-fit:contain';
      const bar = document.createElement('div');
      bar.style.cssText = 'display:flex;gap:10px;justify-content:space-between;align-items:center;padding:12px 14px';
      const hint = document.createElement('div');
      hint.textContent = 'Hold the receipt flat and close';
      hint.style.cssText = 'color:#ddd;font-size:14px';
      const btns = document.createElement('div');
      btns.style.cssText = 'display:flex;gap:8px';
      const btn = (label, primary) => {
        const b = document.createElement('button');
        b.textContent = label;
        b.style.cssText = 'border:0;border-radius:999px;padding:10px 18px;font-size:15px;font-weight:700;cursor:pointer;' +
          (primary ? 'background:' + accent + ';color:#fff' : 'background:#2a2a2a;color:#eee');
        return b;
      };
      const cancel = btn('Cancel', false);
      const take = btn('Take photo', true);
      btns.append(cancel, take);
      bar.append(hint, btns);
      card.append(video, bar);
      back.append(card);
      document.body.append(back);
      let done = false;
      const close = (v) => {
        if (done) return;
        done = true;
        stream.getTracks().forEach((t) => t.stop());
        back.remove();
        document.removeEventListener('keydown', onKey, true);
        resolve(v);
      };
      const onKey = (e) => {
        if (e.key === 'Escape') { e.preventDefault(); close(''); }
        if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); take.click(); }
      };
      document.addEventListener('keydown', onKey, true);
      cancel.onclick = () => close('');
      back.onclick = (e) => { if (e.target === back) close(''); };
      take.onclick = () => {
        const w = video.videoWidth, h = video.videoHeight;
        if (!w || !h) return;
        const c = document.createElement('canvas');
        c.width = w; c.height = h;
        c.getContext('2d').drawImage(video, 0, 0, w, h);
        c.toBlob((blob) => {
          if (!blob) { close(''); return; }
          picked = [new File([blob], 'receipt.jpg', { type: 'image/jpeg' })];
          close('1');
        }, 'image/jpeg', 0.92);
      };
    });
  }

  // The camera, for a paper receipt: the phone's camera app, or the
  // computer's webcam in a live view. Resolves '1' when a photo was taken.
  window.coinDiaryTakePhoto = function () {
    if (!isPhone() && window.coinDiaryHasCamera()) return webcam();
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

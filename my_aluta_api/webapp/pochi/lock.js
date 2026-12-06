// App lock helpers for Coin Diary.
//
// "Unlock with this device" uses WebAuthn with the phone's or computer's own
// screen lock (fingerprint, face, Windows Hello or the device PIN). Coin
// Diary only checks that the device confirmed the user; nothing leaves the
// device and no server is involved. The PIN backup is stored as a salted
// SHA-256 hash, never as the PIN itself.
(function () {
  function rand(n) { return crypto.getRandomValues(new Uint8Array(n)); }
  function toB64(buf) {
    return btoa(String.fromCharCode.apply(null, new Uint8Array(buf)))
      .replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }
  function fromB64(s) {
    s = s.replace(/-/g, '+').replace(/_/g, '/');
    while (s.length % 4) s += '=';
    return Uint8Array.from(atob(s), function (c) { return c.charCodeAt(0); });
  }

  // 'yes' when this device has a built-in unlock (fingerprint/face/PIN).
  window.coinDiaryBioAvailable = async function () {
    try {
      if (!window.PublicKeyCredential || !window.isSecureContext) return 'no';
      const ok = await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
      return ok ? 'yes' : 'no';
    } catch (e) { return 'no'; }
  };

  // Creates a device credential. Resolves its id, or 'error:<reason>'.
  window.coinDiaryBioRegister = async function (name) {
    try {
      const cred = await navigator.credentials.create({ publicKey: {
        challenge: rand(32),
        rp: { name: 'Coin Diary', id: location.hostname },
        user: { id: rand(16), name: name || 'Coin Diary', displayName: name || 'Coin Diary' },
        pubKeyCredParams: [{ type: 'public-key', alg: -7 }, { type: 'public-key', alg: -257 }],
        authenticatorSelection: {
          authenticatorAttachment: 'platform',
          userVerification: 'required',
          residentKey: 'discouraged',
        },
        attestation: 'none',
        timeout: 60000,
      }});
      return cred ? toB64(cred.rawId) : 'error:cancelled';
    } catch (e) { return 'error:' + (e && e.name ? e.name : 'failed'); }
  };

  // Asks the device to confirm the user. Resolves 'ok' or 'error:<reason>'.
  window.coinDiaryBioVerify = async function (id) {
    try {
      const a = await navigator.credentials.get({ publicKey: {
        challenge: rand(32),
        rpId: location.hostname,
        allowCredentials: [{ type: 'public-key', id: fromB64(id), transports: ['internal'] }],
        userVerification: 'required',
        timeout: 60000,
      }});
      if (!a) return 'error:cancelled';
      // Byte 32 of authenticatorData holds the flags; bit 2 = user verified.
      const flags = new Uint8Array(a.response.authenticatorData)[32];
      return (flags & 0x04) ? 'ok' : 'error:not-verified';
    } catch (e) { return 'error:' + (e && e.name ? e.name : 'failed'); }
  };

  window.coinDiarySha256 = async function (text) {
    const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
    return Array.from(new Uint8Array(d)).map(function (b) {
      return b.toString(16).padStart(2, '0');
    }).join('');
  };

  window.coinDiaryRandomHex = function (n) {
    return Array.from(rand(n)).map(function (b) { return b.toString(16).padStart(2, '0'); }).join('');
  };
})();

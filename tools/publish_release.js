// Sends one built file to the server in small pieces, for a weak line: after
// any break it goes on from where it stopped - even if you close the window
// and run release.bat publish again (or the PC restarts).
//
//   node tools/publish_release.js <platform> <file> <version> <build> <channel> [min_build]
//
// Reads RELEASE_NOTES.txt / RELEASE_NAME.txt / RELEASE_STORY.txt beside
// pubspec.yaml, the key from ALUTA_RELEASE_KEY and the address from URL.
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const [platform, file, version, build, channel, minBuild] = process.argv.slice(2);
const base = new URL(process.env.URL || 'https://aluta.ozilane.com');
const key = process.env.ALUTA_RELEASE_KEY || '';
const root = path.join(__dirname, '..');
const http = base.protocol === 'http:' ? require('http') : require('https');

const PIECE = 1024 * 1024; // small enough for a slow line, one a time
const GIVE_UP_MS = 30 * 60 * 1000; // no progress at all for this long
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const mb = (n) => (n / 1048576).toFixed(1);
const words = (n) => {
  try {
    return fs.readFileSync(path.join(root, n), 'utf8').replace(/^\uFEFF/, '').trim();
  } catch (_) {
    return '';
  }
};

function ask(method, url, body, type) {
  return new Promise((ok, no) => {
    const headers = { 'X-Release-Key': key, 'Content-Length': body ? body.length : 0 };
    if (type) headers['Content-Type'] = type;
    const req = http.request(new URL(url, base), { method, headers }, (res) => {
      const parts = [];
      res.on('data', (d) => parts.push(d));
      res.on('error', no);
      res.on('end', () => {
        const text = Buffer.concat(parts).toString('utf8');
        let json = null;
        try { json = JSON.parse(text); } catch (_) {}
        ok({ status: res.statusCode, json, text });
      });
    });
    req.setTimeout(120000, () => req.destroy(new Error('no answer for 2 minutes')));
    req.on('error', no);
    req.end(body || undefined);
  });
}

// Something trying again can't mend.
class Stop extends Error {}

function check(r) {
  if (r.status === 200 && r.json) return r.json;
  const why = (r.json && r.json.detail) || `answer ${r.status}`;
  if (r.status === 200 || r.status === 404 || r.status === 405) {
    throw new Stop('The live server is too old for this: deploy it first\n' +
      '    (git push origin HEAD:main), wait until it is Active, then try again.');
  }
  if (r.status >= 500 || r.status === 408) throw new Error(String(why));
  throw new Stop(typeof why === 'string' ? why : JSON.stringify(why));
}

async function main() {
  if (!key) throw new Stop('ALUTA_RELEASE_KEY is not set in this window.');
  if (channel !== 'beta' && channel !== 'public') throw new Stop(`Unknown channel "${channel}"`);
  const size = fs.statSync(file).size;
  const h = crypto.createHash('sha256');
  for await (const d of fs.createReadStream(file)) h.update(d);
  const sha = h.digest('hex');
  const fd = fs.openSync(file, 'r');
  const at = `/admin/release/part?sha=${sha}`;
  const finish = Buffer.from(JSON.stringify({
    sha, platform, version, build: Number(build), channel,
    min_build: minBuild ? Number(minBuild) : null,
    notes: words('RELEASE_NOTES.txt'), name: words('RELEASE_NAME.txt'),
    story: words('RELEASE_STORY.txt'),
  }));

  let have = -1, moved = Date.now(), pause = 1000, began = 0, from = 0, damaged = 0;
  const show = (note) => {
    const secs = (Date.now() - began) / 1000;
    const rate = secs > 0 ? (have - from) / secs : 0;
    const left = rate > 0 ? Math.ceil((size - have) / rate / 60) : 0;
    const line = `   ${mb(have)} of ${mb(size)} MB (${Math.floor((have / size) * 100)}%)` +
      (rate > 0 && have < size ? ` - ${(rate / 1024).toFixed(0)} KB/s, about ${left} min left` : '') + (note || '');
    if (process.stdout.isTTY) process.stdout.write('\r' + line.padEnd(78));
    else if (note || have === size) console.log(line);
  };
  for (;;) {
    try {
      if (have < 0) {
        have = check(await ask('GET', at)).have;
        if (!began && have > 0 && have < size) console.log(`   going on from ${mb(have)} MB`);
        began = Date.now();
        from = have;
      }
      if (have < size) {
        const piece = Buffer.alloc(Math.min(PIECE, size - have));
        fs.readSync(fd, piece, 0, piece.length, have);
        const now = check(await ask('POST', `${at}&at=${have}`, piece, 'application/octet-stream')).have;
        if (now > have) { moved = Date.now(); pause = 1000; }
        have = now;
        show();
        continue;
      }
      const r = await ask('POST', '/admin/release/finish', finish, 'application/json');
      // (400 'Nothing was sent': the server restarted in the middle of this.)
      const lost = r.status === 422 || (r.status === 400 && r.json && r.json.detail === 'Nothing was sent');
      if (lost && damaged++ < 2) { console.log('\n   arrived damaged - sending it again'); have = -1; continue; }
      const m = check(r);
      if (process.stdout.isTTY) console.log();
      console.log(`   published ${m.version} (build ${m.build}) for ${platform}, ${m.channel}`);
      return;
    } catch (e) {
      if (e instanceof Stop) throw e;
      if (Date.now() - moved > GIVE_UP_MS) {
        throw new Stop(`Nothing got through for 30 minutes (${e.message}).\n    What was sent is kept: run it again and it goes on from there.`);
      }
      if (have >= 0) show(' - line broke, trying again');
      else console.log(`   can't reach the server (${e.message}) - trying again`);
      await wait(pause);
      pause = Math.min(pause * 2, 30000);
      if (have < size) have = -1; // ask how much really arrived
    }
  }
}

main().catch((e) => {
  console.error(`\n*** ${e.message}`);
  process.exit(1);
});

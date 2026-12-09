#!/usr/bin/env bash
set -euo pipefail
DIR="${DIR:-/opt/netmon}"
WEBHOOK="${DISCORD_WEBHOOK_URL:-}"
INTERVAL="${REPORT_INTERVAL_MS:-10000}"

mkdir -p "$DIR/data"
cat > "$DIR/monitor.js" <<'JS'
#!/usr/bin/env node
// netmon — ping N hosts on interval, live-update one Discord embed (PATCH by persisted message id).
// ponytail: JSON ring buffer instead of SQLite; swap when you need >1M samples or queries.
const { execFile } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const CFG = {
  targets: [ // ganti host ke IP yang merespons ping (resolver/gateway ISP kamu)
    { name: 'Biznet',      host: '202.155.0.10' },
    { name: 'Telkomsel',   host: '202.134.1.10' },
    { name: 'Indosat',     host: '202.152.0.10' },
    { name: 'XL',          host: '112.215.36.5' },
    { name: 'First Media', host: '202.93.32.10' },
    { name: 'MyRepublic',  host: '103.58.148.10' },
  ],
  intervalMs: Number(process.env.REPORT_INTERVAL_MS || 60_000), // 10000 for 10s live; 60000 default (sane for ping)
  keep: 1440,
  stableMs: 150,
  dataFile: path.join(__dirname, 'data', 'samples.json'),
  stateFile: path.join(__dirname, 'data', 'webhook-state.json'),
};

const ping = (host) => new Promise((res) => {
  execFile('ping', ['-c', '1', '-W', '2', host], { timeout: 4000 }, (_e, out) => {
    const m = /time=([\d.]+) ms/.exec(out || '');
    res(m ? +m[1] : null);
  });
});

const loadJson = (f, d) => { try { return JSON.parse(fs.readFileSync(f, 'utf8')); } catch { return d; } };
const saveJson = (f, d) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, JSON.stringify(d)); };

function stats(arr) {
  const n = arr.length;
  const ok = arr.filter((s) => s.ms != null).map((s) => s.ms);
  return {
    avg: ok.length ? Math.round(ok.reduce((a, b) => a + b, 0) / ok.length) : null,
    peak: ok.length ? Math.round(Math.max(...ok)) : null,
    loss: n ? +(((n - ok.length) / n) * 100).toFixed(2) : 0,
    stable: n ? Math.round((arr.filter((s) => s.ms != null && s.ms <= CFG.stableMs).length / n) * 100) : 0,
  };
}

const dot = (s) => (s >= 99 ? '🟢' : s >= 95 ? '🟡' : '🔴');

function downsample(series, buckets) {
  if (series.length <= buckets) return series.map((s) => [s.t, s.ms]);
  const size = Math.ceil(series.length / buckets);
  const out = [];
  for (let i = 0; i < series.length; i += size) {
    const chunk = series.slice(i, i + size);
    const ok = chunk.filter((s) => s.ms != null);
    out.push([chunk[0].t, ok.length ? Math.max(...ok.map((s) => s.ms)) : null]);
  }
  return out;
}

function chartUrl(data) {
  const all = Object.values(data).flatMap((s) => s.map((x) => x.t));
  const t0 = all.length ? Math.min(...all) : Math.floor(Date.now() / 1000);
  const colors = ['#4da3ff', '#e0533d', '#f2c744', '#54d17a', '#b06ef2', '#00c2c7'];
  const datasets = CFG.targets.map((tr, i) => ({
    label: tr.name,
    data: downsample(data[tr.name] || [], 144).map(([t, ms]) => ({ x: +((t - t0) / 60000).toFixed(0), y: ms })),
    borderColor: colors[i % colors.length], pointRadius: 0, borderWidth: 2, spanGaps: false,
  }));
  const cfg = { type: 'line', data: { datasets }, options: {
    scales: { x: { type: 'linear', title: { display: true, text: 'menit sejak awal' } }, y: { title: { display: true, text: 'ms' }, beginAtZero: true } },
    plugins: { legend: { position: 'bottom' } },
  } };
  return 'https://quickchart.io/chart?w=900&h=340&backgroundColor=white&c=' + encodeURIComponent(JSON.stringify(cfg));
}

function buildReport(data) {
  const rows = CFG.targets.map((tr) => {
    const s = stats(data[tr.name] || []);
    const lat = s.avg == null ? '—' : `${s.avg}ms / ${s.peak}ms`;
    return `${dot(s.stable)} **${tr.name}** · ${lat} · ${s.loss}% loss · ${s.stable}% stable`;
  });
  const d = new Date().toLocaleString('id-ID', { dateStyle: 'short', timeStyle: 'medium' });
  return { embeds: [{ title: 'Ringkasan Jaringan', description: rows.join('\n'), color: 0x2b2d31,
    image: { url: chartUrl(data) }, footer: { text: `update ${d} · stable=reply<${CFG.stableMs}ms · 🟢≥99% 🟡≥95% 🔴<95%` } }] };
}

async function upsertReport(payload) {
  const url = process.env.DISCORD_WEBHOOK_URL;
  if (!url) { console.log('[netmon] no DISCORD_WEBHOOK_URL'); return; }
  const state = loadJson(CFG.stateFile, {});
  const send = async (method, u) => {
    const r = await fetch(u, { method, headers: { 'content-type': 'application/json' }, body: JSON.stringify(payload) });
    const text = await r.text();
    let body = null; try { body = JSON.parse(text); } catch {}
    return { status: r.status, body };
  };
  if (state.messageId) {
    const r = await send('PATCH', `${url}/messages/${state.messageId}`);
    if (r.status === 200) return console.log('[netmon] patched', state.messageId);
    if (r.status === 404) { console.log('[netmon] message missing, recreate'); delete state.messageId; saveJson(CFG.stateFile, state); }
    else return console.log('[netmon] patch failed', r.status);
  }
  const r = await send('POST', `${url}?wait=true`);
  if (r.status === 200 && r.body && r.body.id) { state.messageId = r.body.id; saveJson(CFG.stateFile, state); console.log('[netmon] created', state.messageId); }
  else console.log('[netmon] create failed', r.status);
}

async function sample() {
  const data = loadJson(CFG.dataFile, {});
  const now = Math.floor(Date.now() / 1000);
  await Promise.all(CFG.targets.map(async (tr) => {
    const ms = await ping(tr.host);
    const arr = (data[tr.name] ||= []);
    arr.push({ t: now, ms });
    while (arr.length > CFG.keep) arr.shift();
  }));
  saveJson(CFG.dataFile, data);
  console.log('[netmon] sampled', new Date().toISOString(), CFG.targets.map((t) => `${t.name}=${(data[t.name].at(-1) || {}).ms}`).join(' '));
  return data;
}

(async () => {
  if (process.argv.includes('--report')) return console.log(JSON.stringify(buildReport(loadJson(CFG.dataFile, {})), null, 2));
  const once = async () => { const data = await sample(); await upsertReport(buildReport(data)); };
  await once();
  if (!process.argv.includes('--loop')) return process.exit(0);
  let busy = false;
  setInterval(async () => {
    if (busy) return; busy = true;
    try { await once(); } catch (e) { console.error('[netmon] tick failed', e.message); }
    busy = false;
  }, CFG.intervalMs);
})();
JS

cd "$DIR"
if ! command -v node >/dev/null; then
  echo "node belum ada. install: curl -fsSL https://deb.nodesource.com/setup_20.x | bash - && apt-get install -y nodejs"
  exit 1
fi
command -v pm2 >/dev/null || npm i -g pm2

if [ -z "$WEBHOOK" ]; then
  read -r -p "DISCORD_WEBHOOK_URL: " WEBHOOK
fi
[ -n "$WEBHOOK" ] || { echo "webhook kosong"; exit 1; }

echo "EDIT target dulu: nano $DIR/monitor.js  (CFG.targets[].host = IP yang bisa diping dari VPS ini)"
read -r -p "Lanjut start? [y/N]: " ok
[ "${ok:-}" = "y" ] || { echo "batal. edit dulu lalu jalankan ulang."; exit 0; }

DISCORD_WEBHOOK_URL="$WEBHOOK" REPORT_INTERVAL_MS="$INTERVAL" pm2 start monitor.js --name netmon --interpreter node -- --loop --update-env 2>/dev/null \
  || DISCORD_WEBHOOK_URL="$WEBHOOK" REPORT_INTERVAL_MS="$INTERVAL" pm2 restart netmon --update-env -- --loop \
  || DISCORD_WEBHOOK_URL="$WEBHOOK" REPORT_INTERVAL_MS="$INTERVAL" pm2 start monitor.js --name netmon --interpreter node -- --loop
pm2 save || true
echo "OK. cek: pm2 logs netmon --lines 20"
echo "state: $DIR/data/webhook-state.json"

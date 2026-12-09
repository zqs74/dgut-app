// 一莞通 App 自建更新源的本机分发服务。
//
// 三件事，照隔壁 UTask 与手机端 DSH 的同一套口径：
//   1. 物料不另存一份：APK 读项目根 release/，更新说明读 CHANGELOG.md，版本读 pubspec.yaml，
//      改了这三处不用再手动同步任何清单文件 —— manifest 是每次请求现算的。
//   2. manifest.json 是「同名文件反复覆盖」，任何中间缓存都会让手机看到上一版，
//      所以 JSON 一律 no-store；APK 文件名带版本号，事实不变，给长缓存 + Range。
//   3. 下载地址必须给公网域名：手机换到蜂窝网就连不上 127.0.0.1，
//      所以清单里的 apk 字段用 PUBLIC_BASE 拼死，不信请求头里的 Host。

import { createReadStream, existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { createServer } from 'node:http';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = process.env.UF_ROOT || resolve(HERE, '..');
const APK_DIR = process.env.UF_APK_DIR || join(ROOT, 'release');
const PORT = Number(process.env.UF_PORT || 8791);
const HOST = process.env.UF_HOST || '127.0.0.1';
const PUBLIC_BASE = (process.env.UF_PUBLIC_BASE || 'https://dgutwater.yaokan.bond').replace(/\/+$/, '');

const APK_NAME = /^dgut-app-(\d+\.\d+\.\d+)\.apk$/;

function log(...a) {
  console.log(new Date().toISOString().slice(0, 19).replace('T', ' '), ...a);
}

function cmpVersion(a, b) {
  const pa = String(a).split('.').map((n) => parseInt(n, 10) || 0);
  const pb = String(b).split('.').map((n) => parseInt(n, 10) || 0);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const d = (pa[i] || 0) - (pb[i] || 0);
    if (d) return d;
  }
  return 0;
}

// pubspec.yaml 的 `version: 0.25.0+2061` 是唯一真源：versionName 与 versionCode 都在这一行里。
function readPubspec() {
  try {
    const text = readFileSync(join(ROOT, 'pubspec.yaml'), 'utf8');
    const m = text.match(/^version:\s*([0-9]+\.[0-9]+\.[0-9]+)(?:\+(\d+))?\s*$/m);
    if (!m) return null;
    return { version: m[1], versionCode: m[2] ? parseInt(m[2], 10) : 0 };
  } catch {
    return null;
  }
}

function readChangelog() {
  try {
    return readFileSync(join(ROOT, 'CHANGELOG.md'), 'utf8');
  } catch {
    return '';
  }
}

// 该版本号对应的那一段说明：从 `## v0.25.0` 到下一个 `## ` 之前。
function notesFor(version) {
  const out = [];
  let on = false;
  for (const line of readChangelog().split('\n')) {
    if (/^## /.test(line)) {
      if (on) break;
      on = line.slice(3).trim().startsWith(version) || line.slice(3).trim().startsWith('v' + version);
      continue;
    }
    if (on) out.push(line);
  }
  return out.join('\n').trim();
}

let cache = { at: 0, info: null };

// 取 release/ 里版本最高的那个 apk，并现算 sha256（5 秒缓存，避免每请求读 26 MB）。
function latestApk() {
  if (Date.now() - cache.at < 5000) return cache.info;

  let files = [];
  try {
    files = readdirSync(APK_DIR).filter((f) => APK_NAME.test(f));
  } catch {}

  let best = null;
  for (const f of files) {
    const ver = f.match(APK_NAME)[1];
    if (!best || cmpVersion(ver, best.version) > 0) best = { version: ver, file: join(APK_DIR, f) };
  }
  if (!best) {
    cache = { at: Date.now(), info: null };
    return null;
  }

  const st = statSync(best.file);
  const sha256 = createHash('sha256').update(readFileSync(best.file)).digest('hex');
  const pub = readPubspec();
  const info = {
    version: best.version,
    // manifest 里两个都带上：versionCode 给以后按整数比对的客户端用，
    // version 给现在这个按语义版本比对的 Flutter 客户端用。
    versionCode: pub && pub.version === best.version ? pub.versionCode : versionCodeOf(best.version),
    apk: `${PUBLIC_BASE}/update/app.apk`,
    sha256,
    size: st.size,
    publishedAt: Math.round(st.mtimeMs),
    notes: notesFor(best.version),
    path: best.file,
  };
  cache = { at: Date.now(), info };
  return info;
}

function versionCodeOf(ver) {
  const p = String(ver).split('.').map((n) => parseInt(n, 10) || 0);
  return (p[0] || 0) * 10000 + (p[1] || 0) * 100 + (p[2] || 0);
}

function json(res, code, body) {
  const buf = Buffer.from(JSON.stringify(body), 'utf8');
  res.writeHead(code, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': buf.length,
    'Cache-Control': 'no-store, no-cache, must-revalidate',
    'Access-Control-Allow-Origin': '*',
  });
  res.end(buf);
}

function text(res, code, body) {
  const buf = Buffer.from(body, 'utf8');
  res.writeHead(code, {
    'Content-Type': 'text/markdown; charset=utf-8',
    'Content-Length': buf.length,
    'Cache-Control': 'no-store, no-cache, must-revalidate',
  });
  res.end(buf);
}

// APK：支持 Range，手机下载中断可以续；文件名带版本号，内容不变，给一年缓存。
function sendApk(req, res, apk) {
  const size = apk.size;
  const range = req.headers.range;
  const base = {
    'Content-Type': 'application/vnd.android.package-archive',
    'Accept-Ranges': 'bytes',
    'Cache-Control': 'public, max-age=31536000, immutable',
    'Content-Disposition': `attachment; filename="dgut-app-${apk.version}.apk"`,
  };

  if (range) {
    const m = /^bytes=(\d*)-(\d*)$/.exec(range.trim());
    if (!m) {
      res.writeHead(416, { ...base, 'Content-Range': `bytes */${size}` }).end();
      return;
    }
    const start = m[1] ? parseInt(m[1], 10) : 0;
    const end = m[2] ? Math.min(parseInt(m[2], 10), size - 1) : size - 1;
    if (start > end || start >= size) {
      res.writeHead(416, { ...base, 'Content-Range': `bytes */${size}` }).end();
      return;
    }
    res.writeHead(206, {
      ...base,
      'Content-Range': `bytes ${start}-${end}/${size}`,
      'Content-Length': end - start + 1,
    });
    createReadStream(apk.path, { start, end }).pipe(res);
    return;
  }

  res.writeHead(200, { ...base, 'Content-Length': size });
  createReadStream(apk.path).pipe(res);
}

const server = createServer((req, res) => {
  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
  const p = url.pathname;

  if (p === '/healthz') {
    const apk = latestApk();
    return json(res, 200, { ok: true, version: apk?.version ?? null, root: ROOT, apkDir: APK_DIR });
  }

  if (p === '/update/manifest.json') {
    const apk = latestApk();
    if (!apk) return json(res, 404, { error: 'no apk published', apkDir: APK_DIR });
    log('manifest', apk.version, apk.size, 'B');
    return json(res, 200, {
      version: apk.version,
      versionCode: apk.versionCode,
      apk: `${apk.apk}?v=${apk.version}`,
      sha256: apk.sha256,
      size: apk.size,
      publishedAt: apk.publishedAt,
      notes: apk.notes,
    });
  }

  if (p === '/update/notes') {
    return text(res, 200, readChangelog());
  }

  if (p === '/update/app.apk') {
    const apk = latestApk();
    if (!apk) return json(res, 404, { error: 'no apk published' });
    log('apk', apk.version, req.headers.range || 'full');
    return sendApk(req, res, apk);
  }

  return json(res, 404, { error: 'not found', try: ['/update/manifest.json', '/update/notes', '/update/app.apk', '/healthz'] });
});

server.listen(PORT, HOST, () => {
  const apk = latestApk();
  log(`update-feed 就绪 http://${HOST}:${PORT}  public=${PUBLIC_BASE}`);
  log(`物料目录 ${APK_DIR}  当前 ${apk ? `v${apk.version} ${(apk.size / 1048576).toFixed(1)} MB` : '无 apk'}`);
});

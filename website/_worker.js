// Only serve this app’s release packages and stable version hint.
const packageName = /^\/download\/(PicSee-([0-9]+\.[0-9]+\.[0-9]+)\.dmg)$/;
const assetHosts = new Set(['release-assets.githubusercontent.com', 'objects.githubusercontent.com']);
const unavailable = () => new Response('Download unavailable', {
  status: 502, headers: { 'Cache-Control': 'no-store' },
});

async function download(request, url, tag, filename, ctx) {
  const headers = new Headers({ 'User-Agent': 'PicSee-Downloads' });
  for (const key of ['Range', 'If-Range']) {
    if (request.headers.has(key)) headers.set(key, request.headers.get(key));
  }
  const cacheable = request.method === 'GET' && !headers.has('Range');
  const cache = caches.default;
  if (cacheable) {
    const hit = await cache.match(url.href).catch(() => null);
    if (hit) {
      const cached = new Response(hit.body, hit);
      cached.headers.set('X-Download-Cache', 'HIT');
      return cached;
    }
  }

  const options = { method: request.method, redirect: 'manual', headers };
  const origin = `https://github.com/houleixx/PicSee/releases/download/${tag}/${filename}`;
  const redirect = await fetch(origin, options);
  await redirect.body?.cancel();
  if (redirect.status === 404) return new Response('Not found', { status: 404 });
  if (![301, 302, 303, 307, 308].includes(redirect.status)) return unavailable();
  const location = redirect.headers.get('Location');
  if (!location) return unavailable();
  const target = new URL(location);
  if (target.protocol !== 'https:' || target.port || target.username || target.password ||
      !assetHosts.has(target.hostname)) return unavailable();

  const asset = await fetch(target, options);
  if (asset.status !== 200 && !(asset.status === 206 && headers.has('Range'))) {
    await asset.body?.cancel();
    return unavailable();
  }
  const responseHeaders = new Headers({
    'Content-Type': 'application/octet-stream',
    'Content-Disposition': 'attachment; filename="' + filename + '"',
    'X-Content-Type-Options': 'nosniff',
    'Cache-Control': 'public, max-age=2592000',
  });
  for (const key of ['Content-Length', 'Content-Range', 'Accept-Ranges', 'ETag', 'Last-Modified']) {
    if (asset.headers.has(key)) responseHeaders.set(key, asset.headers.get(key));
  }
  const response = new Response(asset.body, { status: asset.status, headers: responseHeaders });
  if (cacheable && asset.status === 200) {
    ctx.waitUntil(cache.put(url.href, response.clone()).catch(() => {}));
    response.headers.set('X-Download-Cache', 'MISS');
  }
  return response;
}

const picSeeLatest = '/download/PicSee.dmg';

async function latestPicSee(request, url, ctx) {
  const redirect = await fetch('https://github.com/houleixx/PicSee/releases/latest/download/PicSee.dmg', {
    method: request.method, redirect: 'manual', headers: { 'User-Agent': 'PicSee-Downloads' },
    cf: { cacheTtl: 0 },
  });
  await redirect.body?.cancel();
  const match = /^https:\/\/github\.com\/houleixx\/PicSee\/releases\/download\/(v[0-9]+\.[0-9]+\.[0-9]+)\/PicSee\.dmg$/
    .exec(redirect.headers.get('Location'));
  if (redirect.status !== 302 || !match) return unavailable();
  const filename = 'PicSee-' + match[1].slice(1) + '.dmg';
  url.pathname = '/download/' + filename;
  const asset = await download(request, url, match[1], filename, ctx);
  const headers = new Headers(asset.headers);
  headers.set('Cache-Control', 'no-store');
  return new Response(asset.body, { status: asset.status, headers });
}

async function latestVersion(url, ctx) {
  const cache = caches.default;
  const hit = await cache.match(url.href).catch(() => null);
  if (hit) return hit;
  const releases = `https://github.com/houleixx/PicSee/releases`;
  const response = await fetch(releases + '/latest', {
    redirect: 'manual', headers: { 'User-Agent': 'PicSee-Updates' }, cf: { cacheTtl: 0 },
  });
  await response.body?.cancel();
  const location = response.headers.get('Location') || '';
  const prefix = releases + '/tag/';
  const tag = location.slice(prefix.length);
  if (response.status !== 302 || !location.startsWith(prefix) ||
      !/^v(?:0|[1-9]\d{0,9})(?:\.(?:0|[1-9]\d{0,9})){2}$/.test(tag)) {
    return new Response(null, { status: 502, headers: { 'Cache-Control': 'no-store' } });
  }
  const result = Response.json({ tag_name: tag }, {
    headers: { 'Cache-Control': 'public, max-age=300' },
  });
  ctx.waitUntil(cache.put(url.href, result.clone()).catch(() => {}));
  return result;
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.pathname === '/updates/latest') {
      if (request.method !== 'GET') return new Response(null, { status: 405, headers: { Allow: 'GET' } });
      if (url.search) return new Response(null, { status: 404 });
      try {
        return await latestVersion(url, ctx);
      } catch {
        return new Response(null, { status: 502, headers: { 'Cache-Control': 'no-store' } });
      }
    }
    if (!url.pathname.startsWith('/download/')) return env.ASSETS.fetch(request);
    if (!['GET', 'HEAD'].includes(request.method)) {
      return new Response(null, { status: 405, headers: { Allow: 'GET, HEAD' } });
    }
    if (url.search) return new Response('Not found', { status: 404 });
    try {
      if (url.pathname === picSeeLatest) return await latestPicSee(request, url, ctx);
      const pkg = packageName.exec(url.pathname);
      if (!pkg) return new Response('Not found', { status: 404 });
      const [, filename, version] = pkg;
      return await download(request, url, 'v' + version, filename, ctx);
    } catch {
      return unavailable();
    }
  },
};

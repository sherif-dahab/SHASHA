// Shasha Block service worker: per-site element hiding and the "pause on this site" switch.
// Ad requests themselves are blocked by the declarativeNetRequest rule files.

const getPaused = async () => (await chrome.storage.local.get({ paused: [] })).paused;
const matchesSite = (host, list) => list.some((d) => host === d || host.endsWith('.' + d));
const excludes = (list) => list.flatMap((d) => [`*://${d}/*`, `*://*.${d}/*`]);

// Everything that depends on the paused list is rebuilt from it.
async function apply() {
  const paused = await getPaused();

  // 1. let every request through on paused sites
  const old = await chrome.declarativeNetRequest.getDynamicRules();
  await chrome.declarativeNetRequest.updateDynamicRules({
    removeRuleIds: old.map((r) => r.id),
    addRules: paused.map((d, i) => ({
      id: i + 1,
      priority: 100,
      action: { type: 'allowAllRequests' },
      condition: { requestDomains: [d], resourceTypes: ['main_frame', 'sub_frame'] },
    })),
  });

  // 2. page scripts: generic hiding + popup blocker, everywhere except paused sites
  const scripts = [
    { id: 'generic', css: ['generic.css'], matches: ['<all_urls>'], allFrames: true, runAt: 'document_start' },
    { id: 'popups', js: ['popups.js'], matches: ['<all_urls>'], allFrames: true, runAt: 'document_start', world: 'MAIN' },
  ].map((s) => (paused.length ? { ...s, excludeMatches: excludes(paused) } : s));
  const existing = await chrome.scripting.getRegisteredContentScripts();
  if (existing.length) {
    await chrome.scripting.unregisterContentScripts({ ids: existing.map((s) => s.id) });
  }
  await chrome.scripting.registerContentScripts(scripts);
}

chrome.runtime.onInstalled.addListener(apply);
chrome.runtime.onStartup.addListener(apply);
// The popup asks for this after changing the paused list, and reloads the tab once done.
chrome.runtime.onMessage.addListener((msg, _sender, reply) => {
  if (msg === 'apply') {
    apply().then(() => reply(true), () => reply(false));
    return true;
  }
});

// 3. per-site extras: element hiding and page fixes (anti-adblock defusers)
importScripts('scriptlets.js');

const loadJson = (name) => fetch(chrome.runtime.getURL(name)).then((r) => r.json());
// started as soon as the worker wakes, so navigations wait as little as possible
const tables = Promise.all([loadJson('cosmetic.json'), loadJson('scriptlets.json')]);

// "www.news.example.co.uk" -> every key that could name it, including "example.*" style ones
function siteKeys(host) {
  const parts = host.split('.');
  const keys = [];
  for (let i = 0; i < parts.length - 1; i++) {
    keys.push(parts.slice(i).join('.'));
    for (let j = parts.length - 1; j > i; j--) keys.push(parts.slice(i, j).join('.') + '.*');
  }
  return keys;
}

const lookup = (table, keys) => keys.flatMap((k) => table[k] || []);

chrome.webNavigation.onCommitted.addListener(async ({ tabId, frameId, url }) => {
  let host;
  try {
    const u = new URL(url);
    if (!/^https?:$/.test(u.protocol)) return;
    host = u.hostname;
  } catch {
    return;
  }
  const [[cosmetic, scriptlets], paused] = await Promise.all([tables, getPaused()]);
  if (matchesSite(host, paused)) return;
  const keys = siteKeys(host);
  const target = { tabId, frameIds: [frameId] };

  const fixes = lookup(scriptlets, keys);
  if (fixes.length) {
    chrome.scripting
      .executeScript({ target, world: 'MAIN', injectImmediately: true, func: runFixes, args: [fixes] })
      .catch(() => {});
  }
  const selectors = lookup(cosmetic, keys);
  if (selectors.length) {
    const css = selectors.map((sel) => `${sel}{display:none!important}`).join('\n');
    chrome.scripting.insertCSS({ target, css, origin: 'USER' }).catch(() => {});
  }
});

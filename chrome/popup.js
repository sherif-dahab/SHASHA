const $ = (id) => document.getElementById(id);

(async () => {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  let host = '';
  try {
    const u = new URL(tab.url);
    if (/^https?:$/.test(u.protocol)) host = u.hostname.replace(/^www\./, '');
  } catch {}
  if (!host) {
    $('site').textContent = 'الصفحة دي مش موقع.';
    return;
  }
  $('site').textContent = host;

  const { paused } = await chrome.storage.local.get({ paused: [] });
  const isPaused = paused.some((d) => host === d || host.endsWith('.' + d));
  $('state').textContent = isPaused ? '⏸️ المنع مقفول على الموقع ده' : '✅ المنع شغّال على الموقع ده';
  const btn = $('toggle');
  btn.hidden = false;
  btn.textContent = isPaused ? 'شغّل المنع تاني' : 'اقفل المنع على الموقع ده';
  btn.className = isPaused ? '' : 'off';
  btn.onclick = async () => {
    const next = isPaused
      ? paused.filter((d) => !(host === d || host.endsWith('.' + d)))
      : [...paused, host];
    await chrome.storage.local.set({ paused: next });
    await chrome.runtime.sendMessage('apply');
    chrome.tabs.reload(tab.id);
    window.close();
  };
})();

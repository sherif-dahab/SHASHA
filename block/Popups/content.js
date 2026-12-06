// Stops "tap the player -> an ad opens in a new tab" tricks.
// Runs in the page itself, because the page's own window.open is what opens the ads.
(() => {
  const main = function () {
    const site = (host) => host.split('.').slice(-2).join('.');
    const here = site(location.hostname);
    const sameSite = (url) => {
      try {
        const u = new URL(url, location.href);
        return !/^https?:$/.test(u.protocol) || site(u.hostname) === here;
      } catch (e) {
        return true;
      }
    };
    const newTab = (a) => a.target && a.target !== '_self' && a.target !== '_parent' && a.target !== '_top';
    const stopped = (url) => console.info('Shasha Block stopped a popup:', url);

    // 1. window.open to another site
    const realOpen = window.open;
    window.open = function (url, ...rest) {
      if (url && !sameSite(String(url))) {
        stopped(url);
        return null;
      }
      return realOpen.call(this, url, ...rest);
    };

    // 2. scripts that make a link and click it
    const realClick = HTMLAnchorElement.prototype.click;
    HTMLAnchorElement.prototype.click = function () {
      if (newTab(this) && !sameSite(this.href)) return stopped(this.href);
      return realClick.call(this);
    };
    const realDispatch = EventTarget.prototype.dispatchEvent;
    EventTarget.prototype.dispatchEvent = function (ev) {
      if (ev && ev.type === 'click' && this instanceof HTMLAnchorElement &&
          newTab(this) && !sameSite(this.href)) {
        stopped(this.href);
        return false;
      }
      return realDispatch.call(this, ev);
    };

    // 3. invisible links laid over the player
    document.addEventListener('click', (ev) => {
      const a = ev.target instanceof Element && ev.target.closest('a[href]');
      if (!a || !newTab(a) || sameSite(a.href)) return;
      const empty = !a.textContent.trim() && !a.querySelector('img, svg, picture, video, canvas');
      const hidden = parseFloat(getComputedStyle(a).opacity) < 0.1;
      if (empty || hidden) {
        ev.preventDefault();
        ev.stopImmediatePropagation();
        stopped(a.href);
      }
    }, true);
  };

  const script = document.createElement('script');
  script.textContent = '(' + main.toString() + ')();';
  (document.head || document.documentElement).appendChild(script);
  script.remove();
})();

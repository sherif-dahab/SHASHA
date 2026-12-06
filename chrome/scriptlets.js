// uBlock-style page fixes, mostly to defuse "turn off your ad blocker" checks.
// runFixes is serialized by chrome.scripting.executeScript and runs inside the page
// (world: MAIN), so it must not use anything from outside its own body.
// eslint-disable-next-line no-unused-vars
function runFixes(fixes) {
  if (window.__shashaFixes) return;
  window.__shashaFixes = true;

  const matcher = (needle) => {
    if (!needle) return () => true;
    let negate = false;
    if (needle.startsWith('!')) {
      negate = true;
      needle = needle.slice(1);
    }
    let test;
    const re = /^\/(.+)\/([gimsu]*)$/.exec(needle);
    if (re) {
      try {
        const rx = new RegExp(re[1], re[2]);
        test = (s) => rx.test(s);
      } catch {
        test = () => false;
      }
    } else {
      test = (s) => s.includes(needle);
    }
    return (s) => test(String(s)) !== negate;
  };

  const noop = () => {};
  const constant = (raw) => {
    const v = {
      undefined: undefined, false: false, true: true, null: null,
      noopFunc: noop, trueFunc: () => true, falseFunc: () => false,
      throwFunc: () => { throw new Error(); },
      emptyArr: [], '[]': [], emptyObj: {}, '{}': {}, emptyStr: '', "''": '', '': '',
      noopPromiseResolve: () => Promise.resolve(), yes: 'yes', no: 'no',
    };
    if (Object.prototype.hasOwnProperty.call(v, raw)) return { ok: true, value: v[raw] };
    if (/^-?\d+$/.test(raw) && Math.abs(Number(raw)) <= 0x7fff) return { ok: true, value: Number(raw) };
    return { ok: false };
  };

  // Walks "a.b.c" on window, waiting for missing links to be created, and calls
  // onLast(owner, prop) when the last object in the chain exists.
  const onChain = (chain, onLast) => {
    const walk = (owner, parts) => {
      const [prop, ...rest] = parts;
      if (!rest.length) return onLast(owner, prop);
      const current = owner[prop];
      if (current instanceof Object) return walk(current, rest);
      let value = current;
      try {
        Object.defineProperty(owner, prop, {
          configurable: true,
          get: () => value,
          set: (v) => {
            value = v;
            if (v instanceof Object) walk(v, rest);
          },
        });
      } catch {}
    };
    walk(window, chain.split('.'));
  };

  const abortError = () => new ReferenceError('Shasha Block');

  const fix = {
    'set-constant'(chain, raw) {
      const c = constant(raw ?? '');
      if (!c.ok) return;
      onChain(chain, (owner, prop) => {
        try {
          Object.defineProperty(owner, prop, { configurable: true, get: () => c.value, set: noop });
        } catch {}
      });
    },
    aopr(chain) {
      onChain(chain, (owner, prop) => {
        try {
          Object.defineProperty(owner, prop, { configurable: true, get: () => { throw abortError(); }, set: noop });
        } catch {}
      });
    },
    aopw(chain) {
      onChain(chain, (owner, prop) => {
        let value = owner[prop];
        try {
          Object.defineProperty(owner, prop, {
            configurable: true, get: () => value, set: () => { throw abortError(); },
          });
        } catch {}
      });
    },
    acs(chain, needle) {
      const match = matcher(needle);
      const inScript = () => {
        const s = document.currentScript;
        return s instanceof HTMLScriptElement && match(s.src || s.textContent);
      };
      onChain(chain, (owner, prop) => {
        const desc = Object.getOwnPropertyDescriptor(owner, prop);
        let value = owner[prop];
        try {
          Object.defineProperty(owner, prop, {
            configurable: true,
            get() {
              if (inScript()) throw abortError();
              return desc && desc.get ? desc.get.call(this) : value;
            },
            set(v) {
              if (inScript()) throw abortError();
              if (desc && desc.set) desc.set.call(this, v);
              else value = v;
            },
          });
        } catch {}
      });
    },
    nostif(needle, delay) {
      const match = matcher(needle);
      const real = window.setTimeout;
      window.setTimeout = new Proxy(real, {
        apply(target, self, args) {
          const [fn, ms] = args;
          if (match(fn) && (delay === undefined || delay === '' || String(ms) === delay)) return 0;
          return Reflect.apply(target, self, args);
        },
      });
    },
    nosiif(needle, delay) {
      const match = matcher(needle);
      const real = window.setInterval;
      window.setInterval = new Proxy(real, {
        apply(target, self, args) {
          const [fn, ms] = args;
          if (match(fn) && (delay === undefined || delay === '' || String(ms) === delay)) return 0;
          return Reflect.apply(target, self, args);
        },
      });
    },
    aeld(type, needle) {
      const typeMatch = matcher(type);
      const fnMatch = matcher(needle);
      const proto = EventTarget.prototype;
      proto.addEventListener = new Proxy(proto.addEventListener, {
        apply(target, self, args) {
          const [t, fn] = args;
          if (typeMatch(t) && fnMatch(fn)) return undefined;
          return Reflect.apply(target, self, args);
        },
      });
    },
    'set-cookie'(name, value, path) {
      if (!name || /[;=]/.test(name)) return;
      document.cookie = `${encodeURIComponent(name)}=${encodeURIComponent(value ?? '')}; path=${path === 'none' ? '' : '/'}`;
    },
    'set-local-storage-item'(key, value) { setItem(localStorage, key, value); },
    'set-session-storage-item'(key, value) { setItem(sessionStorage, key, value); },
    'remove-class'(classes, selector) {
      const names = (classes || '').split('|').filter(Boolean);
      if (!names.length) return;
      const sel = selector || names.map((n) => '.' + CSS.escape(n)).join(',');
      onDom(() => document.querySelectorAll(sel).forEach((el) => el.classList.remove(...names)));
    },
    'remove-attr'(attrs, selector) {
      const names = (attrs || '').split('|').filter(Boolean);
      if (!names.length) return;
      const sel = selector || names.map((n) => `[${CSS.escape(n)}]`).join(',');
      onDom(() => document.querySelectorAll(sel).forEach((el) => names.forEach((n) => el.removeAttribute(n))));
    },
    'prevent-fetch'(needle) {
      const match = matcher(needle);
      const real = window.fetch;
      window.fetch = new Proxy(real, {
        apply(target, self, args) {
          const req = args[0];
          const url = req instanceof Request ? req.url : String(req);
          if (match(url)) return Promise.resolve(new Response('', { status: 200 }));
          return Reflect.apply(target, self, args);
        },
      });
    },
  };

  function setItem(store, key, raw) {
    if (!key) return;
    try {
      if (raw === '$remove$') store.removeItem(key);
      else {
        const c = constant(raw ?? '');
        store.setItem(key, c.ok ? String(c.value ?? '') : raw);
      }
    } catch {}
  }

  function onDom(apply) {
    const run = () => { try { apply(); } catch {} };
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', run, { once: true });
    else run();
    // pages often add the offending class or attribute again later
    new MutationObserver(run).observe(document.documentElement, { subtree: true, childList: true, attributes: true });
  }

  for (const [name, ...args] of fixes) {
    try {
      fix[name]?.(...args);
    } catch {}
  }
}

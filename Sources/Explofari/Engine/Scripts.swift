import Foundation

/// JavaScript injected into pages.
enum Scripts {
    /// Anti-fingerprinting shield. Runs in the page world at document start in every frame.
    /// Makes canvas, WebGL and audio fingerprints unstable across sites (noise is seeded per
    /// site + per session), and pins navigator values to the most common Safari-on-Mac values
    /// so Halo blends in with Safari users instead of standing out.
    static func fingerprintShield(seed: UInt32) -> String {
        """
        (() => {
          if (window.__haloShield) return; Object.defineProperty(window, '__haloShield', { value: true });
          let h = 2166136261 ^ \(seed);
          const key = location.hostname || 'local';
          for (let i = 0; i < key.length; i++) { h ^= key.charCodeAt(i); h = Math.imul(h, 16777619); }
          let state = (h >>> 0) || 1;
          const rnd = () => { state ^= state << 13; state ^= state >>> 17; state ^= state << 5; return (state >>> 0) / 4294967296; };
          const wrap = (obj, name, make) => {
            const orig = obj && obj[name]; if (typeof orig !== 'function') return;
            const proxy = new Proxy(orig, { apply: make(orig) });
            try { Object.defineProperty(obj, name, { value: proxy, configurable: true, writable: true }); } catch (e) {}
          };
          const getter = (proto, prop, value) => { try { Object.defineProperty(proto, prop, { get: () => value, configurable: true }); } catch (e) {} };

          // Navigator: common Safari-on-Mac values.
          getter(Navigator.prototype, 'hardwareConcurrency', 8);
          getter(Navigator.prototype, 'maxTouchPoints', 0);
          getter(Screen.prototype, 'colorDepth', 24);
          getter(Screen.prototype, 'pixelDepth', 24);

          // Canvas: tiny deterministic noise on readback.
          const noisify = (img) => {
            const d = img.data; const n = Math.min(d.length / 4, 64);
            for (let i = 0; i < n; i++) { const p = Math.floor(rnd() * (d.length / 4)) * 4; d[p] = d[p] ^ 1; d[p + 1] = d[p + 1] ^ (rnd() < 0.5 ? 1 : 0); }
            return img;
          };
          const origGetImageData = CanvasRenderingContext2D.prototype.getImageData;
          wrap(CanvasRenderingContext2D.prototype, 'getImageData', (o) => (t, self, args) => noisify(Reflect.apply(o, self, args)));
          const viaNoisyCopy = (canvas) => {
            try {
              if (!canvas.width || !canvas.height) return canvas;
              const c = document.createElement('canvas'); c.width = canvas.width; c.height = canvas.height;
              const ctx = c.getContext('2d'); ctx.drawImage(canvas, 0, 0);
              const img = noisify(origGetImageData.call(ctx, 0, 0, c.width, c.height)); ctx.putImageData(img, 0, 0);
              return c;
            } catch (e) { return canvas; }
          };
          wrap(HTMLCanvasElement.prototype, 'toDataURL', (o) => (t, self, args) => Reflect.apply(o, viaNoisyCopy(self), args));
          wrap(HTMLCanvasElement.prototype, 'toBlob', (o) => (t, self, args) => Reflect.apply(o, viaNoisyCopy(self), args));

          // WebGL: generic vendor/renderer, noisy readPixels.
          for (const G of [window.WebGLRenderingContext, window.WebGL2RenderingContext]) {
            if (!G) continue;
            wrap(G.prototype, 'getParameter', (o) => (t, self, args) => {
              if (args[0] === 37445) return 'Apple Inc.';
              if (args[0] === 37446) return 'Apple GPU';
              return Reflect.apply(o, self, args);
            });
            wrap(G.prototype, 'readPixels', (o) => (t, self, args) => {
              const r = Reflect.apply(o, self, args); const px = args[6];
              if (px && px.length) for (let i = 0; i < 16; i++) { const p = Math.floor(rnd() * px.length); px[p] = px[p] ^ 1; }
              return r;
            });
          }

          // Audio: imperceptible noise in rendered buffers.
          const touched = new WeakSet();
          if (window.AudioBuffer) wrap(AudioBuffer.prototype, 'getChannelData', (o) => (t, self, args) => {
            const data = Reflect.apply(o, self, args);
            if (!touched.has(data)) { touched.add(data); for (let i = 0; i < data.length; i += 97) data[i] += (rnd() - 0.5) * 1e-7; }
            return data;
          });
          if (window.AnalyserNode) wrap(AnalyserNode.prototype, 'getFloatFrequencyData', (o) => (t, self, args) => {
            const r = Reflect.apply(o, self, args); const a = args[0];
            if (a) for (let i = 0; i < a.length; i += 13) a[i] += (rnd() - 0.5) * 1e-4;
            return r;
          });

          // Font probing: jitter text measurement by sub-pixel amounts.
          wrap(CanvasRenderingContext2D.prototype, 'measureText', (o) => (t, self, args) => {
            const m = Reflect.apply(o, self, args); const j = (rnd() - 0.5) * 0.02;
            return new Proxy(m, { get: (tg, p) => p === 'width' ? tg.width + j : (typeof tg[p] === 'function' ? tg[p].bind(tg) : tg[p]) });
          });
        })();
        """
    }

    /// Runs in Halo's isolated content world: watches login forms so Halo can offer to save
    /// passwords, and exposes a fill function Halo can call. Page scripts cannot see this world.
    static let passwordHelper = """
    (() => {
      const pwd = () => [...document.querySelectorAll('input[type=password]')].filter(e => e.offsetParent !== null || e.getClientRects().length);
      const userFieldFor = (p) => {
        const form = p.form || document;
        const c = [...form.querySelectorAll('input:not([type=password]):not([type=hidden]):not([type=checkbox]):not([type=radio]):not([type=submit])')]
          .filter(e => e.offsetParent !== null);
        const before = c.filter(e => e.compareDocumentPosition(p) & Node.DOCUMENT_POSITION_FOLLOWING);
        return before.find(e => /user|mail|login|account|id/i.test(e.name + e.id + e.autocomplete + e.type)) || before.pop() || c[0];
      };
      const capture = () => {
        const p = pwd().find(e => e.value); if (!p) return;
        const u = userFieldFor(p);
        window.webkit.messageHandlers.halo.postMessage({ type: 'credentials', user: u ? u.value : '', password: p.value });
      };
      document.addEventListener('submit', capture, true);
      document.addEventListener('click', (e) => {
        const b = e.target.closest && e.target.closest('button, input[type=submit], [role=button]');
        if (b && pwd().some(p => p.value)) setTimeout(capture, 0);
      }, true);
      document.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.target.type === 'password') capture(); }, true);
      window.__haloFill = (user, password) => {
        const set = (el, v) => {
          if (!el) return; el.focus();
          const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set; setter.call(el, v);
          el.dispatchEvent(new Event('input', { bubbles: true })); el.dispatchEvent(new Event('change', { bubbles: true }));
        };
        const p = pwd()[0]; set(p ? userFieldFor(p) : document.querySelector('input[type=email], input[autocomplete=username]'), user); set(p, password);
        return !!p;
      };
    })();
    """

    /// Tells the browser when a text field on the page has focus (so ⌘A can select-all there).
    static let editingTracker = """
    (() => {
      const editable = (el) => el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName));
      const post = (v) => { try { window.webkit.messageHandlers.halo.postMessage({ type: 'editing', value: v }); } catch (e) {} };
      document.addEventListener('focusin', (e) => post(editable(e.target)), true);
      document.addEventListener('focusout', () => setTimeout(() => post(editable(document.activeElement)), 0), true);
      // Tell the browser when the page is at its very top (pull to refresh).
      let top = true;
      const report = () => { const t = (window.scrollY || document.documentElement.scrollTop || 0) <= 0;
        if (t !== top) { top = t; try { window.webkit.messageHandlers.halo.postMessage({ type: 'atTop', value: t }); } catch (e) {} } };
      if (window === window.top) { window.addEventListener('scroll', report, { passive: true }); }
    })();
    """

    /// Finds the colour the browser chrome should take: the page's theme-color for the current
    /// light/dark mode, else the background of whatever is painted along the top of the page.
    static let colorProbe = """
    (() => {
      const parse = (c) => { const m = c && c.match(/rgba?\\(([^)]+)\\)/); if (!m) return null;
        const p = m[1].split(/[ ,\\/]+/).filter(Boolean).map(parseFloat); if (p.length > 3 && p[3] < 0.6) return null; return p.slice(0, 3); };
      const probe = document.createElement('div'); probe.style.display = 'none'; document.documentElement.appendChild(probe);
      const resolve = (v) => { probe.style.color = ''; probe.style.color = v; return parse(getComputedStyle(probe).color); };
      try {
        for (const x of [innerWidth / 2, 12, innerWidth - 12]) {
          let el = document.elementFromPoint(x, 10);
          while (el) { const c = parse(getComputedStyle(el).backgroundColor); if (c) return { src: 'top', c }; el = el.parentElement; }
        }
        for (const m of document.querySelectorAll('meta[name="theme-color"]')) {
          if (!m.media || matchMedia(m.media).matches) { const c = resolve(m.content); if (c) return { src: 'meta', c }; }
        }
        for (const e of [document.body, document.documentElement]) {
          if (!e) continue; const c = parse(getComputedStyle(e).backgroundColor); if (c) return { src: 'body', c };
        }
        // No background anywhere: the canvas is white unless the page opted into dark mode.
        const meta = (document.querySelector('meta[name="color-scheme"]') || {}).content || '';
        const scheme = (getComputedStyle(document.documentElement).colorScheme || '') + ' ' + meta;
        const dark = /dark/.test(scheme) && !/light/.test(scheme.split(' ')[0] === 'light' ? scheme : '') && matchMedia('(prefers-color-scheme: dark)').matches;
        return { src: 'canvas', c: dark ? [18, 18, 18] : [255, 255, 255] };
      } finally { probe.remove(); }
    })()
    """

    /// Extracts readable page text for the assistant.
    static let pageText = """
    (() => {
      const pick = document.querySelector('article, main, [role=main]') || document.body;
      const clone = pick.cloneNode(true);
      clone.querySelectorAll('script, style, noscript, svg, nav, footer, header, aside, form, iframe').forEach(n => n.remove());
      const text = (clone.innerText || clone.textContent || '').replace(/\\n{3,}/g, '\\n\\n').trim();
      const sel = String(window.getSelection() || '').trim();
      const desc = (document.querySelector('meta[name=description]') || {}).content || '';
      return JSON.stringify({ title: document.title, url: location.href, selection: sel, description: desc, text });
    })()
    """

    /// "Spatial" glass look for YouTube (frosted header and guide, pill chips, rounded thumbnails),
    /// following YouTube's own light/dark theme. Injected on youtube.com only.
    static let youtubeSpatial = """
    (() => {
      if (!/(^|\\.)youtube\\.com$/.test(location.hostname) || location.hostname.startsWith('m.')) return;
      const css = `
      html {
        --sp-glass: rgba(255,255,255,.58); --sp-glass-strong: rgba(255,255,255,.72);
        --sp-chip: rgba(255,255,255,.55); --sp-hover: rgba(0,0,0,.06); --sp-line: rgba(0,0,0,.08);
        --sp-bg: radial-gradient(1400px 900px at 15% -10%, #f3ece6 0%, #e9e4df 45%, #dedad6 100%);
      }
      html[dark] {
        --sp-glass: rgba(58,56,56,.50); --sp-glass-strong: rgba(70,68,68,.62);
        --sp-chip: rgba(255,255,255,.10); --sp-hover: rgba(255,255,255,.08); --sp-line: rgba(255,255,255,.08);
        --sp-bg: radial-gradient(1400px 900px at 15% -10%, #3b3532 0%, #252220 45%, #161514 100%);
      }
      html, body, ytd-app {
        --yt-spec-base-background: transparent !important;
        --yt-spec-general-background-a: transparent !important;
        --yt-spec-brand-background-solid: transparent !important;
        --yt-spec-brand-background-primary: transparent !important;
      }
      body, ytd-app { background: var(--sp-bg) fixed !important; }
      /* Header: one frosted strip with a pill search field */
      #masthead-container.ytd-app, ytd-masthead, #background.ytd-masthead {
        background: transparent !important;
      }
      #masthead-container.ytd-app {
        background: var(--sp-glass) !important;
        -webkit-backdrop-filter: blur(34px) saturate(1.7); backdrop-filter: blur(34px) saturate(1.7);
        border-bottom: 1px solid var(--sp-line);
      }
      ytd-searchbox #container.ytd-searchbox, yt-searchbox .ytSearchboxComponentInputBox {
        border-radius: 999px !important; border: none !important;
        background: var(--sp-chip) !important; box-shadow: inset 0 1px 0 rgba(255,255,255,.08);
      }
      #search-icon-legacy, yt-searchbox .ytSearchboxComponentSearchButton {
        border: none !important; border-radius: 0 999px 999px 0 !important; background: var(--sp-chip) !important;
      }
      #voice-search-button button { background: var(--sp-chip) !important; }
      /* Chip bar: glass pills, the selected one solid */
      #chips-wrapper.ytd-feed-filter-chip-bar-renderer, ytd-feed-filter-chip-bar-renderer,
      #frosted-glass.ytd-app { background: transparent !important; }
      .ytChipShapeChip {
        border-radius: 999px !important; border: none !important;
        -webkit-backdrop-filter: blur(20px); backdrop-filter: blur(20px);
        transition: transform .2s ease;
      }
      .ytChipShapeChip:not(.ytChipShapeActive) { background: var(--sp-chip) !important; }
      .ytChipShapeChip:hover { transform: translateY(-1px); }
      html body .ytChipShapeChip.ytChipShapeActive {
        background: #fff !important; color: #0f0f0f !important;
        box-shadow: 0 4px 18px rgba(0,0,0,.22) !important;
      }
      html body .ytChipShapeChip.ytChipShapeActive .ytChipShapeText { color: #0f0f0f !important; }
      /* Guide (left menu): a floating frosted panel */
      tp-yt-app-drawer #contentContainer, ytd-guide-renderer, #guide-content.ytd-app {
        background: transparent !important;
      }
      tp-yt-app-drawer #contentContainer.tp-yt-app-drawer {
        background: var(--sp-glass) !important;
        -webkit-backdrop-filter: blur(34px) saturate(1.6); backdrop-filter: blur(34px) saturate(1.6);
        border-right: 1px solid var(--sp-line);
      }
      ytd-guide-entry-renderer tp-yt-paper-item, ytd-guide-entry-renderer #endpoint { border-radius: 12px !important; }
      ytd-guide-entry-renderer[active] tp-yt-paper-item { background: var(--sp-glass-strong) !important; }
      ytd-guide-entry-renderer:not([active]) tp-yt-paper-item:hover { background: var(--sp-hover) !important; }
      ytd-guide-section-renderer { border-color: var(--sp-line) !important; }
      /* Mini guide: a vertical glass capsule like visionOS tab bars */
      ytd-mini-guide-renderer {
        background: var(--sp-glass) !important; border-radius: 36px !important;
        margin: 14px 6px !important; height: auto !important; padding: 6px 0 !important;
        -webkit-backdrop-filter: blur(34px) saturate(1.6); backdrop-filter: blur(34px) saturate(1.6);
        box-shadow: 0 10px 40px rgba(0,0,0,.25), inset 0 1px 0 rgba(255,255,255,.08);
      }
      ytd-mini-guide-entry-renderer { border-radius: 22px !important; margin: 2px 6px !important; background: transparent !important; }
      ytd-mini-guide-entry-renderer[active], ytd-mini-guide-entry-renderer:hover { background: var(--sp-hover) !important; }
      /* Cards: rounder thumbnails, gentle lift */
      ytd-thumbnail, ytd-thumbnail #thumbnail, yt-image img, .yt-core-image, ytd-playlist-thumbnail,
      yt-thumbnail-view-model, .yt-thumbnail-view-model { border-radius: 16px !important; overflow: hidden; }
      ytd-rich-item-renderer { transition: transform .25s cubic-bezier(.2,.9,.25,1); }
      ytd-rich-item-renderer:hover { transform: translateY(-2px); }
      ytd-popup-container tp-yt-iron-dropdown, ytd-multi-page-menu-renderer, tp-yt-paper-listbox {
        background: var(--sp-glass-strong) !important; border-radius: 16px !important;
        -webkit-backdrop-filter: blur(40px) saturate(1.6); backdrop-filter: blur(40px) saturate(1.6);
      }
      `;
      const add = () => {
        if (document.getElementById('explofari-yt-spatial')) return;
        const st = document.createElement('style');
        st.id = 'explofari-yt-spatial';
        st.textContent = css;
        (document.head || document.documentElement).appendChild(st);
      };
      add();
      document.addEventListener('DOMContentLoaded', add);
    })();
    """
}

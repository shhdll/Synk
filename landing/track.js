// Visitor analytics for synk.cc. Sends a page view, then how long the page
// was open and how far it was scrolled, plus clicks on downloads and links
// out. Everything goes to /api/collect; see landing/api/collect.js.
//
// Open any page with ?notrack=1 to stop counting this browser (for the
// team), and ?notrack=0 to start again.
(() => {
  const HOSTS = ["synk.cc", "www.synk.cc"];
  if (!HOSTS.includes(location.hostname)) return;

  const store = {
    get(key) {
      try {
        return localStorage.getItem(key);
      } catch {
        return null;
      }
    },
    set(key, value) {
      try {
        localStorage.setItem(key, value);
      } catch {}
    },
    remove(key) {
      try {
        localStorage.removeItem(key);
      } catch {}
    },
  };

  const query = new URLSearchParams(location.search);
  if (query.get("notrack") === "1") store.set("synk_notrack", "1");
  if (query.get("notrack") === "0") store.remove("synk_notrack");
  if (store.get("synk_notrack")) return;

  const uuid = () => {
    if (crypto.randomUUID) return crypto.randomUUID();
    const b = crypto.getRandomValues(new Uint8Array(16));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    const hex = [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  };

  // One id per browser, kept until site data is cleared.
  let visitor = store.get("synk_vid");
  const newVisitor = !visitor;
  if (!visitor) {
    visitor = uuid();
    store.set("synk_vid", visitor);
  }

  // A visit ends after 30 minutes with no page views.
  const SESSION_GAP = 30 * 60 * 1000;
  const session = (() => {
    let saved = null;
    try {
      saved = JSON.parse(store.get("synk_sid") || "null");
    } catch {}
    const id = saved && Date.now() - saved.at < SESSION_GAP ? saved.id : uuid();
    store.set("synk_sid", JSON.stringify({ id, at: Date.now() }));
    return id;
  })();

  const send = (data) => {
    const body = JSON.stringify(Object.assign({ visitor, session }, data));
    try {
      if (navigator.sendBeacon && navigator.sendBeacon("/api/collect", new Blob([body], { type: "text/plain" }))) return;
    } catch {}
    fetch("/api/collect", { method: "POST", body, keepalive: true, headers: { "Content-Type": "text/plain" } }).catch(() => {});
  };

  let view = null;
  let shownAt = 0;
  let visibleMs = 0;
  let maxScroll = 0;

  const path = () => location.pathname.replace(/\/index\.html$/, "/").replace(/\.html$/, "") || "/";

  const startView = () => {
    view = uuid();
    visibleMs = 0;
    maxScroll = 0;
    shownAt = document.visibilityState === "visible" ? performance.now() : 0;

    let referrerHost = null;
    let referrerPath = null;
    try {
      const r = document.referrer ? new URL(document.referrer) : null;
      if (r && !HOSTS.includes(r.hostname)) {
        referrerHost = r.hostname.replace(/^www\./, "");
        referrerPath = r.pathname === "/" ? null : r.pathname;
      }
    } catch {}

    send({
      kind: "view",
      id: view,
      new_visitor: newVisitor,
      path: path(),
      title: document.title,
      referrer_host: referrerHost || query.get("ref") || null,
      referrer_path: referrerPath,
      utm_source: query.get("utm_source"),
      utm_medium: query.get("utm_medium"),
      utm_campaign: query.get("utm_campaign"),
      language: navigator.language,
      timezone: (() => {
        try {
          return Intl.DateTimeFormat().resolvedOptions().timeZone;
        } catch {
          return null;
        }
      })(),
      screen: `${screen.width}x${screen.height}`,
      touch: navigator.maxTouchPoints > 1,
    });
  };

  const measureScroll = () => {
    const doc = document.documentElement;
    const seen = (window.scrollY + window.innerHeight) / Math.max(doc.scrollHeight, 1);
    maxScroll = Math.max(maxScroll, Math.min(100, Math.round(seen * 100)));
  };

  const leave = () => {
    if (!view) return;
    if (shownAt) {
      visibleMs += performance.now() - shownAt;
      shownAt = 0;
    }
    measureScroll();
    send({ kind: "leave", id: view, duration_ms: Math.round(visibleMs), scroll_pct: maxScroll });
  };

  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") leave();
    else if (!shownAt) shownAt = performance.now();
  });
  window.addEventListener("pagehide", leave);
  window.addEventListener("pageshow", (event) => {
    if (event.persisted) startView();
  });
  window.addEventListener("scroll", measureScroll, { passive: true });

  const event = (name, target) => send({ kind: "event", id: view, name, target, path: path() });

  document.addEventListener(
    "click",
    (e) => {
      const toggle = e.target.closest && e.target.closest("#theme, #lang");
      if (toggle) return event(toggle.id === "theme" ? "theme" : "language", null);

      const link = e.target.closest && e.target.closest("a[href]");
      if (!link) return;
      const href = link.getAttribute("href");
      if (href.startsWith("mailto:")) return event("email", href.slice(7));
      let url;
      try {
        url = new URL(href, location.href);
      } catch {
        return;
      }
      if (/\.apk$/i.test(url.pathname)) return event("download_apk", url.pathname);
      if (/\.ipa$/i.test(url.pathname)) return event("download_ipa", url.pathname);
      if (!HOSTS.includes(url.hostname) && /^https?:$/.test(url.protocol)) {
        event("outbound", url.hostname.replace(/^www\./, "") + url.pathname.replace(/\/$/, ""));
      }
    },
    true,
  );

  startView();
})();

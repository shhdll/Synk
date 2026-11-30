// Visitor analytics for synk.cc. The pages send a beacon here (see
// /track.js); this adds the country and city from Vercel's headers and the
// browser from the user agent, drops bots, and saves it through
// public.site_collect (20261130100000_site_analytics.sql). The IP address is
// never stored.
//
// Uses the public key from config.js (site_collect can only add analytics
// rows). SUPABASE_SERVICE_ROLE_KEY in Vercel is used instead when set.

const SUPABASE_URL = "https://mxmdfgmqejnmsotlctht.supabase.co";
const PUBLIC_KEY = "sb_publishable_qtwiNliLAVcsZtwLbJVxoA_0jUwaVJE";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const BOT = /bot|crawl|spider|slurp|preview|facebookexternalhit|whatsapp|telegram|discord|embedly|vercel|lighthouse|headless|phantom|puppeteer|playwright|python|curl|wget|httpclient|okhttp|go-http|java\//i;
const EVENTS = new Set(["download_apk", "download_ipa", "outbound", "email", "theme", "language"]);

function header(req, name) {
  const value = req.headers[name];
  if (!value) return null;
  try {
    return decodeURIComponent(Array.isArray(value) ? value[0] : value);
  } catch {
    return String(value);
  }
}

function text(value, max) {
  if (typeof value !== "string") return null;
  const trimmed = value.trim().slice(0, max);
  return trimmed || null;
}

function browserOf(ua) {
  if (/Instagram/i.test(ua)) return "Instagram";
  if (/FBAN|FBAV/i.test(ua)) return "Facebook";
  if (/Snapchat/i.test(ua)) return "Snapchat";
  if (/TikTok|musical_ly|BytedanceWebview/i.test(ua)) return "TikTok";
  if (/\bLinkedInApp/i.test(ua)) return "LinkedIn";
  if (/Edg(e|A|iOS)?\//.test(ua)) return "Edge";
  if (/OPR\/|Opera/.test(ua)) return "Opera";
  if (/SamsungBrowser/.test(ua)) return "Samsung Internet";
  if (/Firefox|FxiOS/.test(ua)) return "Firefox";
  if (/Chrome|CriOS/.test(ua)) return "Chrome";
  if (/Safari/.test(ua)) return "Safari";
  return "Other";
}

function osOf(ua) {
  if (/iPhone|iPad|iPod/.test(ua)) return "iOS";
  if (/Android/.test(ua)) return "Android";
  if (/Windows/.test(ua)) return "Windows";
  if (/Mac OS X|Macintosh/.test(ua)) return "macOS";
  if (/CrOS/.test(ua)) return "ChromeOS";
  if (/Linux/.test(ua)) return "Linux";
  return "Other";
}

function deviceOf(ua, touch) {
  if (/iPad|Tablet/i.test(ua) || (/Android/.test(ua) && !/Mobile/.test(ua))) return "Tablet";
  if (/Mobi|iPhone|iPod|Android/i.test(ua)) return "Phone";
  // iPadOS reports itself as a Mac; a touch screen gives it away.
  if (/Macintosh/.test(ua) && touch) return "Tablet";
  return "Desktop";
}

module.exports = async (req, res) => {
  res.setHeader("Cache-Control", "no-store");
  if (req.method !== "POST") {
    res.statusCode = 405;
    return res.end();
  }
  // Always answer quickly; the page never waits on this.
  const done = () => {
    res.statusCode = 204;
    res.end();
  };

  const key = process.env.SUPABASE_SERVICE_ROLE_KEY || PUBLIC_KEY;
  const ua = String(req.headers["user-agent"] || "");
  if (!ua || BOT.test(ua)) return done();

  let body = req.body;
  if (typeof body === "string") {
    try {
      body = JSON.parse(body);
    } catch {
      return done();
    }
  }
  if (!body || typeof body !== "object") return done();

  const kind = body.kind;
  if (!["view", "leave", "event"].includes(kind)) return done();
  if (![body.id, body.visitor, body.session].every((v) => typeof v === "string" && UUID.test(v))) return done();

  const payload = { kind, id: body.id, visitor: body.visitor, session: body.session };

  if (kind === "view") {
    Object.assign(payload, {
      new_visitor: body.new_visitor === true,
      path: text(body.path, 300) || "/",
      title: text(body.title, 200),
      referrer_host: text(body.referrer_host, 200),
      referrer_path: text(body.referrer_path, 300),
      utm_source: text(body.utm_source, 100),
      utm_medium: text(body.utm_medium, 100),
      utm_campaign: text(body.utm_campaign, 100),
      language: text(body.language, 20),
      timezone: text(body.timezone, 60),
      screen: text(body.screen, 20),
      country: header(req, "x-vercel-ip-country"),
      region: header(req, "x-vercel-ip-country-region"),
      city: header(req, "x-vercel-ip-city"),
      browser: browserOf(ua),
      os: osOf(ua),
      device: deviceOf(ua, body.touch === true),
    });
  } else if (kind === "leave") {
    payload.duration_ms = Math.max(0, Math.round(Number(body.duration_ms) || 0));
    payload.scroll_pct = Math.max(0, Math.min(100, Math.round(Number(body.scroll_pct) || 0)));
  } else {
    if (!EVENTS.has(body.name)) return done();
    payload.name = body.name;
    payload.target = text(body.target, 300);
    payload.path = text(body.path, 300);
  }

  try {
    const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/site_collect`, {
      method: "POST",
      // New sb_secret_ keys go in apikey only; a legacy service_role JWT
      // also needs to be the bearer token.
      headers: Object.assign(
        { apikey: key, "Content-Type": "application/json" },
        key.startsWith("sb_") ? {} : { Authorization: `Bearer ${key}` },
      ),
      body: JSON.stringify({ p: payload }),
    });
    if (!r.ok) console.error("site_collect", r.status, await r.text());
  } catch (e) {
    console.error("site_collect", e);
  }
  done();
};

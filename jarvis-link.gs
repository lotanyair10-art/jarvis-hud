/**
 * Jarvis Link: the phone becomes a thin strip for the iPad HUD (Touch Bar, trackpad, second screen).
 *
 * The two pages talk through this relay: each one drops short messages for the other here and picks up its own.
 * Once they have found each other they try a direct WebRTC connection (fast, needed for the trackpad), and use this
 * relay for everything when a direct connection isn't possible.
 *
 * Add this file to the Jarvis Apps Script project (Files → + → Script, name it "link"), then hook it in once,
 * in the code that handles the HUD/bridge APIs (where "home_poll" and mashovApi_ are handled), AFTER the token is checked:
 *         const l = linkApi_(req);            // req = the parsed JSON body: {api, token, ...}
 *         if (l !== undefined) return <reply ok with l>;   // the same way the other APIs answer {ok:true, data:l}
 * Then Deploy → Manage deployments → edit → New version, so the /exec link runs the new code.
 *
 * APIs:
 *   link_push  {to: 'hud'|'pad', msgs: [...]}          → {queued}
 *   link_pull  {me: 'hud'|'pad', wait: seconds (0–8)}  → {msgs: [...]}   waits up to `wait` seconds for something to arrive
 * Messages live in the script cache for at most two minutes: nothing about them is kept.
 */

const LINK_ROLES = { hud: true, pad: true };
const LINK_TTL_S = 120;          // an undelivered message is dropped after two minutes
const LINK_MAX_QUEUE = 200;
const LINK_MAX_BYTES = 90000;    // the cache holds at most 100 KB per key

function linkKey_(role) { return 'LINK_Q_' + role; }

function linkRead_(cache, role) {
  const raw = cache.get(linkKey_(role));
  if (!raw) return [];
  try { return JSON.parse(raw); } catch (e) { return []; }
}

function linkLocked_(fn) {
  const lock = LockService.getScriptLock();
  lock.waitLock(5000);
  try { return fn(); } finally { lock.releaseLock(); }
}

function linkApi_(req) {
  const api = req && req.api;
  if (api !== 'link_push' && api !== 'link_pull') return undefined;
  const cache = CacheService.getScriptCache();

  if (api === 'link_push') {
    const to = String(req.to || '');
    if (!LINK_ROLES[to]) throw new Error('bad link target');
    const msgs = Array.isArray(req.msgs) ? req.msgs.slice(0, 50) : [];
    if (!msgs.length) return { queued: 0 };
    return linkLocked_(function () {
      let q = linkRead_(cache, to).concat(msgs).slice(-LINK_MAX_QUEUE);
      let raw = JSON.stringify(q);
      while (raw.length > LINK_MAX_BYTES && q.length > 1) { q = q.slice(Math.ceil(q.length / 4)); raw = JSON.stringify(q); }
      cache.put(linkKey_(to), raw, LINK_TTL_S);
      return { queued: msgs.length };
    });
  }

  // link_pull: hand over everything waiting, or wait a little for something to arrive (cheap long polling)
  const me = String(req.me || '');
  if (!LINK_ROLES[me]) throw new Error('bad link role');
  const deadline = Date.now() + Math.max(0, Math.min(8, Number(req.wait) || 0)) * 1000;
  while (true) {
    if (cache.get(linkKey_(me))) {
      const msgs = linkLocked_(function () {
        const q = linkRead_(cache, me);
        cache.remove(linkKey_(me));
        return q;
      });
      if (msgs.length) return { msgs: msgs };
    }
    if (Date.now() >= deadline) return { msgs: [] };
    Utilities.sleep(250);
  }
}

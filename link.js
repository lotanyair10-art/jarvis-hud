/* Jarvis Link: carries short messages between the iPad HUD ('hud') and the phone strip ('pad').
 *
 * - Cloud relay: both sides drop messages in Jarvis (link_push) and long-poll for their own (link_pull).
 *   Works anywhere, but each hop takes about a second.
 * - Direct: once the relay has introduced them, the phone offers a WebRTC data channel. On the same Wi-Fi (and most
 *   other networks) the two then talk directly in a few milliseconds; the relay stays as the fallback.
 * - Demo: with no server, two tabs of the same browser talk over a BroadcastChannel.
 *
 * Usage: const link = new JarvisLink({ me: 'hud' | 'pad', api, demo, onMsg, onStatus }); link.start(); link.send({...});
 * Status is 'off' | 'relay' | 'direct'. Messages are plain objects with a `t` field.
 */
(function () {
  'use strict';
  const ICE = [{ urls: 'stun:stun.l.google.com:19302' }];
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  class JarvisLink {
    constructor(opts) {
      this.me = opts.me;
      this.other = opts.me === 'hud' ? 'pad' : 'hud';
      this.api = opts.api;
      this.demo = !!opts.demo;
      this.onMsg = opts.onMsg || (() => {});
      this.onStatus = opts.onStatus || (() => {});
      this.status = 'off';
      this.running = false;
      this.outbox = [];
      this.flushing = false;
      this.pc = null; this.dc = null; this.sid = null;
      this.lastHeard = 0;
    }

    start() {
      if (this.running) return;
      this.running = true;
      if (this.demo) {
        this.bc = new BroadcastChannel('jarvis-link');
        this.bc.onmessage = (e) => { if (e.data && e.data.to === this.me) this._receive(e.data.msg); };
        this._setStatus('relay');
      } else {
        this._pollLoop();
      }
    }

    stop() {
      this.running = false;
      if (this.bc) this.bc.close();
      this._closeRtc();
      this._setStatus('off');
    }

    get direct() { return !!(this.dc && this.dc.readyState === 'open'); }
    get peerAlive() { return Date.now() - this.lastHeard < 45000; }

    /* Send a message. `lossy` ones (cursor moves) are dropped when there is no direct channel and the caller
       chose not to coalesce them; everything else is queued for the relay. */
    send(msg) {
      if (this.demo) { this.bc.postMessage({ to: this.other, msg }); return; }
      if (this.direct) {
        try { this.dc.send(JSON.stringify(msg)); return; } catch (e) { /* fall back to the relay */ }
      }
      this._relay(msg);
    }

    _relay(msg) {
      const last = this.outbox[this.outbox.length - 1];
      if (msg.t === 'move' && last && last.t === 'move') { last.dx += msg.dx; last.dy += msg.dy; }
      else if (msg.t === 'wheel' && last && last.t === 'wheel') { last.dx += msg.dx; last.dy += msg.dy; }
      else if (msg.t === 'state' && last && last.t === 'state') this.outbox[this.outbox.length - 1] = msg;
      else this.outbox.push(msg);
      this._flushSoon();
    }

    _flushSoon() {
      if (this.flushing) return;
      this.flushing = true;
      setTimeout(async () => {
        while (this.outbox.length && this.running) {
          const msgs = this.outbox.splice(0, 50);
          try { await this.api('link_push', { to: this.other, msgs }); }
          catch (e) { this.outbox.unshift(...msgs); await sleep(2000); }
        }
        this.flushing = false;
      }, 80);
    }

    async _pollLoop() {
      this._setStatus('relay');
      while (this.running) {
        if (document.hidden) { await sleep(1500); continue; }
        try {
          const r = await this.api('link_pull', { me: this.me, wait: this.direct ? 0 : 8 });
          (r.msgs || []).forEach((m) => this._receive(m, true));
          if (this.status === 'off') this._setStatus(this.direct ? 'direct' : 'relay');
          if (this.direct) await sleep(8000);
        } catch (e) {
          if (!this.direct) this._setStatus('off');
          await sleep(4000);
        }
      }
    }

    _receive(msg, viaRelay) {
      if (!msg || typeof msg !== 'object') return;
      this.lastHeard = Date.now();
      if (msg.t === 'rtc') { if (viaRelay) this._onRtc(msg); return; }
      this.onMsg(msg);
    }

    _setStatus(s) {
      if (this.status === s) return;
      this.status = s;
      this.onStatus(s);
    }

    /* ---------------- direct connection (WebRTC). The pad offers, the hud answers. */
    async connectDirect() {
      if (this.demo || this.me !== 'pad' || this.direct || typeof RTCPeerConnection === 'undefined') return;
      this._closeRtc();
      const sid = Math.random().toString(36).slice(2);
      this.sid = sid;
      const pc = new RTCPeerConnection({ iceServers: ICE });
      this.pc = pc;
      this._useChannel(pc.createDataChannel('jarvis', { ordered: true }));
      await pc.setLocalDescription(await pc.createOffer());
      await this._iceDone(pc);
      if (this.sid !== sid) return;
      this._relay({ t: 'rtc', sid, sdp: { type: pc.localDescription.type, sdp: pc.localDescription.sdp } });
      // no answer within 20 seconds: stay on the relay
      setTimeout(() => { if (this.sid === sid && !this.direct) this._closeRtc(); }, 20000);
    }

    async _onRtc(msg) {
      try {
        if (this.me === 'hud' && msg.sdp && msg.sdp.type === 'offer') {
          this._closeRtc();
          this.sid = msg.sid;
          const pc = new RTCPeerConnection({ iceServers: ICE });
          this.pc = pc;
          pc.ondatachannel = (e) => this._useChannel(e.channel);
          await pc.setRemoteDescription(msg.sdp);
          await pc.setLocalDescription(await pc.createAnswer());
          await this._iceDone(pc);
          this._relay({ t: 'rtc', sid: msg.sid, sdp: { type: pc.localDescription.type, sdp: pc.localDescription.sdp } });
        } else if (this.me === 'pad' && msg.sdp && msg.sdp.type === 'answer' && msg.sid === this.sid && this.pc) {
          await this.pc.setRemoteDescription(msg.sdp);
        }
      } catch (e) { this._closeRtc(); }
    }

    _iceDone(pc) {
      if (pc.iceGatheringState === 'complete') return Promise.resolve();
      return new Promise((resolve) => {
        const done = () => { if (pc.iceGatheringState === 'complete') { pc.removeEventListener('icegatheringstatechange', done); resolve(); } };
        pc.addEventListener('icegatheringstatechange', done);
        setTimeout(resolve, 3000);   // enough candidates by now; don't wait for slow ones
      });
    }

    _useChannel(dc) {
      this.dc = dc;
      dc.onopen = () => { if (this.dc === dc) this._setStatus('direct'); };
      dc.onclose = () => { if (this.dc === dc) { this.dc = null; this._setStatus('relay'); } };
      dc.onmessage = (e) => { try { this._receive(JSON.parse(e.data), false); } catch (err) { /* ignore junk */ } };
    }

    _closeRtc() {
      const pc = this.pc, dc = this.dc;
      this.pc = null; this.dc = null; this.sid = null;
      try { if (dc) dc.close(); } catch (e) { /* already closed */ }
      try { if (pc) pc.close(); } catch (e) { /* already closed */ }
      if (this.status === 'direct') this._setStatus('relay');
    }
  }

  window.JarvisLink = JarvisLink;
})();

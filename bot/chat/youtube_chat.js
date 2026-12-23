// youtube_chat.js - the stream's YouTube chat for the bot.
// A helper of its own, started by the launcher like the relays (start_chat.ps1):
// it finds the channel's live stream, reads its chat and writes every
// COMMAND a viewer types ("!switchlocation", or just a digit - a poll's
// option) as one line into a file the bot reads (modules/data/chat.lua):
//   <unix time> TAB <the viewer's channel id> TAB <flags: o owner, m moderator> TAB <command> TAB <name>
// Nothing else of the chat is kept. The emulator never waits on any of
// this.
//
// Plain Node, nothing to install (http2 / https / zlib are built in).
//
// Settings: bot\youtube.txt (key = value lines, # comments), read again on
// every round, so a change needs no restart:
//   api_key = ...           a Google Cloud API key with "YouTube Data API v3" on
//   channel = @handle       the channel (or its UC... id)
//   video   =               optional: a stream's link or id - an UNLISTED test
//                           stream can't be found by the channel, only by this
//   daily_units = 9000      optional: the day's allowance to stay under
//   feed = auto             optional: "poll" never tries the push feed
//   wake_port = 8787        optional: Nightbot's signal (below) comes in here
// (the switch_* lines in it are the bot's - modules/data/chat.lua)
//
// How the chat is read:
//   push feed  liveChatMessages.streamList - one connection the messages
//              arrive on as they're typed (gRPC over HTTP/2, spoken here by
//              hand: a length-prefixed protobuf message each way). 5 units
//              a connection.
//   polling    liveChatMessages.list, asked again and again - 5 units an
//              ask, so on a 24/7 stream only about every 48 s. The fallback
//              when the push feed fails 3 times in a row; the push feed is
//              tried again every 30 minutes.
//   Nightbot listens all day at no
//              cost to us. Each of our commands is a Nightbot command whose
//              answer is $(urlfetch http://<this server>:<wake_port>/chat):
//              an empty page, so it says nothing, and the reader looks at the
//              chat at once. Nothing in the call itself is used - who wrote
//              what comes from YouTube - so a made-up call only costs a look,
//              and calls with no command behind them are soon ignored. While
//              its signals come, the chat is otherwise looked at every 4
//              minutes; a command without one brings the old pace back.
// The day's 10,000 units (they start over at midnight Pacific time) are
// never used up: every call is counted (kept in the state file through a
// restart) and the calls are spaced so the allowance lasts the day.
// Finding the stream: the channel's uploads list (1 unit) and its videos'
// live details (1 unit); a search (100 units) only when that finds nothing
// for 15 minutes, once an hour at most.
'use strict';
const path = require('path');
const fs = require('fs');
const http = require('http');
const https = require('https');
const http2 = require('http2');
const zlib = require('zlib');
const { execFile } = require('child_process');

const VERSION = 1;
const BURST_MS = 3 * 60000;       // Keep listening after the newest text message.
const BURST_GAP_MS = 300;         // Minimum gap between normal push connections.
const WAKE_QUIET_MS = 240000;     // Between two looks while Nightbot signals (under MAX_AGE_MS).
const WAKE_EMPTY_MAX = 5;         // Signals in a row with no command behind them, then
const WAKE_IGNORE_MS = 300000;    // they're ignored this long.
// What Nightbot is set up to signal, and those that open a vote (a vote is a bare digit: no signal).
const SIGNALLED = new Set(['commands', 'target', 'shinies', 'shiny', 'encounters', 'next', 'locationodds', 'eta', 'time', 'clip', 'discord', 'nickname', 'nicknamepool', 'switchlocation', 'switchlead']);
const VOTES = new Set(['switchlocation', 'switch', 'switchlead', 'lead']);
const RESERVE_UNITS = 300;        // Save these units for evenly paced calls.
const MAX_AGE_MS = 300000;        // a message older than this is skipped (catching up after a break; longer than any gap between two looks)
const OUT_MAX = 1024 * 1024;      // the commands file starts over past this
const LOG_MAX = 1024 * 1024;

// ------------------------------------------------------------ protobuf, the little of it needed
const pb = {
  varint(n) {
    const out = [];
    let v = BigInt(n);
    do { let b = Number(v & 0x7fn); v >>= 7n; if (v) b |= 0x80; out.push(b); } while (v);
    return Buffer.from(out);
  },
  tag(num, wire) { return pb.varint((BigInt(num) << 3n) | BigInt(wire)); },
  bytes(num, b) { return Buffer.concat([pb.tag(num, 2), pb.varint(b.length), b]); },
  str(num, s) { return pb.bytes(num, Buffer.from(String(s), 'utf8')); },
  uint(num, n) { return Buffer.concat([pb.tag(num, 0), pb.varint(n)]); },
  // -> [[field number, BigInt | Buffer], ...]; fixed-width fields are skipped
  decode(buf) {
    const fields = [];
    let i = 0;
    const rv = () => {
      let v = 0n, s = 0n;
      for (;;) {
        if (i >= buf.length) throw new Error('protobuf: a number cut off');
        const b = buf[i++];
        v |= BigInt(b & 0x7f) << s;
        if (!(b & 0x80)) return v;
        s += 7n;
        if (s > 63n) throw new Error('protobuf: a number too long');
      }
    };
    while (i < buf.length) {
      const t = rv(), num = Number(t >> 3n), wire = Number(t & 7n);
      if (wire === 0) fields.push([num, rv()]);
      else if (wire === 2) {
        const len = Number(rv());
        if (i + len > buf.length) throw new Error('protobuf: a field cut off');
        fields.push([num, buf.subarray(i, i + len)]);
        i += len;
      } else if (wire === 1) i += 8;
      else if (wire === 5) i += 4;
      else throw new Error('protobuf: wire type ' + wire);
    }
    return fields;
  },
};
const first = (fields, num) => { const f = fields.find(x => x[0] === num); return f ? f[1] : undefined; };
const text = v => (Buffer.isBuffer(v) ? v.toString('utf8') : '');
const flag = v => typeof v === 'bigint' && v !== 0n;

// The field numbers: stream_list.proto in Google's guide
// (developers.google.com/youtube/v3/live/streaming-live-chat).
function encodeRequest({ liveChatId, pageToken, parts }) {
  const out = [pb.str(1, liveChatId), pb.uint(98, 200)];
  if (pageToken) out.push(pb.str(99, pageToken));
  for (const p of parts || ['snippet', 'authorDetails']) out.push(pb.str(100, p));
  return Buffer.concat(out);
}
function decodeItem(buf) {
  const f = pb.decode(buf);
  const sn = Buffer.isBuffer(first(f, 2)) ? pb.decode(first(f, 2)) : [];
  const au = Buffer.isBuffer(first(f, 3)) ? pb.decode(first(f, 3)) : [];
  const details = Buffer.isBuffer(first(sn, 19)) ? pb.decode(first(sn, 19)) : [];
  const type = Number(first(sn, 1) || 0n);
  return {
    id: text(first(f, 101)),
    type: type === 1 ? 'text' : type === 4 ? 'ended' : 'other',
    user: text(first(sn, 301)) || text(first(au, 10101)),
    at: Date.parse(text(first(sn, 4))) || 0,
    text: text(first(details, 1)) || text(first(sn, 16)),
    name: text(first(au, 103)),
    owner: flag(first(au, 5)), mod: flag(first(au, 7)),
  };
}
function decodeResponse(buf) {
  const f = pb.decode(buf);
  return {
    nextPageToken: text(first(f, 100602)),
    offlineAt: text(first(f, 2)),
    items: f.filter(x => x[0] === 1007 && Buffer.isBuffer(x[1])).map(x => decodeItem(x[1])),
  };
}
// The same from liveChatMessages.list's JSON.
function fromJson(json) {
  return {
    nextPageToken: json.nextPageToken || '',
    offlineAt: json.offlineAt || '',
    pollMs: Number(json.pollingIntervalMillis) || 0,
    items: (json.items || []).map(it => {
      const sn = it.snippet || {}, au = it.authorDetails || {};
      return {
        id: it.id || '',
        type: sn.type === 'textMessageEvent' ? 'text' : sn.type === 'chatEndedEvent' ? 'ended' : 'other',
        user: sn.authorChannelId || au.channelId || '',
        at: Date.parse(sn.publishedAt) || 0,
        text: (sn.textMessageDetails && sn.textMessageDetails.messageText) || sn.displayMessage || '',
        name: au.displayName || '',
        owner: !!au.isChatOwner, mod: !!au.isChatModerator,
      };
    }),
  };
}
const frame = msg => { const h = Buffer.alloc(5); h.writeUInt32BE(msg.length, 1); return Buffer.concat([h, msg]); };

// ------------------------------------------------------------ the settings
function readSettings(file) {
  const out = {};
  let t = '';
  try { t = fs.readFileSync(file, 'utf8'); } catch (e) { return out; }
  for (const line of t.split(/\r?\n/)) {
    if (/^\s*#/.test(line)) continue;
    const m = line.match(/^\s*(\w+)\s*=\s*(.*?)\s*$/);
    if (m) out[m[1]] = m[2];
  }
  return out;
}
// A stream's link or id -> its id ("" if it's neither).
function videoId(s) {
  s = String(s || '').trim();
  const m = s.match(/(?:[?&]v=|youtu\.be\/|\/live\/|\/shorts\/|\/embed\/)([\w-]{11})/) || s.match(/^([\w-]{11})$/);
  return m ? m[1] : '';
}
// The channel as written -> {id} (UC...) or {handle} ("@name").
function channelOf(s) {
  s = String(s || '').trim();
  const id = s.match(/(UC[\w-]{22})/);
  if (id) return { id: id[1] };
  const h = s.match(/@([\w.-]{3,30})/) || s.match(/^([\w.-]{3,30})$/);
  return h ? { handle: '@' + h[1] } : {};
}
// A command: "!SwitchLocation now" -> "switchlocation"; a message that is
// just one digit, "2" -> "2" (a poll's option - !switchlead); "" if neither.
function commandOf(message) {
  const t = String(message || '').trim();
  const m = t.match(/^!([A-Za-z0-9_]{1,24})(?:\s|$)/);
  if (m) return m[1].toLowerCase();
  return /^[1-9]$/.test(t) ? t : '';
}

// ------------------------------------------------------------ the day's allowance (Pacific time)
function pacific(now) {
  const parts = {};
  for (const p of new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Los_Angeles', hourCycle: 'h23',
    year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' }).formatToParts(new Date(now))) parts[p.type] = p.value;
  return {
    day: parts.year + '-' + parts.month + '-' + parts.day,
    left: 86400 - (Number(parts.hour) * 3600 + Number(parts.minute) * 60 + Number(parts.second)),
  };
}

class Reader {
  // opts: out, settings, state, status, log (files), apiBase, grpcBase
  // (tests: a stand-in on this PC), speed (tests: waits this many times
  // shorter), now()
  constructor(opts) {
    this.o = Object.assign({ apiBase: 'https://www.googleapis.com', grpcBase: 'https://youtube.googleapis.com', speed: 1 }, opts);
    this.now = this.o.now || (() => Date.now());
    this.state = { day: '', units: 0 };
    try { Object.assign(this.state, JSON.parse(fs.readFileSync(this.o.state, 'utf8'))); } catch (e) {}
    // (the commands file is only ever appended to while this runs - the bot
    // keeps it open; a big one from earlier runs is put aside at the start,
    // if the bot isn't holding it)
    try {
      if (fs.statSync(this.o.out).size > OUT_MAX) { try { fs.unlinkSync(this.o.out + '.old'); } catch (e) {} fs.renameSync(this.o.out, this.o.out + '.old'); }
    } catch (e) {}
    this.seen = new Map();
    this.lastActivity = 0;
    this.bursting = false;
    this.wakeAt = 0;              // the last signal
    this.wakePending = false;     // one not looked after yet
    this.wakeEmpty = 0;
    this.wakeIgnoreUntil = 0;
    this.commandAt = 0;           // the last of our commands seen
    this.unsignalled = 0;         // one seen, its signal not checked yet
    this.voteUntil = 0;
    this.chat = null;             // {videoId, liveChatId}
    this.mode = 'stream';
    this.streamFails = 0;
    this.pollUntil = 0;
    this.notFoundSince = 0;
    this.lastSearch = 0;
    this.lastStatus = '';
    this.written = 0;
    this.stop = false;
  }
  log(msg) {
    if (this.o.quiet) return;
    // (the PC's own time, like the relays' logs)
    const d = new Date(this.now()), p = n => String(n).padStart(2, '0');
    const line = d.getFullYear() + '-' + p(d.getMonth() + 1) + '-' + p(d.getDate()) + ' ' + p(d.getHours()) + ':' + p(d.getMinutes()) + ':' + p(d.getSeconds()) + '  ' + msg;
    if (!this.o.log) { console.log(line); return; }
    try {
      fs.appendFileSync(this.o.log, line + '\n');
      if (fs.statSync(this.o.log).size > LOG_MAX) fs.renameSync(this.o.log, this.o.log + '.old');
    } catch (e) {}
  }
  // One line for the bot's own log (modules/data/chat.lua says it when it changes).
  status(s) {
    if (s === this.lastStatus) return;
    this.lastStatus = s;
    this.log('Status: ' + s);
    if (this.o.status) { try { fs.writeFileSync(this.o.status, s + '\n'); } catch (e) {} }
  }
  sleep(ms) { return new Promise(r => setTimeout(r, Math.max(0, ms / this.o.speed))); }
  saveState() { if (this.o.state) { try { fs.writeFileSync(this.o.state, JSON.stringify(this.state)); } catch (e) {} } }

  budget() {
    const daily = Math.max(100, Number(this.settings && this.settings.daily_units) || 9000);
    const project = Number(this.settings && this.settings.project_units) || 10000;
    let used = 0;
    try {
      const file = path.join(path.dirname(this.o.out), 'youtube_uploads.json');
      const uploads = JSON.parse(fs.readFileSync(file, 'utf8'));
      if (uploads.day === this.state.day) used = Number(uploads.units) || 0;
    } catch (e) {}
    return Math.max(0, Math.min(daily, project - used));
  }
  today() {
    const p = pacific(this.now());
    if (this.state.day !== p.day) { this.state.day = p.day; this.state.units = 0; this.saveState(); }
    return p;
  }
  left() { this.today(); return this.budget() - this.state.units; }
  spend(n) { this.today(); this.state.units += n; this.saveState(); }
  // ms between two calls of this cost, so what's left lasts till midnight Pacific
  pace(cost) {
    const p = this.today();
    const calls = Math.floor((this.budget() - this.state.units) / cost);
    return calls <= 0 ? p.left * 1000 : (p.left / calls) * 1000;
  }

  // ---------------------------------------------------------- the Data API (JSON)
  // -> {status, json, reason}. The key goes in a header, never in the address.
  api(path, params, cost) {
    const url = new URL(this.o.apiBase + '/youtube/v3/' + path);
    for (const k of Object.keys(params)) url.searchParams.set(k, params[k]);
    this.spend(cost);
    return new Promise(resolve => {
      const lib = url.protocol === 'http:' ? http : https;
      const req = lib.get(url, { headers: { 'x-goog-api-key': this.settings.api_key, accept: 'application/json' }, timeout: 20000 }, res => {
        let body = '';
        res.setEncoding('utf8');
        res.on('data', d => { body += d; });
        res.on('end', () => {
          let json = null;
          try { json = JSON.parse(body); } catch (e) {}
          const err = json && json.error;
          const reason = err ? ((err.errors && err.errors[0] && err.errors[0].reason) || err.status || err.message || '') : '';
          resolve({ status: res.statusCode, json, reason: String(reason), message: err ? String(err.message || '') : '' });
        });
      });
      req.on('timeout', () => req.destroy(new Error('timed out')));
      req.on('error', e => resolve({ status: 0, json: null, reason: 'network', message: String(e.message || e) }));
    });
  }
  // What an answer's error means: "quota" (the day's used up), "key" (not
  // accepted), "ended" (no such chat any more), "rate" (too fast), or "".
  static kind(r) {
    const s = (r.reason + ' ' + (r.message || '')).toLowerCase();
    if (/quotaexceeded|dailylimitexceeded|quota/.test(s)) return 'quota';
    if (/keyinvalid|api key not valid|api_key_invalid|keyexpired|accessnotconfigured|has not been used|is disabled|service_disabled|unauthenticated|api key/.test(s)) return 'key';
    if (/livechatended|livechatdisabled|livechatnotfound|chat is not enabled|no longer live|chat.*ended/.test(s)) return 'ended';
    if (/ratelimitexceeded|too quickly/.test(s)) return 'rate';
    return '';
  }

  // The live stream's chat: {videoId, liveChatId}, or null and why (said in the status).
  async findChat() {
    const s = this.settings;
    let ids = [];
    const manual = videoId(s.video);
    if (s.video && !manual) this.log('The video line in the settings is neither a link nor an id - looking by the channel.');
    if (manual) ids = [manual];
    else {
      const ch = channelOf(s.channel);
      if (!ch.id && !ch.handle) { this.status('no channel (or video) in youtube.txt yet'); return null; }
      const key = ch.id || ch.handle;
      if (this.state.channelKey !== key || !this.state.uploads) {
        const r = await this.api('channels', Object.assign({ part: 'contentDetails' }, ch.id ? { id: ch.id } : { forHandle: ch.handle }), 1);
        if (r.status !== 200) return this.failed('finding the channel', r);
        const it = r.json.items && r.json.items[0];
        if (!it) { this.status('no channel called ' + key + ' found'); return null; }
        this.state.channelKey = key;
        this.state.channelId = it.id;
        this.state.uploads = it.contentDetails && it.contentDetails.relatedPlaylists && it.contentDetails.relatedPlaylists.uploads;
        this.saveState();
      }
      if (this.state.uploads) {
        const r = await this.api('playlistItems', { part: 'contentDetails', playlistId: this.state.uploads, maxResults: 15 }, 1);
        if (r.status === 200) ids = (r.json.items || []).map(i => i.contentDetails && i.contentDetails.videoId).filter(Boolean);
        else if (r.status !== 404) return this.failed('listing the channel\'s videos', r);
      }
    }
    let found = ids.length ? await this.liveOf(ids) : null;
    if (found === false) return null;
    // (the uploads list shows nothing live for 15 minutes: one search, once an hour at most)
    if (!found && !manual && this.state.channelId) {
      const now = this.now();
      if (!this.notFoundSince) this.notFoundSince = now;
      if (now - this.notFoundSince >= 15 * 60000 && now - this.lastSearch >= 60 * 60000 && this.left() > 1000) {
        this.lastSearch = now;
        const r = await this.api('search', { part: 'id', channelId: this.state.channelId, eventType: 'live', type: 'video', maxResults: 1 }, 100);
        const id = r.status === 200 && r.json.items && r.json.items[0] && r.json.items[0].id && r.json.items[0].id.videoId;
        if (id) found = await this.liveOf([id]);
        if (found === false) return null;
      }
    }
    if (!found) { this.status(manual ? 'the video in youtube.txt has no live chat right now' : 'no live stream on the channel right now'); return null; }
    this.notFoundSince = 0;
    return found;
  }
  // -> {videoId, liveChatId} of the one that's live, null if none, false after an error
  async liveOf(ids) {
    const r = await this.api('videos', { part: 'liveStreamingDetails,snippet', id: ids.join(',') }, 1);
    if (r.status !== 200) { this.failed('looking up the stream', r); return false; }
    const items = (r.json.items || []).filter(i => i.liveStreamingDetails && i.liveStreamingDetails.activeLiveChatId);
    const pick = items.find(i => i.snippet && i.snippet.liveBroadcastContent === 'live') || items[0];
    return pick ? { videoId: pick.id, liveChatId: pick.liveStreamingDetails.activeLiveChatId } : null;
  }
  failed(what, r) {
    const k = Reader.kind(r);
    this.problem = k || 'error';
    if (k === 'quota') { this.state.units = this.budget(); this.saveState(); this.status('the day\'s YouTube allowance is used up - reading on after midnight Pacific time'); }
    else if (k === 'key') this.status('YouTube doesn\'t accept the API key (' + (r.message || r.reason) + ')');
    else this.status(what + ' failed (' + (r.status || 'no answer') + ' ' + (r.message || r.reason) + ')');
    return null;
  }

  // ---------------------------------------------------------- Nightbot's signal
  wake() {
    const now = this.now();
    if (!this.chat || now < this.wakeIgnoreUntil) return;
    this.wakeAt = now;
    this.wakePending = true;
    this.state.signalAt = now;             // (linux/nightbot_guard.py reads both)
    if (!this.state.signals) { this.state.signals = true; this.log('Nightbot signals commands - looking only then, and every 4 minutes.'); }
  }
  listen() {
    const port = Number(this.settings && this.settings.wake_port) || 0;
    if (!port || this.server) return;
    const server = http.createServer({ maxHeaderSize: 8192, headersTimeout: 5000, requestTimeout: 5000, keepAliveTimeout: 1000 }, (req, res) => {
      const ours = req.method === 'GET' && req.url === '/chat' && Object.keys(req.headers).some(h => h.startsWith('nightbot-'));
      res.writeHead(ours ? 200 : 404, { 'content-type': 'text/plain', 'content-length': 0, connection: 'close' });
      res.end();
      if (ours) this.wake();
    });
    server.maxConnections = 50;
    server.on('clientError', (e, socket) => socket.destroy());
    server.on('error', e => { this.server = null; if (!this.listenFailed) this.log('Can\'t listen for Nightbot on port ' + port + ': ' + e.message); this.listenFailed = true; });
    server.listen(port, () => { this.listenFailed = false; this.log('Listening for Nightbot on port ' + port + '.'); });
    this.server = server;
  }
  // Does Nightbot still signal? Asked 15 s after a command was typed, its
  // signal has come by then. -> true when it's just been found gone (it
  // leaves an unlisted stream by itself, 2026-12-22).
  checkSignals() {
    const now = this.now();
    if (!this.unsignalled || now - this.unsignalled < 15000) return false;
    const missed = this.server && this.wakeAt < this.unsignalled - 5000;
    if (missed) { this.state.missedAt = this.unsignalled; this.saveState(); }
    const gone = missed && this.state.signals;
    if (gone) {
      this.state.signals = false;
      this.log('A command came without Nightbot\'s signal - back to the reader\'s own pace.');
    }
    this.unsignalled = 0;
    return !!gone;
  }

  // ---------------------------------------------------------- what comes in
  handle(res, connection = {}) {
    let maxDelay = 0;
    const now = this.now();
    for (const m of res.items) {
      if (m.type === 'ended') { this.ended = true; continue; }
      if (m.type !== 'text' || !m.id || this.seen.has(m.id)) continue;
      this.seen.set(m.id, now);
      this.lastActivity = Math.max(this.lastActivity, Math.min(now, m.at || now));
      if (m.at) maxDelay = Math.max(maxDelay, now - m.at);
      const cmd = commandOf(m.text);
      if (!cmd || !m.user) continue;
      if (m.at && now - m.at > MAX_AGE_MS) { this.log('Skipped !' + cmd + ': ' + Math.round((now - m.at) / 1000) + ' s old.'); continue; }
      if (SIGNALLED.has(cmd)) { this.commandAt = now; this.unsignalled = this.unsignalled || m.at || now; }
      if (VOTES.has(cmd)) this.voteUntil = now + BURST_MS;
      const name = String(m.name || '').replace(/[\x00-\x1f\x7f]/g, ' ').trim();
      const fields = [Math.floor(now / 1000), m.user.replace(/\s/g, ''), (m.owner ? 'o' : '') + (m.mod ? 'm' : ''), cmd, cmd === 'nickname' ? name : name.slice(0, 40)];
      if (cmd === 'nickname') {
        const arg = m.text.trim().slice(1 + cmd.length).replace(/[\x00-\x1f\x7f-\x9f]/g, '').trim();
        fields.push(arg);
      }
      const line = fields.join('\t') + '\n';
      try { fs.appendFileSync(this.o.out, line); this.written++; } catch (e) { this.log('Couldn\'t write the command: ' + e.message); }
      const age = m.at ? ' (sent ' + Math.round(Math.max(0, now - m.at) / 1000) + ' s ago)' : '';
      this.log('!' + cmd + ' from ' + (name || m.user) + age);
    }
    if (maxDelay > 10000 && !connection.loggedLate) {
      connection.loggedLate = true;
      this.log('Late message: arrived ' + Math.round(maxDelay / 1000) + ' s after it was sent.');
    }
    if (this.seen.size > 4000) { let n = 0; for (const k of this.seen.keys()) { this.seen.delete(k); if (++n >= 2000) break; } }
    if (res.offlineAt) this.ended = true;
    if (res.nextPageToken) { this.state.pageToken = res.nextPageToken; }
  }

  // ---------------------------------------------------------- the push feed
  // One connection, until it closes. -> {ok, grpc, message, http, error, got, lasted}
  streamOnce() {
    const started = this.now();
    this.spend(5);
    return new Promise(resolve => {
      const connection = {};
      let done = false, got = 0, buf = Buffer.alloc(0), encoding = 'identity';
      let grpc, message = '', httpStatus = 0, lastData = Date.now(), timer = null, session = null;
      const finish = error => {
        if (done) return;
        done = true;
        clearInterval(timer);
        try { session && session.close(); } catch (e) {}
        this.saveState();
        resolve({ ok: !error && grpc === 0, grpc, message, http: httpStatus, error: error ? String(error.message || error) : '', got, lasted: this.now() - started });
      };
      try {
        session = http2.connect(this.o.grpcBase);
      } catch (e) { finish(e); return; }
      session.on('error', finish);
      session.on('goaway', () => { /* the stream's own end says the rest */ });
      const req = session.request({
        ':method': 'POST', ':path': '/youtube.api.v3.V3DataLiveChatMessageService/StreamList',
        'content-type': 'application/grpc', te: 'trailers', 'grpc-accept-encoding': 'identity,gzip,deflate',
        'user-agent': 'grpc-node-http2/1.0', 'x-goog-api-key': this.settings.api_key,
      });
      this.cancelStream = () => { try { req.close(http2.constants.NGHTTP2_CANCEL); } catch (e) {} finish(new Error('stopped')); };
      const status = h => {
        if (h['grpc-status'] !== undefined) grpc = Number(h['grpc-status']);
        if (h['grpc-message'] !== undefined) { try { message = decodeURIComponent(String(h['grpc-message'])); } catch (e) { message = String(h['grpc-message']); } }
      };
      req.on('response', h => { httpStatus = Number(h[':status']) || 0; encoding = String(h['grpc-encoding'] || 'identity'); status(h); });
      req.on('trailers', status);
      req.on('data', chunk => {
        lastData = Date.now();
        buf = buf.length ? Buffer.concat([buf, chunk]) : chunk;
        try {
          while (buf.length >= 5) {
            const len = buf.readUInt32BE(1);
            if (len > 16 * 1024 * 1024) throw new Error('a message of ' + len + ' bytes');
            if (buf.length < 5 + len) break;
            let msg = buf.subarray(5, 5 + len);
            if (buf[0] === 1) msg = encoding === 'deflate' ? zlib.inflateSync(msg) : zlib.gunzipSync(msg);
            buf = buf.subarray(5 + len);
            got++;
            this.handle(decodeResponse(msg), connection);
            if (this.ended) { try { req.close(http2.constants.NGHTTP2_CANCEL); } catch (e) {} if (grpc === undefined) grpc = 0; finish(); return; }
          }
        } catch (e) { try { req.close(http2.constants.NGHTTP2_CANCEL); } catch (e2) {} finish(e); }
      });
      req.on('error', finish);
      req.on('close', () => finish(grpc === undefined && httpStatus !== 200 ? new Error('HTTP ' + (httpStatus || 'no answer')) : null));
      req.end(frame(encodeRequest({ liveChatId: this.chat.liveChatId, pageToken: this.state.pageToken })));
      // (a quiet chat sends nothing for a long time: a ping now and then
      // tells a quiet connection from a dead one)
      timer = setInterval(() => {
        if (this.stop) { this.cancelStream(); return; }
        if (Date.now() - lastData < 60000 / this.o.speed) return;
        lastData = Date.now();
        let answered = false;
        try { session.ping(err => { answered = true; if (err) finish(err); }); } catch (e) { finish(e); return; }
        setTimeout(() => { if (!answered) finish(new Error('the connection went quiet')); }, 15000 / this.o.speed);
      }, 5000 / this.o.speed);
    });
  }
  async pollOnce() {
    const params = { liveChatId: this.chat.liveChatId, part: 'snippet,authorDetails', maxResults: 200 };
    if (this.state.pageToken) params.pageToken = this.state.pageToken;
    const r = await this.api('liveChat/messages', params, 5);
    if (r.status !== 200) return { ok: false, r };
    const res = fromJson(r.json);
    this.handle(res);
    this.saveState();
    return { ok: true, pollMs: res.pollMs };
  }

  // ---------------------------------------------------------- the rounds
  async round() {
    this.settings = readSettings(this.o.settings);
    this.listen();
    this.checkSignals();
    this.problem = '';
    if (!this.settings.api_key) { this.chat = null; this.status('waiting for an API key in youtube.txt'); return 15000; }
    if (this.left() <= 0) {
      this.status('the day\'s YouTube allowance is used up - reading on after midnight Pacific time');
      return Math.min(pacific(this.now()).left * 1000 + 5000, 10 * 60000);
    }
    // (a stream or channel changed in the settings: found again)
    const want = (this.settings.video || '') + '|' + (this.settings.channel || '');
    if (want !== this.wanted) { this.wanted = want; this.chat = null; this.notFoundSince = 0; }
    if (!this.chat) {
      this.chat = await this.findChat();
      if (!this.chat) {
        if (this.problem === 'key') return 5 * 60000;
        if (this.problem) return 60000;
        // (no stream: every minute for 10 minutes, then every 5)
        this.misses = (this.misses || 0) + 1;
        return this.misses <= 10 ? 60000 : 5 * 60000;
      }
      this.misses = 0;
      if (this.state.liveChatId !== this.chat.liveChatId) {
        this.state.liveChatId = this.chat.liveChatId;
        this.state.pageToken = '';
        this.lastActivity = 0;
        this.bursting = false;
      }
      this.state.videoId = this.chat.videoId;
      this.saveState();
      this.ended = false;
      this.log('Found the stream ' + this.chat.videoId + ' and its chat.');
    }
    if (this.mode === 'poll' && this.now() >= this.pollUntil && String(this.settings.feed || 'auto').toLowerCase() !== 'poll') { this.mode = 'stream'; this.streamFails = 0; }
    if (String(this.settings.feed || 'auto').toLowerCase() === 'poll') this.mode = 'poll';

    if (this.mode === 'stream') {
      this.status('reading the chat of ' + this.chat.videoId + ' (push feed)');
      const r = await this.streamOnce();
      if (this.stop) return 0;
      if (this.ended) return this.over();
      if (r.ok || (r.got > 0 && !r.error && r.grpc === undefined)) {
        this.streamFails = 0;
        this.checkSignals();
        const signals = this.server && this.state.signals;
        const burst = (signals ? this.now() < this.voteUntil : this.now() - this.lastActivity < BURST_MS) && this.left() >= RESERVE_UNITS + 5;
        const wait = burst ? BURST_GAP_MS : Math.max(BURST_GAP_MS, Math.max(this.pace(5), signals ? WAKE_QUIET_MS : 0) - r.lasted);
        if (burst !== this.bursting) {
          this.bursting = burst;
          this.log(burst ? 'Chat is active - listening continuously for 3 minutes.' :
            'Chat quiet again - back to every ' + Math.round(wait / 1000) + ' s.');
        }
        this.log('Push feed closed normally after ' + Math.round(r.lasted / 1000) + ' s (' + r.got +
          ' answers) - next connection in ' + Math.round(wait / 1000) + ' s.');
        return wait;
      }
      const what = (r.message || r.error || '') + (r.grpc !== undefined ? ' [grpc ' + r.grpc + ']' : '') + (r.http && r.http !== 200 ? ' [http ' + r.http + ']' : '');
      const k = Reader.kind({ reason: '', message: r.message });
      // (5 NOT_FOUND, 9 FAILED_PRECONDITION: no such chat any more)
      if (k === 'ended' || r.grpc === 5 || r.grpc === 9) { this.log('The chat is gone: ' + what); return this.over(); }
      if (k === 'quota') { this.state.units = this.budget(); this.saveState(); return 60000; }
      if (k === 'key' || r.grpc === 16) { this.status('YouTube doesn\'t accept the API key (' + what + ')'); this.chat = null; return 5 * 60000; }
      if (r.lasted > 60000) this.streamFails = 0;
      this.streamFails++;
      this.log('The push feed closed: ' + (what || 'no reason given') + ' (after ' + Math.round(r.lasted / 1000) + ' s, ' + r.got + ' answers).');
      if (this.streamFails >= 3) {
        this.mode = 'poll';
        this.pollUntil = this.now() + 30 * 60000;
        this.log('The push feed failed 3 times in a row - asking for the messages instead for 30 minutes.');
        return 1000;
      }
      return Math.max(5000 * this.streamFails, Math.min(this.pace(5), 60000));
    }
    this.status('reading the chat of ' + this.chat.videoId + ' (asking every ' + Math.round(Math.max(this.pace(5), 5000) / 1000) + ' s)');
    const p = await this.pollOnce();
    if (this.ended) return this.over();
    if (!p.ok) {
      const k = Reader.kind(p.r);
      if (k === 'ended' || p.r.status === 404) { this.log('The chat is gone: ' + (p.r.message || p.r.reason)); return this.over(); }
      this.failed('reading the chat', p.r);
      if (k === 'key') this.chat = null;
      return k === 'quota' ? 60000 : k === 'key' ? 5 * 60000 : Math.max(this.pace(5), 30000);
    }
    return Math.max(p.pollMs || 0, this.pace(5), 5000);
  }
  // The stream's chat ended: look for the next one.
  over() {
    this.log('The stream\'s chat ended - looking for the next stream.');
    this.chat = null;
    this.ended = false;
    this.state.pageToken = '';
    this.state.liveChatId = '';
    this.saveState();
    return 30000;
  }
  async run() {
    while (!this.stop) {
      let wait = 30000;
      const woken = this.wakePending, started = this.now();
      this.wakePending = false;
      try { wait = await this.round(); } catch (e) { this.log('A round failed: ' + (e && e.stack || e)); }
      if (woken) {
        this.wakeEmpty = this.commandAt >= started - 15000 ? 0 : this.wakeEmpty + 1;
        if (this.wakeEmpty >= WAKE_EMPTY_MAX) {
          this.wakeEmpty = 0;
          this.wakePending = false;
          this.wakeIgnoreUntil = this.now() + WAKE_IGNORE_MS;
          this.log('Signals without a command behind them - ignored for 5 minutes.');
        }
      }
      // (a signal for a command the open connection already brought)
      if (this.wakePending && this.commandAt >= this.wakeAt - 10000) this.wakePending = false;
      // (in pieces: a stop, or new settings, don't wait out a long pause)
      const until = Date.now() + Math.max(0, wait / this.o.speed);
      const before = this.settingsText();
      let looked = Date.now();
      while (!this.stop && !this.wakePending && Date.now() < until) {
        await new Promise(r => setTimeout(r, Math.min(100, Math.max(1, until - Date.now()))));
        if (Date.now() - looked < 1000) continue;
        looked = Date.now();
        if (this.checkSignals()) break;
        if (this.settingsText() !== before) break;
      }
    }
  }
  settingsText() { try { return fs.readFileSync(this.o.settings, 'utf8'); } catch (e) { return ''; } }
}

// ------------------------------------------------------------ started by the launcher
function main() {
  const a = {};
  const argv = process.argv.slice(2);
  for (let i = 0; i < argv.length; i++) {
    if (!argv[i].startsWith('--')) continue;
    const k = argv[i].slice(2);
    a[k] = argv[i + 1] !== undefined && !argv[i + 1].startsWith('--') ? argv[++i] : true;
  }
  if (!a.out || !a.settings) { console.error('youtube_chat.js --out <file> --settings <file> [--state f] [--status f] [--log f] [--heartbeat f] [--exit-when-gone EmuHawk]'); process.exit(2); }
  const reader = new Reader({ out: a.out, settings: a.settings, state: a.state, status: a.status, log: a.log });
  reader.log('YouTube chat reader running (version ' + VERSION + ', pid ' + process.pid + ').');
  // (self-healing like the relays - data/relay_watch.lua: "<unix time> <pid> <version>" every 2 s)
  if (a.heartbeat) {
    // (written over the last beat in place, never emptied first - the
    // launcher's read never finds an empty file, 2026-12-03; same length
    // each time, so nothing to cut)
    const beat = () => {
      let fd = null;
      try {
        const buf = Buffer.from(Math.floor(Date.now() / 1000) + ' ' + process.pid + ' ' + VERSION, 'ascii');
        fd = fs.openSync(a.heartbeat, fs.existsSync(a.heartbeat) ? 'r+' : 'w');
        fs.writeSync(fd, buf, 0, buf.length, 0);
        fs.ftruncateSync(fd, buf.length);
      } catch (e) {} finally { if (fd !== null) { try { fs.closeSync(fd); } catch (e) {} } }
    };
    beat();
    setInterval(beat, 2000);
  }
  // (gone with the emulator, like the relays)
  if (typeof a['exit-when-gone'] === 'string') {
    let misses = 0;
    const image = a['exit-when-gone'] + '.exe';
    setInterval(() => {
      // (Linux, the stream VPS 2026-12-16: EmuHawk runs as "mono EmuHawk.exe" - pgrep on the command line)
      if (process.platform !== 'win32') {
        execFile('pgrep', ['-f', image], (err) => {
          misses = err ? misses + 1 : 0;
          if (misses >= 2) { reader.log('Stopping - ' + a['exit-when-gone'] + ' has closed.'); process.exit(0); }
        });
        return;
      }
      execFile('tasklist',['/FI', 'IMAGENAME eq ' + image, '/NH', '/FO', 'CSV'], { windowsHide: true }, (err, out) => {
        if (err) return;
        misses = String(out).toLowerCase().includes(image.toLowerCase()) ? 0 : misses + 1;
        if (misses >= 2) { reader.log('Stopping - ' + a['exit-when-gone'] + ' has closed.'); process.exit(0); }
      });
    }, 15000);
  }
  process.on('uncaughtException', e => { reader.log('Error: ' + (e && e.stack || e)); });
  process.on('unhandledRejection', e => { reader.log('Error: ' + (e && e.stack || e)); });
  reader.run();
}

module.exports = { pb, encodeRequest, decodeResponse, decodeItem, fromJson, frame, readSettings, videoId, channelOf, commandOf, pacific, Reader, VERSION };
if (require.main === module) main();

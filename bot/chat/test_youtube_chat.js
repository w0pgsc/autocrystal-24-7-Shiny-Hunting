// test_youtube_chat.js - the chat reader against a stand-in for YouTube on
// this PC (no key, no internet): the Data API's JSON answers and the push
// feed's gRPC over HTTP/2, both made up here. Run:
//   tools\node\node.exe bot\chat\test_youtube_chat.js [a folder for its files]
// Prints "OK n checks" or the failures (exit code 1).
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const http = require('http');
const http2 = require('http2');
const zlib = require('zlib');
const Y = require('./youtube_chat.js');
const { pb } = Y;

const dir = process.argv[2] || fs.mkdtempSync(path.join(os.tmpdir(), 'ytchat-'));
fs.mkdirSync(dir, { recursive: true });
const F = n => path.join(dir, n);
for (const n of ['out.tsv', 'out.tsv.old', 'state.json', 'status.txt', 'youtube.txt']) { try { fs.unlinkSync(F(n)); } catch (e) {} }

const fails = [];
let checks = 0;
const check = (name, cond, got) => { checks++; if (!cond) fails.push(name + (got !== undefined ? ' (got ' + JSON.stringify(got) + ')' : '')); };
const lines = () => { try { return fs.readFileSync(F('out.tsv'), 'utf8').split('\n').filter(Boolean).map(l => l.split('\t')); } catch (e) { return []; } };
const iso = ms => new Date(ms).toISOString();

// ---- the stand-in's protobuf answers
const encItem = m => {
  const sn = [pb.uint(1, m.type || 1), pb.str(301, m.user || ''), pb.str(4, m.at || iso(Date.now())), pb.str(16, m.text || '')];
  if (m.text !== undefined) sn.push(pb.bytes(19, pb.str(1, m.text)));
  const au = [pb.str(10101, m.user || ''), pb.str(103, m.name || '')];
  if (m.owner) au.push(pb.uint(5, 1));
  if (m.mod) au.push(pb.uint(7, 1));
  return Buffer.concat([pb.str(101, m.id), pb.bytes(2, Buffer.concat(sn)), pb.bytes(3, Buffer.concat(au))]);
};
const encResponse = (items, token, offlineAt) => Buffer.concat(
  (offlineAt ? [pb.str(2, offlineAt)] : []).concat([pb.str(100602, token || '')], items.map(i => pb.bytes(1007, encItem(i)))));

// ---- the stand-in servers
const calls = [];                 // the Data API calls: "videos", "search"...
let live = false, restQueue = [], keySeen = [], keyInUrl = false;
const rest = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x');
  const what = url.pathname.replace('/youtube/v3/', '');
  calls.push(what);
  keySeen.push(req.headers['x-goog-api-key']);
  if (req.url.includes('KEY')) keyInUrl = true;
  const send = (status, json) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(JSON.stringify(json)); };
  if (what === 'channels') return send(200, url.searchParams.get('forHandle') === '@test' ? { items: [{ id: 'UC' + 'x'.repeat(22), contentDetails: { relatedPlaylists: { uploads: 'UUxyz' } } }] } : { items: [] });
  if (what === 'playlistItems') return send(200, { items: [{ contentDetails: { videoId: 'vidAAAAAAAA' } }, { contentDetails: { videoId: 'vidBBBBBBBB' } }] });
  if (what === 'videos') {
    const ids = (url.searchParams.get('id') || '').split(',');
    return send(200, { items: ids.map(id => (id === 'vidBBBBBBBB' && live) || id === 'vidCCCCCCCC'
      ? { id, snippet: { liveBroadcastContent: 'live' }, liveStreamingDetails: { activeLiveChatId: 'chat-' + id } }
      : { id, snippet: { liveBroadcastContent: 'none' } }) });
  }
  if (what === 'search') return send(200, { items: [] });
  if (what === 'liveChat/messages') {
    const next = restQueue.shift() || { status: 200, json: { items: [], nextPageToken: url.searchParams.get('pageToken') || 'P0', pollingIntervalMillis: 4000 } };
    next.sawToken = url.searchParams.get('pageToken');
    restQueue.last = next;
    return send(next.status, next.json);
  }
  send(404, { error: { message: 'no such thing' } });
});
let grpcQueue = [], grpcSeen = [];
const grpc = http2.createServer();
grpc.on('stream', (stream, headers) => {
  const chunks = [];
  stream.on('data', c => chunks.push(c));
  stream.on('end', () => {
    const body = Buffer.concat(chunks);
    const fields = pb.decode(body.subarray(5));
    const f = n => fields.filter(x => x[0] === n).map(x => (Buffer.isBuffer(x[1]) ? x[1].toString() : Number(x[1])));
    grpcSeen.push({ path: headers[':path'], key: headers['x-goog-api-key'], type: headers['content-type'], te: headers.te,
      chat: f(1)[0], token: f(99)[0], parts: f(100), framed: body.readUInt32BE(1) === body.length - 5 });
    const script = grpcQueue.shift();
    if (!script) { stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': '14', 'grpc-message': 'nothing%20scripted' }, { endStream: true }); return; }
    script(stream);
  });
});
const ok = (stream, parts, extra) => {
  stream.respond(Object.assign({ ':status': 200, 'content-type': 'application/grpc' }, extra || {}), { waitForTrailers: true });
  stream.on('wantTrailers', () => stream.sendTrailers({ 'grpc-status': '0' }));
  for (const p of parts) stream.write(p);
  stream.end();
};
const fail = (code, message) => stream => stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': String(code), 'grpc-message': encodeURIComponent(message) }, { endStream: true });

(async () => {
  await new Promise(r => rest.listen(0, '127.0.0.1', r));
  await new Promise(r => grpc.listen(0, '127.0.0.1', r));
  const settings = t => fs.writeFileSync(F('youtube.txt'), t);
  const reader = () => new Y.Reader({ out: F('out.tsv'), settings: F('youtube.txt'), state: F('state.json'), status: F('status.txt'), quiet: true,
    apiBase: 'http://127.0.0.1:' + rest.address().port, grpcBase: 'http://127.0.0.1:' + grpc.address().port, speed: 2000 });
  const status = () => fs.readFileSync(F('status.txt'), 'utf8').trim();

  // ---- the small parts
  {
    const f = pb.decode(Y.encodeRequest({ liveChatId: 'abc', pageToken: 'tok' }));
    const get = n => f.filter(x => x[0] === n).map(x => (Buffer.isBuffer(x[1]) ? x[1].toString() : Number(x[1])));
    check('request: chat id, token, parts', get(1)[0] === 'abc' && get(99)[0] === 'tok' && get(100).join() === 'snippet,authorDetails' && get(98)[0] === 200, f.length);
    const r = Y.decodeResponse(encResponse([{ id: 'm1', user: 'UCa', text: '!switchlocation', name: 'Ash', owner: true }, { id: 'm2', type: 4 }], 'T9', ''));
    check('response: token and items', r.nextPageToken === 'T9' && r.items.length === 2, r);
    check('response: a text message', r.items[0].type === 'text' && r.items[0].user === 'UCa' && r.items[0].text === '!switchlocation' && r.items[0].name === 'Ash' && r.items[0].owner && !r.items[0].mod, r.items[0]);
    check('response: the chat ended', r.items[1].type === 'ended');
    check('big field numbers survive', pb.decode(pb.str(100602, 'x'))[0][0] === 100602);
    const j = Y.fromJson({ nextPageToken: 'N', pollingIntervalMillis: 3000, items: [{ id: 'j1', snippet: { type: 'textMessageEvent', authorChannelId: 'UCb', publishedAt: '2026-11-24T10:00:00Z', textMessageDetails: { messageText: '!switch' } }, authorDetails: { displayName: 'B', isChatModerator: true } }] });
    check('json: the same shape', j.items[0].type === 'text' && j.items[0].user === 'UCb' && j.items[0].text === '!switch' && j.items[0].mod && j.pollMs === 3000, j);
    check('video ids', Y.videoId('https://www.youtube.com/watch?v=abcdefghijk&t=3') === 'abcdefghijk' && Y.videoId('https://youtu.be/abcdefghijk') === 'abcdefghijk'
      && Y.videoId('https://www.youtube.com/live/abcdefghijk?si=x') === 'abcdefghijk' && Y.videoId('abcdefghijk') === 'abcdefghijk' && Y.videoId('nope') === '');
    check('channels', Y.channelOf('@w0p_x').handle === '@w0p_x' && Y.channelOf('https://www.youtube.com/@some.name').handle === '@some.name' && Y.channelOf('UC' + 'a'.repeat(22)).id === 'UC' + 'a'.repeat(22) && !Y.channelOf('').handle);
    check('commands', Y.commandOf('!SwitchLocation') === 'switchlocation' && Y.commandOf('  !switch now pls') === 'switch' && Y.commandOf('hello !switch') === '' && Y.commandOf('!') === '' && Y.commandOf('!a;b') === '');
    check('a poll\'s option: just its number', Y.commandOf('2') === '2' && Y.commandOf(' 3 ') === '3' && Y.commandOf('!2') === '2' && Y.commandOf('22') === '' && Y.commandOf('2 please') === '' && Y.commandOf('0') === '');
    const p = Y.pacific(Date.UTC(2026, 10, 24, 20, 0, 5));
    check('the Pacific day', p.day === '2026-11-24' && p.left === 86400 - (12 * 3600 + 5), p);
  }

  // ---- no key yet, then no stream
  const R = reader();
  settings('# nothing yet\nchannel = @test\n');
  check('no key: waits', (await R.round()) === 15000 && status().includes('waiting for an API key') && calls.length === 0, status());
  settings('api_key = KEY\nchannel = @test\nswitch_votes = 5\n');
  let wait = await R.round();
  check('no stream: looks again in a minute', wait === 60000 && status().includes('no live stream'), status());
  check('finding it costs 3 units the first time', R.state.units === 3 && calls.join() === 'channels,playlistItems,videos', calls);
  await R.round();
  check('and 2 after (the channel is remembered)', R.state.units === 5 && calls.slice(3).join() === 'playlistItems,videos', calls);
  check('the key only ever in the header', keySeen.every(k => k === 'KEY') && !keyInUrl);

  // ---- the push feed
  live = true;
  const now = Date.now();
  const logs = [];
  R.log = line => logs.push(line);
  const originalNow = R.now;
  R.now = () => now;
  grpcQueue = [stream => ok(stream, [Y.frame(encResponse([
    { id: 'a1', user: 'UCone', text: '!switchlocation', at: iso(now - 12000), name: 'One\tTab' },
    { id: 'a2', user: 'UCtwo', text: 'just chatting' },
    { id: 'a3', user: 'UCold', text: '!switchlocation', at: iso(now - 10 * 60000) },
    { id: 'a1', user: 'UCone', text: '!switchlocation' },
  ], 'T1'))])];
  wait = await R.round();
  check('command age', logs.includes('!switchlocation from One Tab (sent 12 s ago)'), logs);
  check('normal close reports returned wait', logs.includes('Push feed closed normally after 0 s (1 answers) - next connection in ' + Math.round(wait / 1000) + ' s.'), logs);
  let L = lines();
  check('push feed: one command line', L.length === 1 && L[0].length === 5 && L[0][1] === 'UCone' && L[0][3] === 'switchlocation' && L[0][4] === 'One Tab' && L[0][2] === '', L);
  check('push feed: the time is now', Math.abs(Number(L[0] && L[0][0]) - now / 1000) < 30);
  check('push feed: spoken as gRPC', grpcSeen[0].path === '/youtube.api.v3.V3DataLiveChatMessageService/StreamList' && grpcSeen[0].type === 'application/grpc' && grpcSeen[0].te === 'trailers' && grpcSeen[0].framed && grpcSeen[0].key === 'KEY', grpcSeen[0]);
  check('push feed: the chat asked for', grpcSeen[0].chat === 'chat-vidBBBBBBBB' && grpcSeen[0].token === undefined && grpcSeen[0].parts.join() === 'snippet,authorDetails', grpcSeen[0]);
  check('push feed: 5 units a connection, the token kept', R.state.units === 5 + 2 + 5 && R.state.pageToken === 'T1' && wait >= 300, R.state);
  check('push feed: said in the status', status().includes('push feed'), status());
  // (the next connection goes on from the token; a message in two pieces; a compressed one)
  const big = Y.frame(encResponse([{ id: 'b0', text: 'hello', at: iso(now - 22000) }, { id: 'b1', user: 'UCtwo', text: '!Switch please', name: 'Two', owner: true, mod: true }], 'T2'));
  const zipped = zlib.gzipSync(encResponse([{ id: 'b2', at: iso(now - 15000), user: 'UCthree', text: '!switchlocation' }], 'T3'));
  const zhead = Buffer.alloc(5); zhead[0] = 1; zhead.writeUInt32BE(zipped.length, 1);
  grpcQueue = [stream => {
    stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-encoding': 'gzip' }, { waitForTrailers: true });
    stream.on('wantTrailers', () => stream.sendTrailers({ 'grpc-status': '0' }));
    stream.write(big.subarray(0, 7));
    setTimeout(() => { stream.write(big.subarray(7)); stream.write(Buffer.concat([zhead, zipped])); stream.end(); }, 30);
  }];
  await R.round();
  R.now = originalNow;
  const late = logs.filter(line => line.startsWith('Late message:'));
  check('largest delay in first late batch per connection', late.length === 2 &&
    late[0] === 'Late message: arrived 600 s after it was sent.' &&
    late[1] === 'Late message: arrived 22 s after it was sent.', late);
  L = lines();
  check('push feed: resumed from the token', grpcSeen[1].token === 'T1', grpcSeen[1]);
  check('push feed: a message in two pieces, flags', L.length === 3 && L[1][1] === 'UCtwo' && L[1][3] === 'switch' && L[1][2] === 'om', L);
  check('push feed: a compressed message', L[2] && L[2][1] === 'UCthree' && R.state.pageToken === 'T3', L[2]);
  // (the stream ends: its chat says so)
  grpcQueue = [stream => {
    stream.respond({ ':status': 200, 'content-type': 'application/grpc' });
    stream.write(Y.frame(encResponse([{ id: 'c1', type: 4 }], 'T4')));   // (and the connection left open)
  }];
  wait = await R.round();
  check('chat ended: looks for the next stream', R.chat === null && wait === 30000 && R.state.pageToken === '', R.state);

  // ---- the push feed failing: asking instead
  grpcQueue = [fail(12, 'Method not found'), fail(12, 'Method not found'), fail(14, 'unavailable')];
  await R.round(); await R.round();
  check('two failures: still the push feed', R.mode === 'stream' && R.streamFails === 2, R.streamFails);
  await R.round();
  check('three: asking instead', R.mode === 'poll');
  restQueue = [{ status: 200, json: { nextPageToken: 'P1', pollingIntervalMillis: 4000, items: [
    { id: 'd1', snippet: { type: 'textMessageEvent', authorChannelId: 'UCfour', publishedAt: iso(Date.now()), textMessageDetails: { messageText: '!switchlocation' } }, authorDetails: { displayName: 'Four' } },
    { id: 'd2', snippet: { type: 'textMessageEvent', authorChannelId: 'UCfive', publishedAt: iso(Date.now()), displayMessage: 'hi' }, authorDetails: {} }] } }];
  const before = R.state.units;
  wait = await R.round();
  L = lines();
  check('asking: the command line', L.length === 4 && L[3][1] === 'UCfour' && L[3][3] === 'switchlocation' && L[3][4] === 'Four', L);
  check('asking: 5 units, spaced to last the day', R.state.units === before + 5 && wait >= 4000 && wait >= R.pace(5) - 1000, wait);
  check('asking: said in the status', status().includes('asking every'), status());
  await R.round();
  check('asking: goes on from the token', restQueue.last && restQueue.last.sawToken === 'P1', restQueue.last && restQueue.last.sawToken);
  restQueue = [{ status: 403, json: { error: { message: 'The live chat is no longer live.', errors: [{ reason: 'liveChatEnded' }] } } }];
  wait = await R.round();
  check('asking: the chat ended', R.chat === null && wait === 30000);
  R.pollUntil = 0;
  grpcQueue = [stream => ok(stream, [Y.frame(encResponse([], 'T5'))])];
  await R.round();
  check('later: the push feed again', R.mode === 'stream' && R.state.pageToken === 'T5', R.mode);

  // ---- the day's allowance
  restQueue = [{ status: 403, json: { error: { message: 'quota', errors: [{ reason: 'quotaExceeded' }] } } }];
  settings('api_key = KEY\nchannel = @test\nfeed = poll\n');
  await R.round();
  check('allowance used up: marked', R.left() <= 0 && status().includes('used up'), status());
  const n = calls.length;
  wait = await R.round();
  check('and nothing asked till the new day', calls.length === n && wait > 0 && wait <= 10 * 60000, wait);
  check('kept through a restart', reader().state.units === R.state.units);
  const fresh = reader();
  fresh.state.day = '2000-01-01';
  check('a new day starts at 0', fresh.left() === 9000, fresh.left());
  check('the pace lasts the day', Math.abs(fresh.pace(5) - Y.pacific(Date.now()).left * 1000 / 1800) < 2000, fresh.pace(5));

  // ---- a stream given by its link (an unlisted test stream)
  const M = reader();
  M.state.day = ''; M.state.units = 0;
  settings('api_key = KEY\nvideo = https://youtu.be/vidCCCCCCCC\n');
  grpcQueue = [stream => ok(stream, [Y.frame(encResponse([{ id: 'e1', user: 'UCme', text: '!switchlocation', name: 'Me', owner: true }], 'T6'))])];
  const c0 = calls.length;
  await M.round();
  L = lines();
  check('by its link: only the video looked up', calls.slice(c0).join() === 'videos' && M.chat && M.chat.liveChatId === 'chat-vidCCCCCCCC', calls.slice(c0));
  check('by its link: the owner\'s command', L[L.length - 1][1] === 'UCme' && L[L.length - 1][2] === 'o', L[L.length - 1]);
  settings('api_key = KEY\nvideo = vidAAAAAAAA\n');
  wait = await M.round();
  check('a video that isn\'t live', M.chat === null && status().includes('no live chat right now'), status());

  M.handle({ items: [{ type: 'text', id: 'name1', user: 'UCtest', name: 'Viewer',
    text: ' !NickName  Dan\tiel\n\x01 ' + 'x'.repeat(50) }] });
  const entry = lines().pop();
  check('name argument', entry.length === 6 && entry[3] === 'nickname' && entry[4] === 'Viewer' &&
    entry[5] === 'Daniel ' + 'x'.repeat(50), entry);

  // Normal push closes with a fixed clock and ten-second connections.
  const B = reader();
  let clock = Date.parse('2026-01-10T08:00:00Z');
  B.now = () => clock;
  B.wanted = 'vidBBBBBBBB|';
  B.chat = { videoId: 'vidBBBBBBBB', liveChatId: 'burst' };
  B.streamOnce = async () => { B.spend(5); return { ok: true, lasted: 10000, got: 1 }; };
  const events = [];
  B.log = line => events.push(line);
  settings('api_key = KEY\nvideo = vidBBBBBBBB\ndaily_units = 3000\n');
  const quiet = await B.round();
  check('quiet subtracts connection time', quiet === B.pace(5) - 10000 && quiet > 300, quiet);
  B.handle({ items: [{ type: 'text', id: 'hello', text: 'hello', at: clock }] });
  check('ordinary chat starts a burst', await B.round() === 300);
  clock += 179999;
  check('burst lasts three minutes', await B.round() === 300);
  clock++;
  wait = await B.round();
  check('quiet pace recovers burst spending', wait === B.pace(5) - 10000 && wait > quiet, wait);
  await B.round();
  check('burst transitions logged once', events.filter(s => s.startsWith('Chat is active')).length === 1 &&
    events.filter(s => s.startsWith('Chat quiet again')).length === 1, events);
  B.state.units = 2691;
  B.handle({ items: [{ type: 'text', id: 'again', text: 'hi', at: clock }] });
  wait = await B.round();
  check('304 units cannot fund another burst call', B.left() === 304 && wait === B.pace(5) - 10000, wait);
  clock += 180000;
  settings('api_key = KEY\nvideo = vidBBBBBBBB\ndaily_units = 60000\nproject_units = 60000\n');
  check('large budget listens without a break', await B.round() === 300);

  // Nightbot's signal: a real call to the port, then the pace with and without it.
  const W = reader();
  let at = Date.parse('2026-01-10T08:00:00Z');
  const heard = [];
  W.now = () => at;
  W.log = line => heard.push(line);
  W.wanted = 'vidBBBBBBBB|';
  W.chat = { videoId: 'vidBBBBBBBB', liveChatId: 'wake' };
  let next = [];
  W.streamOnce = async () => { W.spend(5); W.handle({ items: next }); next = []; at += 10000; return { ok: true, lasted: 10000, got: 1 }; };
  settings('api_key = KEY\nvideo = vidBBBBBBBB\ndaily_units = 6500\nwake_port = 18787\n');
  await W.round();
  const call = (p, headers) => new Promise(r => http.get({ port: 18787, path: p, headers }, x => { let b = ''; x.on('data', d => { b += d; }); x.on('end', () => r(x.statusCode + '|' + b)); }));
  check('signal: strangers get nothing', await call('/chat', {}) === '404|' && await call('/', { 'nightbot-user': 'x' }) === '404|' && !W.wakePending);
  check('signal: an empty page for Nightbot', await call('/chat', { 'nightbot-user': 'x' }) === '200|' && W.wakePending && W.state.signals);
  W.wakePending = false;
  next = [{ type: 'text', id: 'w1', user: 'UCw', text: '!target', at }];
  wait = await W.round();
  check('signal: a command starts no burst, 4 minutes between looks', wait === 230000, wait);
  at += 20000;
  await W.round();
  check('signal: kept after a signalled command', W.state.signals === true);
  at += 100000;
  next = [{ type: 'text', id: 'w2', user: 'UCw', text: '!speed', at }];
  await W.round(); at += 20000; await W.round();
  check('signal: other bots\' commands don\'t count', W.state.signals === true);
  next = [{ type: 'text', id: 'w3', user: 'UCw', text: '!switchlocation', at }];
  W.wakeAt = at;
  check('signal: a vote is listened to', await W.round() === 300);
  at += 200000;
  next = [{ type: 'text', id: 'w4', user: 'UCw', text: '!target', at }];
  await W.round(); at += 20000; wait = await W.round();
  check('signal: gone, the old pace is back', W.state.signals === false && wait === 300, wait);
  // The loop itself: woken from its wait at once; empty signals soon ignored.
  W.o.speed = 1; W.now = () => Date.now(); W.lastActivity = 0; W.voteUntil = 0; W.commandAt = 0; W.unsignalled = 0;
  let rounds = 0;
  W.round = async () => { rounds++; return 60000; };
  W.run();
  await new Promise(r => setTimeout(r, 50));
  for (let i = 0; i < 8; i++) { W.wake(); await new Promise(r => setTimeout(r, 150)); }
  check('signal: wakes the loop, five empty ones and it stops', rounds === 6 && heard.some(l => l.startsWith('Signals without')), rounds);
  // Waiting, and Nightbot gone: noticed 15 s after the command, not at the next look.
  rounds = 0; W.wakeEmpty = 0; W.wakePending = false; W.state.signals = true; W.wakeAt = Date.now() - 60000;
  W.stop = true; await new Promise(r => setTimeout(r, 150)); W.stop = false; W.run();
  await new Promise(r => setTimeout(r, 50));
  W.unsignalled = Date.now() - 14500;
  await new Promise(r => setTimeout(r, 300));
  const early = rounds;
  await new Promise(r => setTimeout(r, 1900));
  check('signal: gone, noticed while waiting', early === 1 && rounds === 2 && W.state.signals === false, [early, rounds]);
  W.stop = true; W.server.close();

  const uploads = path.join(fs.mkdtempSync(F('quota-')), 'youtube_uploads.json');
  const Q = reader();
  Q.o.out = path.join(path.dirname(uploads), 'chat.log');
  Q.settings = { daily_units: 3000 };
  Q.today();
  for (const [units, expected] of [[1809, 3000], [8500, 1500], [10500, 0]]) {
    fs.writeFileSync(uploads, JSON.stringify({ day: Q.state.day, units }));
    check('reader budget after ' + units + ' upload units', Q.budget() === expected);
  }
  Q.settings.project_units = 60000;
  check('extended project quota leaves the full reader share', Q.budget() === 3000);

  rest.close(); grpc.close();
  if (fails.length) { console.log('FAILED (' + fails.length + ' of ' + checks + '):\n  ' + fails.join('\n  ')); process.exit(1); }
  console.log('OK ' + checks + ' checks');
  process.exit(0);
})().catch(e => { console.log('FAILED: ' + (e && e.stack || e)); process.exit(1); });

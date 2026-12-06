
// ================= part B: friends, head-to-head, feed, achievements, profiles, leaderboard =================
async function addFriend(){
  const u = val('fu').trim(); if (!u) return;
  const r = await rpc('friend_request', {p_username: u});
  if (r) toast(r === 'accepted' ? 'You are now friends!' : 'Friend request sent.');
  AT.fr = 0; await ensureExtras();
}
const friendAnswer = async (id, yes) => { await rpc('friend_respond', {p_id: id, p_accept: yes}, yes ? 'Friend added!' : 'Request declined.'); AT.fr = 0; await ensureExtras(); };
const friendRemove = async u => { if (!confirm('Remove ' + u + '?')) return; await rpc('friend_remove', {p_username: u}, 'Removed.'); closeModal(); AT.fr = 0; await ensureExtras(); };
const friendCard = f => {
  const c = CO[f.username] || {}, bn = itemById(c.banner);
  return `<div class="lbr fcard${bn ? '' : ' plain'}" role="button" tabindex="0" data-u="${esc(f.username)}" onclick="friendMenu(this.dataset.u)" onkeydown="if(event.key==='Enter')friendMenu(this.dataset.u)"${bn ? ` style="${esc(bannerStyle(bn))}"` : ''}>
    <span class="fav">${avatar(f.username, 44)}</span><span>${nm(f.username, 34, true)}${titleChips(f.username)}${f.show_activity === false ? '<div class="mut" style="font-size:12px">activity hidden from others</div>' : ''}</span><span class="val">Options ▸</span></div>`;
};
function friendMenu(u){
  const myT = (TN || []).filter(t => t.is_host && t.status === 'open'), mySv = (SV || []).filter(g => g.is_host && g.status === 'open');
  const items = k => SHOP.filter(x => x.kind === k).map(x => `<option value="${esc(x.id)}">${esc(x.name)} · ${x.price}</option>`).join('');
  openModal(`<div class="fmh">${avatar(u, 64)}<div><div style="font-size:20px;font-weight:700">${nm(u, 34)}</div>${titleChips(u)}</div></div>
    <div class="acts">
      <a class="btn g" href="#/user/${encodeURIComponent(u)}" onclick="closeModal()">View profile and stats</a>
      <div class="act"><b>Send tokens</b><div class="row"><input id="fm_t" type="number" min="1" max="500" placeholder="1 to 500"><button data-u="${esc(u)}" onclick="fmGiftTokens(this.dataset.u)">Send</button></div></div>
      <div class="act"><b>Gift a banner or icon</b><div class="row"><select id="fm_k" onchange="fmKind()"><option value="banner">Banner</option><option value="icon">Icon</option></select><select id="fm_bi">${items('banner')}</select><select id="fm_ii" style="display:none">${items('icon')}</select><button data-u="${esc(u)}" onclick="fmGiftItem(this.dataset.u)">Gift</button></div></div>
      <div class="act"><b>Challenge to a Head-to-Head</b><div class="stack"><input id="fm_hm" list="fm_hml" placeholder="Type or pick a market">${mkList('fm_hml', openMk())}<div class="row"><select id="fm_hs"><option value="yes">I take YES</option><option value="no">I take NO</option></select><input id="fm_hk" type="number" min="10" placeholder="Stake" style="width:110px"><button data-u="${esc(u)}" onclick="fmH2H(this.dataset.u)">Challenge</button></div></div></div>
      ${TEAM && TEAM.team ? `<div class="act"><b>Invite to ${esc(TEAM.team.name)}</b><div class="row"><button data-u="${esc(u)}" onclick="fmTeam(this.dataset.u)">Send team invite</button></div></div>` : ''}
      ${myT.length ? `<div class="act"><b>Invite to a tournament</b><div class="row"><select id="fm_tn">${myT.map(t => `<option value="${t.id}">${esc(t.name)}</option>`).join('')}</select><button data-u="${esc(u)}" onclick="fmTourney(this.dataset.u)">Invite</button></div></div>` : ''}
      ${mySv.length ? `<div class="act"><b>Invite to a Survivor game</b><div class="row"><select id="fm_sv">${mySv.map(t => `<option value="${t.id}">${esc(t.name)}</option>`).join('')}</select><button data-u="${esc(u)}" onclick="fmSurvivor(this.dataset.u)">Invite</button></div></div>` : ''}
      <button class="g" data-u="${esc(u)}" onclick="friendRemove(this.dataset.u)">Remove friend</button></div>`);
}
const fmKind = () => { const k = val('fm_k'); document.getElementById('fm_bi').style.display = k === 'banner' ? '' : 'none'; document.getElementById('fm_ii').style.display = k === 'icon' ? '' : 'none'; };
async function fmGiftTokens(u){ await rpc('send_gift', {p_username: u, p_kind: 'tokens', p_amount: +val('fm_t')}, 'Gift sent!'); AT.frx = 0; await ensureExtras(); }
async function fmGiftItem(u){ const k = val('fm_k'); await rpc('send_gift', {p_username: u, p_kind: k, p_item: val(k === 'banner' ? 'fm_bi' : 'fm_ii')}, 'Gift sent!'); AT.frx = 0; await ensureExtras(); }
async function fmH2H(u){
  const m = mkFind(val('fm_hm')); if (!m) return toast('Pick a market from the list.');
  const r = await rpc('h2h_create', {p_username: u, p_market: m.id, p_side: val('fm_hs'), p_stake: +val('fm_hk')}, 'Invite sent. Your stake is held until they answer.');
  if (r !== undefined) closeModal(); AT.h2h = 0;
}
const fmTeam = async u => { await rpc('team_invite', {p_username: u}, 'Team invite sent.'); };
const fmTourney = async u => { await rpc('tournament_invite_user', {p_id: +val('fm_tn'), p_username: u}, 'Tournament invite sent.'); };
const fmSurvivor = async u => { await rpc('survivor_invite_user', {p_id: +val('fm_sv'), p_username: u}, 'Survivor invite sent.'); };
function pgFriends(){
  const fr = frs('friend'), inc = frs('incoming'), out = frs('outgoing');
  const small = (list, btns) => `<div class="stack">${list.map(f => `<div class="row sp"><span>${nm(f.username, 28)}</span><span>${btns(f)}</span></div>`).join('')}</div>`;
  const tr = FRX.trades.length ? `<div class="scroll"><table><tr><th>Time</th><th>Friend</th><th>Action</th><th>Market</th><th>Tokens</th></tr>${FRX.trades.map(t => `<tr><td>${when(t.ts)}</td><td>${nm(t.username, 22)}</td><td>${t.kind === 'buy' ? 'Bought' : 'Cashed out'} ${String(t.side || '').toUpperCase()}</td><td><a href="#/market/${t.market_id}">${esc(t.question)}</a></td><td>${(+t.tokens).toFixed(0)}</td></tr>`).join('')}</table></div>` : '<p class="mut">No trades from your friends yet.</p>';
  const gl = FRX.gifts.length ? `<table>${FRX.gifts.map(g => `<tr><td>${when(g.created_at)}</td><td>${g.direction === 'received' ? nm(g.username, 22) + ' sent you' : 'You sent ' + nm(g.username, 22)}</td><td>${g.kind === 'tokens' ? Math.round(g.amount) + ' tokens' : esc(g.item_name || g.kind)}</td></tr>`).join('')}</table>` : '<p class="mut">No gifts yet.</p>';
  return `<h1>Friends</h1>
  <div class="fl"><div class="card"><b>Add a friend</b><div class="row"><input id="fu" placeholder="Their username" maxlength="40" onkeydown="if(event.key==='Enter')addFriend()"><button onclick="addFriend()">Send request</button></div>
    ${out.length ? `<p class="mut" style="margin:14px 0 6px">Waiting for an answer</p>${small(out, f => `<button class="g" data-u="${esc(f.username)}" onclick="friendRemove(this.dataset.u)">Cancel</button>`)}` : ''}</div>
  ${inc.length ? `<div class="card"><b>Friend requests</b>${small(inc, f => `<button class="y" onclick="friendAnswer(${f.id},true)">Accept</button> <button class="g" onclick="friendAnswer(${f.id},false)">Decline</button>`)}</div>` : ''}</div>
  <div class="card"><b>Your friends (${fr.length})</b><p class="mut">Tap a friend to send gifts, challenge them, or invite them to your team and tournaments.</p>${fr.length ? `<div class="flist">${fr.map(friendCard).join('')}</div>` : '<p class="mut">No friends yet. Send a request above.</p>'}</div>
  <div class="card"><b>Friends' trades</b><p class="mut">Friends always see each other's trades, even if activity is hidden from everyone else.</p>${tr}</div>
  <div class="card"><b>Gifts</b>${gl}</div>`;
}

async function h2hSend(){
  const m = mkFind(val('hm')); if (!m) return toast('Pick a market from the list.');
  await rpc('h2h_create', {p_username: val('hu'), p_market: m.id, p_side: val('hs'), p_stake: +val('hk')}, 'Invite sent. Your stake is held until it is answered.');
  AT.h2h = 0; await ensureExtras();
}
const h2hAnswer = async (id, yes) => { const r = await rpc('h2h_respond', {p_id: id, p_accept: yes}); if (r) toast(r); AT.h2h = 0; await ensureExtras(); };
const h2hCancel = async id => { await rpc('h2h_cancel', {p_id: id}, 'Invite cancelled. Your stake was returned.'); AT.h2h = 0; await ensureExtras(); };
function pgH2H(){
  const held = new Set((P || []).filter(p => +p.shares > 0).map(p => p.market_id));
  const mq = h => `<a href="#/market/${h.market_id}">${esc(h.question)}</a>`;
  const incoming = H2H.filter(h => h.status === 'pending' && h.role === 'opponent'), outgoing = H2H.filter(h => h.status === 'pending' && h.role === 'challenger');
  const active = H2H.filter(h => h.status === 'active'), done = H2H.filter(h => !['pending', 'active'].includes(h.status));
  const won = done.filter(h => h.status === 'resolved' && h.winner === me.username).length, lost = done.filter(h => h.status === 'resolved' && h.winner !== me.username).length;
  const row = (h, extra) => `<tr><td>${mq(h)}<div class="mut">vs ${nm(h.other, 22)} · you ${h.my_side.toUpperCase()} · ${(+h.stake).toFixed(0)} tokens each${h.status === 'pending' ? ' · expires ' + when(h.expires_at) : ''}</div></td><td style="text-align:right">${extra}</td></tr>`;
  const res = h => h.status === 'resolved' ? (h.winner === me.username ? `<span class="chip">WON +${(+h.payout - +h.stake).toFixed(0)}</span>` : `<span class="chip">LOST -${(+h.stake).toFixed(0)}</span>`) : `<span class="chip">${h.status}</span>`;
  const sect = (title, list, f, empty) => `<div class="card"><b>${title}</b>${list.length ? `<table>${list.map(f).join('')}</table>` : `<p class="mut">${empty}</p>`}</div>`;
  return `<h1>Head-to-Head</h1><p class="mut">Both players put the same stake on one market and take opposite sides. Neither can cash out until it resolves. The winner gets their stake plus <b>2x</b> their profit. Your record: <b>${won}W - ${lost}L</b></p>
  <div class="card"><b>Challenge someone</b><div class="stack" style="margin-top:12px">
    <div><label class="mut">Opponent</label><input id="hu" list="hfl" placeholder="Username (friends suggested)" autocomplete="off"><datalist id="hfl">${frs('friend').map(f => `<option value="${esc(f.username)}"></option>`).join('')}</datalist></div>
    <div><label class="mut">Market</label><input id="hm" list="hml" placeholder="Type to search, or pick from the list" autocomplete="off">${mkList('hml', openMk().filter(m => !held.has(m.id)))}</div>
    <div class="row"><select id="hs"><option value="yes">I take YES</option><option value="no">I take NO</option></select><input id="hk" type="number" min="10" step="1" placeholder="Stake each (min 10)" style="width:190px"><button onclick="h2hSend()">Send invite</button></div></div>
    <p class="mut">Your stake is held until they answer (invites expire after 24 hours). You can't challenge on a market you already hold.</p></div>
  <div class="fl">${sect('Invites for you', incoming, h => row(h, `<button class="y" onclick="h2hAnswer(${h.id},true)">Accept</button> <button class="g" onclick="h2hAnswer(${h.id},false)">Decline</button>`), 'No invites waiting.')}
  ${sect('Invites you sent', outgoing, h => row(h, `<button class="g" onclick="h2hCancel(${h.id})">Cancel</button>`), 'No pending invites.')}</div>
  ${sect('Locked in', active, h => row(h, '<span class="chip">LOCKED</span>'), 'Nothing active.')}
  ${sect('History', done, h => row(h, res(h)), 'No finished Head-to-Heads yet.')}`;
}

const RX = {fire: '🔥', clap: '👏', wow: '😮', laugh: '😂', skull: '💀'};
const FKIND = {market: 'target', tournament: 'trophy', survivor: 'leaf', achievement: 'medal', title: 'crown', poll: 'poll', team: 'users', exchange: 'exchange', trade: 'chart', season: 'sun'};
async function feedReact(id, k){ await rpc('feed_react', {p_event: id, p_emoji: k}); AT.feed = 0; await ensureExtras(); }
async function feedToggle(id){ if (FEEDC[id]) { delete FEEDC[id]; render(); return; } const {data} = await sb.rpc('feed_comments_list', {p_event: id}); FEEDC[id] = data || []; render(); }
async function feedSend(id){ const b = val('fc' + id).trim(); if (!b) return; await rpc('feed_comment', {p_event: id, p_body: b}); const {data} = await sb.rpc('feed_comments_list', {p_event: id}); FEEDC[id] = data || []; AT.feed = 0; await ensureExtras(); }
function pgFeed(){
  const ev = e => `<div class="fev${e.big ? ' big' : ''}"><div class="fei">${badgeSvg({id: 'f' + e.kind, name: e.kind, tier: e.big ? 4 : 2, glyph: FKIND[e.kind] || 'star', color: '#fbbf24'}, e.big ? 52 : 38)}</div>
    <div class="feb"><div>${e.actor ? nm(e.actor, 26) + ' ' : ''}<span>${esc(e.text)}</span></div><div class="mut" style="font-size:12px">${when(e.created_at)}</div>
    <div class="rxs">${Object.keys(RX).map(k => `<button class="rx${(e.mine || []).includes(k) ? ' on' : ''}" onclick="feedReact(${e.id},'${k}')">${RX[k]} ${(e.reactions || {})[k] || ''}</button>`).join('')}<button class="rx" onclick="feedToggle(${e.id})">Comments ${e.comments || ''}</button></div>
    ${FEEDC[e.id] ? `<div class="cms">${FEEDC[e.id].map(c => `<div><b>${nm(c.username, 20, true)}</b> ${esc(c.body)}</div>`).join('') || '<div class="mut">No comments yet.</div>'}<div class="row"><input id="fc${e.id}" placeholder="Add a comment" maxlength="300" onkeydown="if(event.key==='Enter')feedSend(${e.id})"><button onclick="feedSend(${e.id})">Post</button></div></div>` : ''}</div></div>`;
  return `<h1>Activity</h1><div class="fl2"><div>${FEED.length ? FEED.map(ev).join('') : '<p class="mut">Nothing yet. Resolve a market, win a tournament or earn an achievement and it shows up here.</p>'}</div>
  <div class="card"><b>Friends' latest trades</b>${FRX.trades.length ? `<div class="stack">${FRX.trades.slice(0, 14).map(t => `<div style="font-size:13px">${nm(t.username, 20, true)} ${t.kind === 'buy' ? 'bought' : 'cashed out'} ${String(t.side || '').toUpperCase()}<br><a href="#/market/${t.market_id}">${esc(t.question)}</a></div>`).join('')}</div>` : '<p class="mut">Add friends to see their trades here.</p>'}</div></div>`;
}

let EQ = null;
function pgAchievements(){
  if (!ACH) return '<p class="mut">Loading...</p>';
  if (EQ === null) EQ = (ACH.equipped || []).slice();
  const cat = ACH.catalog || [], users = cat.filter(a => a.scope === 'user'), teamA = cat.filter(a => a.scope === 'team');
  const earned = users.filter(a => a.earned_at).length;
  const card = (a, equip) => { const e = !!a.earned_at, p = Math.min(1, a.progress / a.threshold);
    return `<div class="acard${e ? ' got' : ''}${equip && EQ.includes(a.id) ? ' eq' : ''}"${equip && e ? ` role="button" tabindex="0" onclick="toggleEq('${a.id}')"` : ''}>${badgeSvg(a, 64, !e)}<div><b>${esc(a.name)}</b><div class="mut" style="font-size:12px">${esc(a.descr)}</div><div class="pbar"><i style="width:${Math.round(p * 100)}%"></i></div><div class="mut" style="font-size:11px">${e ? 'Earned ' + new Date(a.earned_at).toLocaleDateString() : Math.min(Math.round(a.progress * 100) / 100, a.threshold) + ' / ' + a.threshold} · ${TIERN[a.tier]} · +${a.reward} tokens</div></div></div>`; };
  return `<h1>Achievements</h1><p class="mut">${earned} of ${users.length} earned. Tap up to 3 earned badges to show them on your banner, the leaderboard and everywhere your name appears.</p>
  <div class="card"><b>On your banner</b><div class="eqrow">${[0, 1, 2].map(i => EQ[i] ? badgeSvg(ACHC[EQ[i]], 64) : '<div class="eqempty">empty</div>').join('')}<button onclick="saveEq()">Save showcase</button></div></div>
  <div class="agrid">${users.map(a => card(a, true)).join('')}</div>
  ${teamA.length ? `<h2 style="margin-top:26px">Team achievements</h2>${TEAM && TEAM.team ? '' : '<p class="mut">Join a team to unlock these together.</p>'}<div class="agrid">${teamA.map(a => card(a, false)).join('')}</div>` : ''}`;
}
function toggleEq(id){ EQ = EQ || []; const i = EQ.indexOf(id); if (i >= 0) EQ.splice(i, 1); else if (EQ.length < 3) EQ.push(id); else return toast('You can show up to 3 badges.'); render(); }
async function saveEq(){ await rpc('equip_badges', {p_ids: EQ || []}, 'Badges updated!'); EQ = null; AT.ach = 0; bust(true); await load(); }

async function ensureProfileStats(u){ if (PST[u] === undefined) { PST[u] = null; const {data} = await sb.rpc('profile_stats', {p_username: u}); PST[u] = data || {hidden: true}; render(); } }
function profileExtra(u){
  const d = PST[u]; if (!d) return '<div class="card"><p class="mut">Loading career stats...</p></div>';
  if (d.hidden) return '';
  const s = d.stats, f = (x, n = 0) => (+x).toFixed(n), line = (k, v) => `<tr><td class="mut">${k}</td><td style="text-align:right"><b>${v}</b></td></tr>`;
  const ach = (d.achievements || []).map(id => ACHC[id]).filter(Boolean);
  return `<div class="card"><b>Career</b><div class="pgrid"><table>${line('Career profit', (d.career_profit >= 0 ? '+' : '') + f(d.career_profit) + ' tokens')}${line('Career return', (d.career_return_pct >= 0 ? '+' : '') + f(d.career_return_pct, 1) + '%')}${line('Trades', s.trades)}${line('Win rate', s.win_rate ? f(s.win_rate) + '%' : 'n/a')}${line('Right / wrong', s.wins + ' / ' + s.losses)}${line('Biggest winning trade', d.biggest_win ? '+' + f(d.biggest_win.profit) : 'n/a')}${line('Biggest comeback', f(s.comeback) + '%')}</table>
  <table>${line('Tournament wins', s.tourney_wins + ' (' + s.tourney_played + ' played)')}${line('Head-to-Head', s.h2h_wins + 'W - ' + d.h2h_losses + 'L')}${line('Survivor wins', s.survivor_wins)}${line('Current streak', s.streak + ' days')}${line('Hot streak', s.hot_streak + ' days')}${line('Contrarian wins', s.contrarian)}${line('Longshot wins', s.longshot_wins)}${line('Friends', s.friends)}${line('Team', d.team ? esc(d.team) : 'none')}</table></div>
  ${(d.titles || []).length ? `<p>${d.titles.slice(0, 6).map(t => `<span class="ttl">${esc(TITLES[t.title] || t.title)}${t.weeks > 1 ? ' ×' + t.weeks : ''}</span>`).join('')}</p>` : ''}
  ${d.biggest_win ? `<p class="mut">Best call: ${esc(d.biggest_win.question)}</p>` : ''}</div>
  <div class="card"><b>Achievements (${ach.length})</b><div class="bwall">${ach.length ? ach.map(a => badgeSvg(a, 52)).join('') : '<span class="mut">None yet.</span>'}</div></div>`;
}
function pgUserX(u){
  const name = decodeURIComponent(u || ''), fr = isFriend(name);
  const act = name && me && name !== me.username ? `<div class="card split"><span>${fr ? 'You are friends.' : 'Not friends yet.'}</span>${fr ? `<button data-u="${esc(name)}" onclick="friendMenu(this.dataset.u)">Friend options</button>` : `<button data-u="${esc(name)}" onclick="fpAdd(this.dataset.u)">Add friend</button>`}</div>` : '';
  return pgUser(u) + act + profileExtra(name);
}
async function fpAdd(u){ const r = await rpc('friend_request', {p_username: u}); if (r) toast(r === 'accepted' ? 'You are now friends!' : 'Friend request sent.'); AT.fr = 0; await ensureExtras(); }

function pgTeamBoard(){
  return `<div class="card"><p class="mut">Teams pool their balances. Every member's public score is the team's total divided by the number of members.</p>${TBOARD.length ? `<div class="lbl">${TBOARD.map((t, i) => `<div class="lbr${TEAM && TEAM.team && TEAM.team.id === t.id ? ' mine' : ''}"><span class="rank r${i < 3 ? i + 1 : 0}">${i + 1}</span><span><b>${esc(t.name)}</b><div class="mut" style="font-size:12px">${t.members} member${t.members === 1 ? '' : 's'}: ${t.names.map(esc).join(', ')} · ${t.achievements} achievements</div></span><span class="val">${(+t.avg).toFixed(0)}<div class="mut" style="font-size:11px">total ${(+t.total).toFixed(0)}</div></span></div>`).join('')}</div>` : '<p class="mut">No teams yet.</p>'}</div>`;
}
let LBTAB = 'players';
const pgLeaderboard = () => `<div class="tabs"><button class="${LBTAB === 'players' ? 'on' : 'g'}" onclick="LBTAB='players';render()">Players</button><button class="${LBTAB === 'teams' ? 'on' : 'g'}" onclick="LBTAB='teams';render()">Teams</button></div>` + (LBTAB === 'teams' ? '<h1>Team leaderboard</h1>' + pgTeamBoard() : pgBoard());

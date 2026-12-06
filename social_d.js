
// ================= part D: teams, polls, exchange =================
const teamDone = async () => { AT.team = 0; AT.tboard = 0; await ensureExtras(); };
async function teamCreate(){ await rpc('team_create', {p_name: val('tmn'), p_pct: +val('tmp')}, 'Team created!'); await teamDone(); }
async function teamInviteSend(){ const u = val('tmi').trim(); if (!u) return; await rpc('team_invite', {p_username: u}, 'Invite sent.'); await teamDone(); }
async function teamAnswer(id, yes){ await rpc('team_invite_respond', {p_id: id, p_accept: yes, p_pct: +val('tip' + id) || 0}, yes ? 'Welcome to the team!' : 'Declined.'); await teamDone(); }
async function teamContribute(){ await rpc('team_contribute', {p_amount: +val('tmc')}, 'Added to the pool.'); await teamDone(); }
async function teamLeave(){ if (!confirm('Leave the team? You get back your share of the pool cash.')) return; await rpc('team_leave', {}, 'You left the team.'); await teamDone(); }
async function teamKick(u){ if (!confirm('Remove ' + u + '?')) return; await rpc('team_kick', {p_username: u}, 'Removed.'); await teamDone(); }
async function teamTrade(market, side, action){ await rpc('team_trade', {p_market: market, p_side: side, p_tokens: action === 'buy' ? +val('tt_' + market) : 0, p_action: action}, action === 'buy' ? 'The team bought in.' : 'The team cashed out.'); await teamDone(); }
let TQ = '';
function teamMarkets(){
  let list = openMk(); const q = TQ.toLowerCase(); if (q) list = list.filter(m => m.question.toLowerCase().includes(q));
  return list.slice(0, 30).map(m => `<div class="arow"><div class="aq">${esc(m.question)}</div><div class="ap2"><span class="chip">YES ${(py(m) * 100).toFixed(0)}%</span><span class="chip">NO ${((1 - py(m)) * 100).toFixed(0)}%</span></div><div class="row"><input id="tt_${m.id}" type="number" min="10" placeholder="Tokens" style="width:90px"><button onclick="teamTrade(${m.id},'yes','buy')">Buy YES</button><button class="g" onclick="teamTrade(${m.id},'no','buy')">Buy NO</button></div></div>`).join('') || '<p class="mut">No matching markets.</p>';
}
const teamFilter = () => { const el = document.getElementById('tmlist'); if (el) el.innerHTML = teamMarkets(); };
function pgTeams(){
  if (!TEAM) return '<p class="mut">Loading...</p>';
  const tinv = TN.filter(t => t.invited && !t.joined && t.entrants === 'team' && t.status === 'open');
  if (!TEAM.team) {
    return `<h1>Teams</h1><p class="mut">A team is permanent. Members share a trading pool, and every member's public score becomes the team total divided by the number of members. There's no size limit.</p>
    <div class="fl"><div class="card"><b>Start a team</b><div class="stack" style="margin-top:12px"><input id="tmn" placeholder="Team name" maxlength="24"><label class="mut">Share <b id="tmpl">33</b>% of my balance with the pool<input id="tmp" type="range" min="0" max="100" value="33" oninput="document.getElementById('tmpl').textContent=this.value"></label><button onclick="teamCreate()">Create team</button></div></div>
    ${(TEAM.invites || []).length ? `<div class="card"><b>Team invites</b><div class="stack">${TEAM.invites.map(i => `<div><b>${esc(i.team)}</b> <span class="mut">${i.members} members, invited by ${esc(i.by || '?')}</span><div class="row"><input id="tip${i.id}" type="number" min="0" max="100" value="33" style="width:80px"><span class="mut">% of my balance to share</span><button class="y" onclick="teamAnswer(${i.id},true)">Join</button><button class="g" onclick="teamAnswer(${i.id},false)">Decline</button></div></div>`).join('')}</div></div>` : ''}</div>
    <h2 style="margin-top:22px">Team ranking</h2>${pgTeamBoard()}`;
  }
  const t = TEAM.team, mem = TEAM.members, tx = TEAM.tx, pos = TEAM.positions;
  const stat = (k, v) => `<div class="stat"><div class="mut">${k}</div><b>${v}</b></div>`;
  const txl = {contribute: 'Added', withdraw: 'Withdrew', buy: 'Bought', sell: 'Cashed out', win: 'Won', loss: 'Lost', refund: 'Refund', achievement: 'Achievement reward', reset: 'Season reset'};
  return `<h1>${esc(t.name)}</h1>
  <div class="stats">${stat('Team pool (cash)', Math.round(t.pool))}${stat('In open positions', Math.round(t.invested))}${stat('Team total', Math.round(t.total))}${stat('Public score per member', Math.round(t.avg))}</div>
  ${tinv.length ? `<div class="card"><b>Tournament invites for your team</b><table>${tinv.map(x => `<tr><td><a href="#/tournaments/${x.id}">${esc(x.name)}</a><div class="mut">starts ${when(x.start_at)}</div></td><td style="text-align:right">${t.is_owner ? `<button class="y" onclick='tnAnswer(${JSON.stringify({id: x.id, entrants: 'team'})},true)'>Accept</button> <button class="g" onclick='tnAnswer(${JSON.stringify({id: x.id, entrants: 'team'})},false)'>Decline</button>` : '<span class="mut">owner answers</span>'}</td></tr>`).join('')}</table></div>` : ''}
  <div class="fl"><div class="card"><b>Members (${mem.length})</b><table>${mem.map(m => `<tr><td>${nm(m.username, 26)}${m.role === 'owner' ? ' <span class="chip">OWNER</span>' : ''}</td><td class="mut">shared ${Math.round(m.contributed)}</td><td style="text-align:right">${t.is_owner && m.role !== 'owner' ? `<button class="g" data-u="${esc(m.username)}" onclick="teamKick(this.dataset.u)">Remove</button>` : ''}</td></tr>`).join('')}</table>
    <div class="row" style="margin-top:12px"><input id="tmi" placeholder="Invite a player" list="hfl5"><datalist id="hfl5">${frs('friend').map(f => `<option value="${esc(f.username)}"></option>`).join('')}</datalist><button onclick="teamInviteSend()">Invite</button></div>${(TEAM.invited || []).length ? `<p class="mut">Waiting on: ${TEAM.invited.map(esc).join(', ')}</p>` : ''}</div>
  <div class="card"><b>Pool</b><p class="mut">Add tokens from your balance. If you leave, you get your proportional share of the pool cash.</p><div class="row"><input id="tmc" type="number" min="1" placeholder="Tokens" style="width:120px"><button onclick="teamContribute()">Add to pool</button></div><div class="row" style="margin-top:16px"><button class="g" onclick="teamLeave()">Leave team</button></div></div></div>
  ${(TEAM.achievements || []).length ? `<div class="card"><b>Team achievements</b><div class="bwall">${TEAM.achievements.map(id => badgeSvg(ACHC[id], 56)).join('')}</div></div>` : ''}
  <div class="card"><b>Trade with the team pool</b><p class="mut">Any member can trade the pool. If the team trades a market, members can't trade it personally, and the other way around.</p>
    ${pos.length ? `<table>${pos.map(p => { const m = markets.find(x => x.id === p.market_id); return `<tr><td>${m ? `<a href="#/market/${m.id}">${esc(m.question)}</a>` : '#' + p.market_id}<div class="mut">${p.side.toUpperCase()} · invested ${Math.round(p.invested)}</div></td><td style="text-align:right"><button class="g" onclick="teamTrade(${p.market_id},'${p.side}','sell')">Cash out</button></td></tr>`; }).join('')}</table>` : ''}
    <input id="tmq" placeholder="Search markets" value="${esc(TQ)}" oninput="TQ=this.value;teamFilter()"><div id="tmlist">${teamMarkets()}</div></div>
  <div class="card"><b>Pool history</b>${tx.length ? `<div class="scroll"><table><tr><th>When</th><th>What</th><th>Who</th><th>Tokens</th></tr>${tx.map(x => `<tr><td>${when(x.ts)}</td><td>${txl[x.kind] || x.kind}${x.note ? ' · ' + esc(x.note) : ''}${x.market_id ? ` <a href="#/market/${x.market_id}">market</a>` : ''}</td><td>${x.username ? esc(x.username) : ''}</td><td>${Math.round(x.amount)}</td></tr>`).join('')}</table></div>` : '<p class="mut">No activity yet.</p>'}</div>
  <h2 style="margin-top:22px">Team ranking</h2>${pgTeamBoard()}`;
}

const isStaff = () => me && ['owner', 'admin'].includes(me.role);
const pollDone = async () => { AT.polls = 0; await ensureExtras(); };
async function pollVote(id, i){ await rpc('poll_vote', {p_id: id, p_option: i}, 'Vote counted.'); await pollDone(); }
async function pollBet(id){ const r = document.querySelector(`input[name="pb${id}"]:checked`); if (!r) return toast('Pick which option you think will win.'); await rpc('poll_bet', {p_id: id, p_option: +r.value, p_amount: +val('pa' + id)}, 'Bet placed.'); await pollDone(); }
async function pollCreate(){ const opts = val('pcq_o').split('\n').map(x => x.trim()).filter(Boolean); await rpc('poll_create', {p_question: val('pcq'), p_options: opts, p_hours: +val('pch') || 48}, 'Poll opened.'); await pollDone(); }
async function pollSuggest(){ const opts = val('psq_o').split('\n').map(x => x.trim()).filter(Boolean); await rpc('poll_suggest', {p_question: val('psq'), p_options: opts}, 'Suggestion sent for review.'); await pollDone(); }
async function pollReview(id, ok){ await rpc('poll_review', {p_id: id, p_approve: ok, p_hours: +val('prh' + id) || 48}, ok ? 'Poll approved and open.' : 'Rejected.'); await pollDone(); }
async function pollClose(id){ if (!confirm('Close this poll now and pay out bets?')) return; await rpc('poll_close', {p_id: id}, 'Poll closed.'); await pollDone(); }
function pgPolls(){
  const open = POLLS.filter(p => p.status === 'open'), closed = POLLS.filter(p => p.status === 'closed'), pending = POLLS.filter(p => p.status === 'pending');
  const bars = p => { const tv = p.tally.reduce((a, x) => a + x.votes, 0) || 1;
    return p.options.map((o, i) => `<div class="pbr${p.result === i ? ' win' : ''}"><div class="pbf" style="width:${Math.round(p.tally[i].votes / tv * 100)}%"></div><span>${esc(o)}${p.result === i ? ' (winner)' : ''}</span><b>${Math.round(p.tally[i].votes / tv * 100)}% · ${p.tally[i].votes} vote${p.tally[i].votes === 1 ? '' : 's'} · ${Math.round(p.tally[i].bets)} bet</b></div>`).join(''); };
  const card = p => `<div class="card"><div class="split"><b>${esc(p.question)}</b><span class="chip">${p.status === 'open' ? 'closes ' + when(p.closes_at) : p.result == null ? 'tie, bets refunded' : 'closed'}</span></div>
    <p class="mut">${p.by_name ? (p.suggested ? 'Suggested by ' : 'By ') + esc(p.by_name) + ' · ' : ''}${p.votes} vote${p.votes === 1 ? '' : 's'} · ${p.bets} bet${p.bets === 1 ? '' : 's'} · pool ${Math.round(p.status === 'closed' ? p.pool || 0 : p.bet_total)}</p>
    ${p.tally ? bars(p) : '<p class="mut">Results are hidden until you place your bet (or the poll closes) so the odds can\'t sway you.</p>'}
    ${p.status === 'open' ? `<div class="pgrid2"><div><b>1. Vote</b><p class="mut">Your honest answer. The most-voted option wins the poll.</p><div class="stack">${p.options.map((o, i) => `<button class="${p.my_vote === i ? '' : 'g'}" onclick="pollVote(${p.id},${i})">${p.my_vote === i ? '✓ ' : ''}${esc(o)}</button>`).join('')}</div></div>
      <div><b>2. Bet on the result</b><p class="mut">Which option do you think will WIN the vote? Winners split the pool.</p>${p.my_bet ? `<p>You bet <b>${Math.round(p.my_bet.amount)}</b> on <b>${esc(p.options[p.my_bet.option])}</b>.</p>` : `<div class="stack">${p.options.map((o, i) => `<label class="rad"><input type="radio" name="pb${p.id}" value="${i}"> ${esc(o)}</label>`).join('')}<div class="row"><input id="pa${p.id}" type="number" min="10" max="200" placeholder="10 to 200" style="width:110px"><button onclick="pollBet(${p.id})">Place bet</button></div></div>`}</div></div>` : (p.my_bet ? `<p>${p.my_bet.payout != null ? 'Your bet paid <b>' + Math.round(p.my_bet.payout) + '</b> tokens.' : ''}</p>` : '')}
    ${isStaff() && p.status === 'open' ? `<div class="row"><button class="g" onclick="pollClose(${p.id})">Close now</button></div>` : ''}</div>`;
  return `<h1>Polls</h1><p class="mut">Vote, and bet on how the vote will turn out. No peeking: the percentages stay hidden until you've placed your bet.</p>
  ${isStaff() && pending.length ? `<div class="card"><b>Suggestions to review</b><table>${pending.map(p => `<tr><td>${esc(p.question)}<div class="mut">${p.options.map(esc).join(' / ')} · by ${esc(p.by_name || '?')}</div></td><td style="text-align:right;white-space:nowrap"><input id="prh${p.id}" type="number" value="48" style="width:70px" title="hours open"> <button class="y" onclick="pollReview(${p.id},true)">Approve</button> <button class="g" onclick="pollReview(${p.id},false)">Reject</button></td></tr>`).join('')}</table></div>` : ''}
  ${open.map(card).join('') || '<p class="mut">No open polls right now.</p>'}
  <div class="fl">${isStaff() ? `<div class="card"><b>Create a poll</b><div class="stack" style="margin-top:10px"><input id="pcq" placeholder="Question" maxlength="160"><textarea id="pcq_o" rows="4" placeholder="One option per line (2 to 6)"></textarea><div class="row"><input id="pch" type="number" value="48" style="width:90px"><span class="mut">hours open</span><button onclick="pollCreate()">Open poll</button></div></div></div>` : ''}
  <div class="card"><b>Suggest a poll</b><div class="stack" style="margin-top:10px"><input id="psq" placeholder="Your question" maxlength="160"><textarea id="psq_o" rows="4" placeholder="One option per line (2 to 6)"></textarea><button onclick="pollSuggest()">Send for review</button>${pending.filter(p => p.suggested && p.by_name === me.username).length ? `<p class="mut">Waiting for review: ${pending.filter(p => p.by_name === me.username).map(p => esc(p.question)).join('; ')}</p>` : ''}</div></div></div>
  ${closed.length ? `<h2>Finished</h2>${closed.map(card).join('')}` : ''}`;
}

let EXV = {tab: 'offers', sel: '', cdata: null}, XB = {give: [], want: []}, XCB = {}, XOPEN = null;
const exItem = id => itemById(id) || {name: id};
const xLabel = it => it.kind === 'tokens' ? Math.round(it.amount) + ' tokens' : it.kind === 'item' ? exItem(it.item_id).name : String(it.side).toUpperCase() + ' · ' + ((markets.find(m => m.id === +it.market_id) || {}).question || '#' + it.market_id).slice(0, 56);
const xList = key => key === 'give' ? XB.give : key === 'want' ? XB.want : (XCB[key] = XCB[key] || []);
const myTradable = () => (OWN || []).filter(id => SHOP.some(x => x.id === id));
const myPositions = () => (P || []).filter(p => +p.shares > 0 && markets.some(m => m.id === p.market_id && m.status === 'open'));
function xBuilder(key, mode){
  const list = xList(key);
  const chips = list.map((it, i) => `<span class="xchip">${esc(xLabel(it))}<button class="g" onclick="xRemove('${key}',${i})" aria-label="Remove">×</button></span>`).join('') || '<span class="mut">nothing added yet</span>';
  const items = mode === 'give' ? myTradable().map(id => `<option value="${esc(id)}">${esc(exItem(id).name)}</option>`).join('') : SHOP.map(x => `<option value="${esc(x.id)}">${esc(x.name)} (${x.kind})</option>`).join('');
  const posUi = mode === 'give' ? `<select id="${key}_p"><option value="">Pick one of your open positions</option>${myPositions().map(p => `<option value="${p.market_id}:${p.side}">${p.side.toUpperCase()} · ${esc(((markets.find(m => m.id === p.market_id) || {}).question || '').slice(0, 50))}</option>`).join('')}</select><button class="g" onclick="xAdd('${key}','position')">Add position</button>`
    : `<input id="${key}_m" list="${key}_ml" placeholder="Market (type to search)"><select id="${key}_s" style="width:80px"><option value="yes">YES</option><option value="no">NO</option></select><button class="g" onclick="xAdd('${key}','position')">Add position</button>${mkList(key + '_ml', openMk())}`;
  return `<div class="xb"><div class="xchips">${chips}</div><div class="row"><input id="${key}_t" type="number" min="1" placeholder="Tokens" style="width:100px"><button class="g" onclick="xAdd('${key}','tokens')">Add tokens</button></div>
    <div class="row"><select id="${key}_i"><option value="">${mode === 'give' ? 'Pick a banner or icon you own' : 'Pick a banner or icon'}</option>${items}</select><button class="g" onclick="xAdd('${key}','item')">Add item</button></div><div class="row">${posUi}</div></div>`;
}
function xAdd(key, kind){
  const list = xList(key);
  if (kind === 'tokens') { const n = Math.floor(+val(key + '_t')); if (!(n >= 1)) return toast('Enter a whole number of tokens.'); const e = list.find(x => x.kind === 'tokens'); if (e) e.amount += n; else list.push({kind: 'tokens', amount: n}); }
  else if (kind === 'item') { const id = val(key + '_i'); if (!id) return toast('Pick an item.'); if (!list.some(x => x.kind === 'item' && x.item_id === id)) list.push({kind: 'item', item_id: id}); }
  else {
    let mid, side; const pv = val(key + '_p');
    if (pv) [mid, side] = pv.split(':');
    else { const m = mkFind(val(key + '_m')); if (!m) return toast('Pick a position or a market from the list.'); mid = m.id; side = val(key + '_s'); }
    if (!list.some(x => x.kind === 'position' && x.market_id === +mid && x.side === side)) list.push({kind: 'position', market_id: +mid, side});
  }
  render();
}
const xRemove = (key, i) => { xList(key).splice(i, 1); render(); };
async function xPost(){ if (!XB.give.length) return toast('Add something to offer first.'); const id = await rpc('ex_post', {p_give: XB.give, p_want: XB.want, p_note: val('xnote')}, 'Offer posted!'); if (id) XB = {give: [], want: []}; AT.ex = 0; await ensureExtras(); }
const xAccept = async id => { await rpc('ex_accept', {p_id: id}, 'Trade complete!'); AT.ex = 0; bust(true); await load(); await ensureExtras(); };
const xCancel = async id => { await rpc('ex_cancel', {p_id: id}, 'Offer cancelled.'); AT.ex = 0; await ensureExtras(); };
async function xCounter(id){ const key = 'c' + id, list = xList(key); if (!list.length) return toast('Add what you will give.'); await rpc('ex_counter', {p_offer: id, p_give: list, p_note: val('cn' + id)}, 'Counter offer sent.'); XCB[key] = []; XOPEN = null; AT.ex = 0; await ensureExtras(); }
async function xCounterAnswer(id, yes){ await rpc('ex_counter_respond', {p_counter: id, p_accept: yes}, yes ? 'Trade complete!' : 'Counter rejected.'); AT.ex = 0; bust(true); await load(); await ensureExtras(); }
async function xCounterWithdraw(id){ await rpc('ex_counter_withdraw', {p_counter: id}, 'Counter withdrawn.'); AT.ex = 0; await ensureExtras(); }
async function xChatSend(){ const b = val('xchat').trim(); if (!b) return; await rpc('ex_chat_send', {p_body: b}); AT.ex = 0; await ensureExtras(); }
async function exShow(quiet){
  const v = EXV.sel; if (!v) return; const [k, id] = v.split('|');
  const {data, error} = await sb.rpc('ex_chart', {p_kind: k, p_id: id}); if (error) return toast(error.message);
  EXV.cdata = data; if (!quiet || location.hash.startsWith('#/exchange')) render();
}
setInterval(() => { if (EXV.tab === 'charts' && EXV.sel && !document.hidden && location.hash.startsWith('#/exchange')) { const t = document.activeElement; if (!(t && t.tagName === 'SELECT')) exShow(true); } }, 10000);
function lineChart(pts, o){
  if (!pts.length) return '<p class="mut">No price history yet.</p>';
  const W = 660, H = 250, L = 46, R = 14, T = 14, B = 28, xs = pts.map(p => +new Date(p.t)), ys = pts.map(p => p.v);
  let x0 = Math.min(...xs), x1 = Math.max(...xs); if (x1 === x0) x1 = x0 + 60000;
  let y0 = o.min != null ? o.min : Math.min(...ys, o.base != null ? o.base : Infinity), y1 = o.max != null ? o.max : Math.max(...ys, o.base != null ? o.base : -Infinity); if (y1 === y0) { y1 += 1; y0 -= 1; }
  if (o.min == null) { const pad = (y1 - y0) * .1; y0 -= pad; y1 += pad; }
  const X = t => L + (t - x0) / (x1 - x0) * (W - L - R), Y = v => T + (1 - (v - y0) / (y1 - y0)) * (H - T - B);
  const path = pts.map((p, i) => (i ? 'L' : 'M') + X(+new Date(p.t)).toFixed(1) + ' ' + Y(p.v).toFixed(1)).join('');
  const area = path + `L${X(xs[xs.length - 1]).toFixed(1)} ${H - B}L${X(xs[0]).toFixed(1)} ${H - B}Z`;
  const grid = [0, .25, .5, .75, 1].map(f => { const v = y0 + (y1 - y0) * f; return `<line x1="${L}" x2="${W - R}" y1="${Y(v).toFixed(1)}" y2="${Y(v).toFixed(1)}" stroke="currentColor" opacity=".12"/><text x="${L - 6}" y="${(Y(v) + 4).toFixed(1)}" text-anchor="end" font-size="11" fill="currentColor" opacity=".6">${o.fmt(v)}</text>`; }).join('');
  const dots = (o.dots || []).map(d => `<circle cx="${X(+new Date(d.t)).toFixed(1)}" cy="${Y(d.v).toFixed(1)}" r="5" fill="#fbbf24" stroke="#111" stroke-width="1"><title>Exchange trade ${esc(o.fmt(d.v))}</title></circle>`).join('');
  const last = pts[pts.length - 1];
  return `<svg class="lchart" viewBox="0 0 ${W} ${H}" role="img" aria-label="price chart"><defs><linearGradient id="lca" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="var(--acc)" stop-opacity=".35"/><stop offset="1" stop-color="var(--acc)" stop-opacity="0"/></linearGradient></defs>${grid}
    ${o.base != null ? `<line x1="${L}" x2="${W - R}" y1="${Y(o.base).toFixed(1)}" y2="${Y(o.base).toFixed(1)}" stroke="#fbbf24" stroke-dasharray="5 5"/><text x="${W - R}" y="${(Y(o.base) - 5).toFixed(1)}" text-anchor="end" font-size="11" fill="#fbbf24">shop price ${o.fmt(o.base)}</text>` : ''}
    <path d="${area}" fill="url(#lca)"/><path d="${path}" fill="none" stroke="var(--acc)" stroke-width="2.4" stroke-linejoin="round"/>${dots}<circle cx="${X(+new Date(last.t)).toFixed(1)}" cy="${Y(last.v).toFixed(1)}" r="4.5" fill="var(--acc)"/>
    <text x="${L}" y="${H - 8}" font-size="11" fill="currentColor" opacity=".6">${when(new Date(x0))}</text><text x="${W - R}" y="${H - 8}" text-anchor="end" font-size="11" fill="currentColor" opacity=".6">${when(new Date(x1))}</text></svg>`;
}
function exChartHtml(){
  const d = EXV.cdata; if (!d) return '<p class="mut">Pick any market, banner or icon to see its price history. Market charts come from every trade; banner charts come from what players have paid on the Exchange.</p>';
  if (d.kind === 'market') {
    const pts = d.points.map(p => ({t: p.ts, v: +p.yes})), dots = d.ex.map(e => { const pps = e.qty ? +e.price / +e.qty : null; if (pps == null) return null; const yes = e.key.endsWith(':yes') ? pps : 1 - pps; return {t: e.ts, v: Math.min(1, Math.max(0, yes))}; }).filter(Boolean);
    return `<h3 style="margin:6px 0">${esc(d.title)}</h3><p class="mut">YES price now <b>${(d.current * 100).toFixed(1)}%</b> · ${pts.length} trades · gold dots are Exchange trades${d.status !== 'open' ? ' · market ' + d.status : ''}</p>${lineChart(pts, {min: 0, max: 1, fmt: v => (v * 100).toFixed(0) + '%', dots})}`;
  }
  const pts = d.points.map(p => ({t: p.ts, v: +p.price}));
  return `<h3 style="margin:6px 0">${esc(d.title)} <span class="chip">${d.item_kind}</span></h3><p class="mut">${d.last != null ? 'Last paid <b>' + Math.round(d.last) + '</b> tokens' : 'No Exchange trades yet'}${d.base != null ? ' · shop price ' + d.base : ''} · ${pts.length} trade${pts.length === 1 ? '' : 's'}</p>${pts.length ? lineChart(pts, {fmt: v => Math.round(v), base: d.base}) : (d.base != null ? `<p class="mut">The shop sells it for ${d.base} tokens. Trade it on the Exchange to start a price history.</p>` : '')}`;
}
function pgExchange(){
  const tabs = [['offers', 'Offers'], ['post', 'Post an offer'], ['charts', 'Price charts'], ['prices', 'Prices and trades'], ['chat', 'Chat']];
  const tabbar = `<div class="tabs">${tabs.map(([k, n]) => `<button class="${EXV.tab === k ? 'on' : 'g'}" onclick="EXV.tab='${k}';render()">${n}</button>`).join('')}</div>`;
  const chipsOf = items => (items || []).map(it => `<span class="xchip">${esc(xLabel(it))}</span>`).join('') || '<span class="mut">open to offers</span>';
  const offer = o => `<div class="card"><div class="split"><span>${nm(o.poster, 26)}</span><span class="mut">expires ${when(o.expires_at)}</span></div>
    <div class="xdeal"><div><div class="mut">Gives</div>${chipsOf(o.give)}</div><div class="xarrow">⇄</div><div><div class="mut">Wants</div>${chipsOf(o.want)}</div></div>${o.note ? `<p class="mut">"${esc(o.note)}"</p>` : ''}${o.live ? '' : '<p class="mut">The poster no longer has everything in this offer.</p>'}
    <div class="row">${o.mine ? `<button class="g" onclick="xCancel(${o.id})">Cancel offer</button>` : `${(o.want || []).length ? `<button onclick="xAccept(${o.id})"${o.live ? '' : ' disabled'}>Accept</button>` : ''}<button class="g" onclick="XOPEN=XOPEN===${o.id}?null:${o.id};render()">Counter offer</button>`}</div>
    ${o.my_counter ? `<p class="mut">Your counter is pending: ${(o.my_counter.give || []).map(xLabel).join(', ')} <button class="g" onclick="xCounterWithdraw(${o.my_counter.id})">Withdraw</button></p>` : ''}
    ${XOPEN === o.id && !o.mine ? `<div class="xcounter"><b>Your counter offer</b><p class="mut">What will you give for their offer?</p>${xBuilder('c' + o.id, 'give')}<input id="cn${o.id}" placeholder="Optional message" maxlength="140"><div class="row"><button onclick="xCounter(${o.id})">Send counter</button></div></div>` : ''}
    ${o.mine && (o.counters || []).length ? `<div class="xcounter"><b>Counter offers</b>${o.counters.map(c => `<div class="split"><span>${nm(c.from, 22, true)} offers ${(c.give || []).map(x => `<span class="xchip">${esc(xLabel(x))}</span>`).join('')}${c.note ? ' <span class="mut">"' + esc(c.note) + '"</span>' : ''}</span><span><button class="y" onclick="xCounterAnswer(${c.id},true)">Accept</button> <button class="g" onclick="xCounterAnswer(${c.id},false)">Reject</button></span></div>`).join('')}</div>` : ''}</div>`;
  let body = '';
  if (EXV.tab === 'offers') body = (EX.offers || []).map(offer).join('') || '<p class="mut">No open offers. Post the first one!</p>';
  else if (EXV.tab === 'post') body = `<div class="card"><b>You give</b>${xBuilder('give', 'give')}<div style="height:14px"></div><b>You want</b><p class="mut">Leave empty to invite counter offers only.</p>${xBuilder('want', 'want')}<input id="xnote" placeholder="Optional note" maxlength="140" style="margin-top:10px"><div class="row" style="margin-top:12px"><button onclick="xPost()">Post offer</button></div><p class="mut">Nothing is locked while an offer is open; the swap is checked again the moment someone accepts. Positions you trade away move the real market's odds toward the price paid.</p></div>`;
  else if (EXV.tab === 'charts') { const ms = markets.slice().sort((a, b) => (b.status === 'open') - (a.status === 'open')); body = `<div class="card"><div class="row"><select id="exsel" onchange="EXV.sel=this.value;exShow()"><option value="">Pick a market, banner or icon</option><optgroup label="Markets">${ms.map(m => `<option value="market|${m.id}"${EXV.sel === 'market|' + m.id ? ' selected' : ''}>${esc(m.question.slice(0, 80))}${m.status !== 'open' ? ' (' + m.status + ')' : ''}</option>`).join('')}</optgroup><optgroup label="Banners">${SHOP.filter(x => x.kind === 'banner').map(x => `<option value="item|${esc(x.id)}"${EXV.sel === 'item|' + x.id ? ' selected' : ''}>${esc(x.name)}</option>`).join('')}</optgroup><optgroup label="Icons">${SHOP.filter(x => x.kind === 'icon').map(x => `<option value="item|${esc(x.id)}"${EXV.sel === 'item|' + x.id ? ' selected' : ''}>${esc(x.name)}</option>`).join('')}</optgroup></select><span class="chip">LIVE</span></div>${exChartHtml()}</div>`; }
  else if (EXV.tab === 'prices') body = `<div class="card"><b>Last prices paid</b>${(EX.prices || []).length ? `<div class="scroll"><table><tr><th>Asset</th><th>Last</th><th>Average</th><th>High</th><th>Low</th><th>Trades</th></tr>${EX.prices.map(p => `<tr><td>${esc(p.label)}</td><td><b>${Math.round(p.last)}</b></td><td>${p.avg}</td><td>${Math.round(p.high)}</td><td>${Math.round(p.low)}</td><td>${p.n}</td></tr>`).join('')}</table></div>` : '<p class="mut">No priced trades yet. A trade of tokens for a single banner, icon or position sets a price.</p>'}</div>
    <div class="card"><b>Recent trades</b>${(EX.trades || []).length ? `<table>${EX.trades.map(t => `<tr><td>${when(t.ts)}</td><td>${nm(t.a || '?', 20, true)} and ${nm(t.b || '?', 20, true)}</td><td>${esc(t.summary)}</td></tr>`).join('')}</table>` : '<p class="mut">Nothing yet.</p>'}</div>`;
  else body = `<div class="card"><b>Exchange chat</b><div class="chatbox">${(EX.chat || []).map(c => `<div><b>${nm(c.username, 20, true)}</b> <span class="mut" style="font-size:11px">${when(c.ts)}</span><div>${esc(c.body)}</div></div>`).join('') || '<p class="mut">Say hi and make a deal.</p>'}</div><div class="row"><input id="xchat" placeholder="Message" maxlength="300" onkeydown="if(event.key==='Enter')xChatSend()"><button onclick="xChatSend()">Send</button></div></div>`;
  return `<h1>Exchange</h1><p class="mut">Trade straight with other players: tokens, banners, icons and open positions, for each other. Counter offers welcome. Position trades move the real market's odds.</p>${tabbar}${body}`;
}

// everything is loaded: start the app
if (window.__boot) window.__boot();

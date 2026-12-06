
// ================= part C: tournaments, free-for-all, survivor =================
async function tnFetch(id){ const {data, error} = await sb.rpc('tournament_detail', {p_id: id}); if (error) return toast(error.message); TND[id] = data; render(); }
const tnOpen = id => { if (location.hash === '#/tournaments/' + id) tnFetch(id); else location.hash = '#/tournaments/' + id; };
const tnClose = () => { location.hash = '#/tournaments'; };
async function tnJoin(code){ const id = await rpc('tournament_join', {p_code: code}, 'You are in!'); AT.tn = 0; await ensureExtras(); if (id) tnOpen(id); }
async function tnJoinCode(){ await tnJoin(val('tc')); }
async function tnJoinTeam(code){ const id = await rpc('tournament_join_team', {p_code: code}, 'Your team is signed up!'); AT.tn = 0; await ensureExtras(); if (id) tnOpen(id); }
const tnLeave = async id => { await rpc('tournament_leave', {p_id: id}, 'You left the tournament.'); AT.tn = 0; await ensureExtras(); };
const tnCancel = async id => { if (!confirm('Cancel this tournament for everyone?')) return; await rpc('tournament_cancel', {p_id: id}, 'Tournament cancelled.'); AT.tn = 0; await ensureExtras(); tnClose(); };
async function tnAnswer(t, yes){ if (t.entrants === 'team') await rpc('tournament_team_invite_respond', {p_tournament: t.id, p_accept: yes}, yes ? 'Your team is signed up!' : 'Declined.'); else await rpc('tournament_user_invite_respond', {p_id: t.id, p_accept: yes}, yes ? 'You are in!' : 'Declined.'); AT.tn = 0; await ensureExtras(); }
async function tnInviteUser(id){ const u = val('tiu').trim(); if (!u) return; await rpc('tournament_invite_user', {p_id: id, p_username: u}, 'Invite sent.'); tnFetch(id); }
async function tnInviteTeam(id){ const u = val('tit').trim(); if (!u) return; await rpc('tournament_invite_team', {p_id: id, p_team: u}, 'Team invited.'); tnFetch(id); }
async function tnPick(id, u){ await rpc('tournament_draft_pick', {p_id: id, p_username: u}, 'Picked ' + u + '!'); tnFetch(id); }

async function emailAllPlayers(subject, body){
  if (!EMAIL_SCRIPT_URL) return toast('Saved, but EMAIL_SCRIPT_URL is empty, so no emails went out.');
  if (EMD.busy) return toast('Saved, but another email send is running. Send the announcement from the email tool afterwards.');
  const {data: list, error} = await sb.rpc('email_recipients', {});
  if (error || !list || !list.length) return toast(error ? error.message : 'Saved, but there are no recipients.');
  const {data: id, error: e2} = await sb.rpc('email_batch_start', {p_subject: subject, p_body: body, p_mode: 'all', p_filters: {}, p_usernames: list.map(r => r.username)});
  if (e2) return toast(e2.message);
  toast('Emailing ' + list.length + ' players. Keep this page open until it finishes.');
  emRun(id, list, subject, body);
}
const longWhen = iso => new Date(iso).toLocaleString('en-US', {timeZone: 'America/Los_Angeles', weekday: 'long', month: 'long', day: 'numeric', hour: 'numeric', minute: '2-digit'}) + ' Pacific';
const tnDescribe = o => {
  const who = {solo: 'individual players', team: 'teams', group: 'groups', draft: 'drafted teams'}[o.entrants];
  const how = o.format === 'ffa' ? 'everyone trades at once and the highest % return wins' : 'a head-to-head bracket, higher % return advances (a no-show loses the round)';
  const money = o.money === 'sandbox' ? 'Everyone trades the same ' + o.bankroll + ' tournament tokens (they do not come from your balance)' : 'You trade your real balance, with no cooldowns during the window';
  return 'Format: ' + how + ', for ' + who + '.\n' + money + '. Each match is ' + o.minutes + ' minutes.';
};
function tfSync(){
  const e = val('tf_e'), pr = val('tf_pr'), f = val('tf_f'), site = chk('tf_site'), money = document.getElementById('tf_mo');
  const show = (id, on) => { const el = document.getElementById(id); if (el) el.style.display = on ? '' : 'none'; };
  const forceSand = e !== 'solo' || pr === 'last_stander';
  if (money) { if (forceSand) money.value = 'sandbox'; money.disabled = forceSand; }
  show('tf_groups_w', e === 'group'); show('tf_cap_w', e === 'draft'); show('tf_gap_w', f === 'bracket'); show('tf_bank_w', val('tf_mo') === 'sandbox' || forceSand); show('tf_site_w', site);
  show('tf_seed_w', f === 'bracket'); show('tf_max_w', e !== 'group');
}
async function tnSubmit(){
  const site = chk('tf_site'), s = isoOf(val('tf_s')); if (!s) return toast('Pick a start time.');
  const o = {name: val('tf_n').trim(), start: s, minutes: +val('tf_m'), gap: +val('tf_g') || 1440, entrants: val('tf_e'), format: val('tf_f'), money: val('tf_mo'), bankroll: +val('tf_b') || 1000, preset: val('tf_pr'),
    seeding: val('tf_sd'), max: +val('tf_x') || 32, max_bet_pct: val('tf_mb') ? +val('tf_mb') : null, invite_only: chk('tf_io'), invite_users: csv(val('tf_iu')), prize: val('tf_p'), pick_seconds: +val('tf_ps') || 90};
  const sel = document.getElementById('tf_mk'); if (sel) { const ids = [...sel.selectedOptions].map(x => +x.value); if (ids.length) o.markets_only = ids; }
  if (o.preset === 'last_stander') { o.entrants = 'solo'; o.format = 'bracket'; o.money = 'sandbox'; }
  if (o.entrants !== 'solo') o.money = 'sandbox';
  if (o.entrants === 'group') o.groups = val('tf_gr').split('\n').map(l => l.trim()).filter(Boolean).map(l => { const i = l.indexOf(':'); return {name: l.slice(0, i).trim(), members: csv(l.slice(i + 1))}; });
  if (o.entrants === 'draft') o.captains = csv(val('tf_cp'));
  if (site) { o.prize_tokens = +val('tf_pt') || 0; o.prize_item = val('tf_pi') || null; o.champion = chk('tf_ch'); }
  const d = await rpc(site ? 'tournament_create_sitewide' : 'tournament_create', {p_opts: o});
  if (!d) return;
  toast('Created! Invite code: ' + d.code); AT.tn = 0; await ensureExtras();
  if (site && chk('tf_mail')) {
    const itemName = o.prize_item ? (itemById(o.prize_item) || {}).name : '';
    const prizes = [o.prize, o.prize_tokens ? o.prize_tokens + ' tokens' : '', itemName ? 'the ' + itemName : '', o.champion ? 'the Champion banner and icon' : ''].filter(Boolean).join(' + ');
    await emailAllPlayers('EagleEye tournament: ' + o.name, 'Hi {username},\n\nA new site-wide EagleEye tournament is coming up: ' + o.name + '.\n\nStarts: ' + longWhen(s) + '\n' + tnDescribe(o) + (prizes ? '\nPrize: ' + prizes : '') + '\n\nTo play, open the Tournaments tab and join before it starts (invite code: ' + d.code + ').\n\nSee you there!\nEagleEye');
  }
  tnOpen(d.id);
}
async function ffaCreate(){
  const s = isoOf(val('fa_s')); if (!s) return toast('Pick a start time.');
  const name = val('fa_n').trim(), hrs = +val('fa_h');
  const id = await rpc('ffa_start', {p_name: name, p_start: s, p_hours: hrs}); if (!id) return;
  AT.tn = 0; await ensureExtras(); pollTn(true);
  await emailAllPlayers('EagleEye free-for-all: ' + name, 'Hi {username},\n\nIt is a free-for-all! ' + name + ' starts ' + longWhen(s) + ' and runs for ' + hrs + ' hour' + (hrs === 1 ? '' : 's') + '.\n\nNo cooldowns, no one-position limit: trade whatever you want, as often as you want.\n\nSee you on the markets!\nEagleEye');
}
const ffaCancel = async id => { if (!confirm('Cancel this free-for-all?')) return; await rpc('ffa_cancel', {p_id: id}, 'Cancelled.'); AT.tn = 0; await ensureExtras(); pollTn(true); };

let ARQ = '';
function arenaRows(list){
  return list.slice(0, 40).map(m => `<div class="arow"><div class="aq">${esc(m.question)}</div><div class="ap2"><span class="chip">YES ${(py(m) * 100).toFixed(0)}%</span><span class="chip">NO ${((1 - py(m)) * 100).toFixed(0)}%</span></div><div class="row"><input id="ar_${m.id}" type="number" min="1" placeholder="Tokens" style="width:90px"><button onclick="arenaTrade(${m.id},'yes','buy')">Buy YES</button><button class="g" onclick="arenaTrade(${m.id},'no','buy')">Buy NO</button></div></div>`).join('') || '<p class="mut">No matching markets.</p>';
}
function arenaList(){
  const l = TNS && TNS.live; if (!l) return '';
  let list = openMk().filter(m => !l.markets_only || l.markets_only.includes(m.id)); const q = ARQ.toLowerCase(); if (q) list = list.filter(m => m.question.toLowerCase().includes(q));
  return arenaRows(list);
}
function arenaFilter(){ const el = document.getElementById('arlist'); if (el) el.innerHTML = arenaList(); }
async function arenaTrade(market, side, action){
  const l = TNS && TNS.live; if (!l) return;
  const {error} = await sb.rpc('t_trade', {p_match: l.match_id, p_market: market, p_side: side, p_tokens: action === 'buy' ? +val('ar_' + market) : 0, p_action: action});
  if (error) return toast(error.message);
  toast(action === 'buy' ? 'Bought in the arena.' : 'Cashed out.'); await pollTn(true); render();
}
function arenaHtml(){
  const l = TNS && TNS.live; if (!l || l.money !== 'sandbox') return '';
  const pos = l.positions || [], mk = id => markets.find(m => m.id === id);
  return `<div class="card arena"><div class="split"><b>Arena: ${esc(l.name)}</b><span class="chip"><span id="tnt">${mmss(new Date(l.window_end) - Date.now())}</span> left</span></div>
    <p class="mut">Tournament cash <b>${Math.round(l.cash)}</b> · return <b>${pct(l.my_pct)}</b> vs ${esc(l.opponents || '')}${l.max_bet ? ' · max bet ' + Math.round(l.max_bet) : ''}. These trades use live market prices and never touch your real balance.</p>
    ${pos.length ? `<table>${pos.map(p => `<tr><td>${mk(p.market_id) ? esc(mk(p.market_id).question) : '#' + p.market_id}<div class="mut">${p.side.toUpperCase()} · invested ${Math.round(p.invested)} · worth ${Math.round(p.value)}</div></td><td style="text-align:right"><button class="g" onclick="arenaTrade(${p.market_id},'${p.side}','sell')">Cash out</button></td></tr>`).join('')}</table>` : ''}
    <input id="arq" placeholder="Search markets" value="${esc(ARQ)}" oninput="ARQ=this.value;arenaFilter()"><div id="arlist">${arenaList()}</div></div>`;
}

function tnChips(t){
  const c = [];
  c.push({solo: 'Solo', team: 'Teams', group: 'Groups', draft: 'Draft'}[t.entrants] || t.entrants); c.push(t.format === 'ffa' ? 'Free-for-all' : 'Bracket'); c.push(t.money === 'sandbox' ? t.bankroll + ' tournament tokens' : 'Real balance');
  if (t.preset === 'last_stander') c.unshift('Last Stander'); if (t.invite_only) c.push('Invite only'); if (t.seeding === 'balance') c.push('Seeded'); if (t.max_bet_pct) c.push('Max bet ' + t.max_bet_pct + '%'); if (t.champion_prize) c.push('Champion banner');
  return c.map(x => `<span class="chip">${esc(x)}</span>`).join(' ');
}
const tnPrize = t => [t.prize_text, +t.prize_tokens ? t.prize_tokens + ' tokens' : '', t.prize_item_name, t.champion_prize ? 'Champion banner and icon' : ''].filter(Boolean).map(esc).join(' + ');

function tnDetail(id){
  const d = TND[id], t = TN.find(x => x.id === id);
  if (!t) return `<div class="card split"><span class="mut">Loading tournament...</span><button class="g" onclick="tnClose()">Back</button></div>`;
  if (!d) return `<div class="card split"><b>${esc(t.name)}</b><button class="g" onclick="tnClose()">Back</button></div><p class="mut">Loading...</p>`;
  const rounds = {}; d.matches.forEach(m => (rounds[m.round] = rounds[m.round] || []).push(m));
  const mine = d.entries.find(e => e.members.includes(me.username));
  const line = (e, m) => `<div class="p${m.winner && e && m.winner === e.label ? ' w' : ''}"><span>${e ? esc(e.label) : '<span class="mut">bye</span>'}</span><b>${m.status === 'scheduled' || !e || e.pct == null ? '' : pct(e.pct)}</b></div>`;
  const col = r => `<div class="col"><h3>${t.format === 'bracket' && +r === t.round_count ? 'Final' : t.format === 'ffa' ? 'Results' : 'Round ' + r}</h3>${rounds[r].map(m => `<div class="mt"><div class="mut" style="font-size:12px">${m.bye ? 'Bye' : m.status === 'live' ? 'LIVE until ' + when(m.window_end) : m.status === 'scheduled' ? 'Starts ' + when(m.window_start) : (m.decided_by || '')}</div>${(m.entries || []).slice().sort((a, b) => (b.pct || 0) - (a.pct || 0)).map(e => line(e, m)).join('')}</div>`).join('')}</div>`;
  const canHost = t.is_host || me.role === 'owner';
  const myTeamOwner = TEAM && TEAM.team && TEAM.team.is_owner;
  const ans = JSON.stringify({id: t.id, entrants: t.entrants});
  const act = [];
  if (t.invited && !t.joined && t.status === 'open') act.push(`<button class="y" onclick='tnAnswer(${ans},true)'>Accept invite</button><button class="g" onclick='tnAnswer(${ans},false)'>Decline</button>`);
  if (t.status === 'open' && !t.joined && !(t.kind === 'sitewide' && t.is_host) && ['solo', 'draft'].includes(t.entrants) && (!t.invite_only || t.invited)) act.push(`<button onclick="tnJoin('${esc(t.code)}')">Join</button>`);
  if (t.status === 'open' && t.entrants === 'team' && myTeamOwner && !t.joined) act.push(`<button onclick="tnJoinTeam('${esc(t.code)}')">Sign my team up</button>`);
  if (t.status === 'open' && t.joined && !t.is_host) act.push(`<button class="g" onclick="tnLeave(${t.id})">Leave</button>`);
  if (canHost && ['open', 'drafting', 'running'].includes(t.status)) act.push(`<button class="g" onclick="tnCancel(${t.id})">Cancel tournament</button>`);
  const hostTools = canHost && t.status === 'open' ? `<div class="card"><b>Invite</b><p class="mut">${t.entrants === 'team' ? 'Invite a team by its name, or a player (their team gets the invite).' : 'Invite players by username. They see it on this page.'}</p><div class="row"><input id="tiu" placeholder="Username" list="hfl2"><datalist id="hfl2">${frs('friend').map(f => `<option value="${esc(f.username)}"></option>`).join('')}</datalist><button onclick="tnInviteUser(${t.id})">Invite player</button></div>${t.entrants === 'team' ? `<div class="row"><input id="tit" placeholder="Team name"><button onclick="tnInviteTeam(${t.id})">Invite team</button></div>` : ''}${(d.invited_users || []).length || (d.invites || []).length ? `<p class="mut">Invited: ${[...(d.invited_users || []), ...(d.invites || [])].map(esc).join(', ')}</p>` : ''}</div>` : '';
  let draft = '';
  if (t.status === 'drafting' && d.draft) {
    const te = d.entries.find(e => e.id === d.draft.turn_entry), myTurn = te && (te.captain === me.username || canHost);
    draft = `<div class="card"><div class="split"><b>Draft</b><span class="chip">${te ? esc(te.label) : ''} is on the clock · ${hms(new Date(d.draft.deadline) - Date.now())}</span></div><p class="mut">Captains pick in snake order. Skip a turn and a random player is picked.</p>
      <div class="pool">${d.pool.map(u => `<div class="pk">${nm(u, 24, true)}${myTurn ? `<button data-u="${esc(u)}" onclick="tnPick(${t.id},this.dataset.u)">Pick</button>` : ''}</div>`).join('') || '<span class="mut">Pool is empty.</span>'}</div></div>`;
  }
  const entriesCard = t.entrants !== 'solo' && d.entries.length ? `<div class="card"><b>${t.entrants === 'team' ? 'Teams' : t.entrants === 'draft' ? 'Draft teams' : 'Groups'} (${d.entries.length})</b><div class="ents">${d.entries.map(e => `<div class="ent${e.eliminated_round != null ? ' out' : ''}"><b>${esc(e.label)}</b>${e.captain ? `<div class="mut" style="font-size:12px">Captain ${esc(e.captain)}</div>` : ''}<div class="mut" style="font-size:12px">${e.members.map(esc).join(', ') || 'no members yet'}</div></div>`).join('')}</div></div>` : '';
  const arena = TNS && TNS.live && TNS.live.tournament_id === t.id ? arenaHtml() : '';
  return `<div class="card"><div class="split"><b style="font-size:20px">${esc(t.name)}</b><button class="g" onclick="tnClose()">All tournaments</button></div>
    <p>${tnChips(t)}</p><p class="mut">Hosted by ${nm(t.host_name, 22)} · ${t.status}${t.status === 'running' ? ' · round ' + t.current_round + ' of ' + t.round_count : ''} · ${t.duration_minutes} min ${t.format === 'ffa' ? 'window' : 'matches'} · ${t.status === 'open' ? 'starts ' + when(t.start_at) + ' (' + hms(new Date(t.start_at) - Date.now()) + ')' : 'started ' + when(t.start_at)} · code <b>${esc(t.code)}</b>${t.markets_only ? ' · restricted markets' : ''}</p>
    ${tnPrize(t) ? `<p>Prize: ${tnPrize(t)}</p>` : ''}${t.status === 'done' ? `<p><span class="chip">CHAMPION</span> <b>${esc(t.winner_name || '')}</b></p>` : ''}${t.note ? `<p class="mut">${esc(t.note)}</p>` : ''}
    ${act.length ? `<div class="row">${act.join(' ')}</div>` : ''}${mine ? `<p class="mut">You are in as <b>${esc(mine.label)}</b>.</p>` : ''}
    ${t.entrants === 'solo' || t.status === 'open' ? `<p class="mut">${d.players.length ? d.players.length + ' signed up: ' + d.players.map(esc).join(', ') : ''}</p>` : ''}</div>
    ${arena}${hostTools}${draft}${entriesCard}
    ${d.matches.length ? `<div class="bk">${Object.keys(rounds).map(col).join('')}</div>` : (t.status === 'open' ? '<p class="mut">The bracket is drawn when the tournament starts.</p>' : '')}`;
}

function tnForm(owner){
  const prizeOpts = '<option value="">No banner or icon</option>' + [...SHOP, ...SPECIAL].filter(x => x.kind === 'banner' || x.kind === 'icon').map(x => `<option value="${esc(x.id)}">${esc(x.name)} (${x.kind})</option>`).join('');
  return `<div class="card"><b>Host a tournament</b><p class="mut">Everything is yours to set up. Matches are 1 to 20 minutes of trading.</p>
  <div class="tform" oninput="tfSync()" onchange="tfSync()">
    <label>Name<input id="tf_n" placeholder="Lunch Showdown" maxlength="60"></label>
    <label>First round starts<input id="tf_s" type="datetime-local" value="${defStart()}"></label>
    <label>Minutes per match (1-20)<input id="tf_m" type="number" min="1" max="20" value="10"></label>
    <label>Who plays<select id="tf_e"><option value="solo">Individual players</option><option value="team">Teams (permanent teams sign up)</option><option value="group">Groups you define (grade vs grade...)</option><option value="draft">Drafted teams (captains pick players)</option></select></label>
    <label>Structure<select id="tf_f"><option value="bracket">Head-to-head bracket</option><option value="ffa">Free-for-all (one window, highest % wins)</option></select></label>
    <label>Preset<select id="tf_pr"><option value="custom">Custom</option><option value="last_stander">Last Stander (equal tournament tokens, solo bracket)</option></select></label>
    <label>Money<select id="tf_mo"><option value="real">Your real balance (no cooldowns in the window)</option><option value="sandbox">Equal tournament tokens (not from balances)</option></select></label>
    <label id="tf_bank_w" style="display:none">Starting tokens each match<input id="tf_b" type="number" min="100" max="100000" value="1000"></label>
    <label id="tf_gap_w">Minutes between rounds (1440 = daily)<input id="tf_g" type="number" min="5" value="1440"></label>
    <label id="tf_seed_w">Seeding<select id="tf_sd"><option value="random">Random draw</option><option value="balance">By balance (strong vs weak)</option></select></label>
    <label id="tf_max_w">Max players or teams<input id="tf_x" type="number" min="2" max="64" value="32"></label>
    <label>Max single bet, % of bankroll (arena only, optional)<input id="tf_mb" type="number" min="1" max="100" placeholder="no cap"></label>
    <label id="tf_groups_w" style="display:none;grid-column:1/-1">Groups, one per line as "Name: user1, user2"<textarea id="tf_gr" rows="3" placeholder="Seniors: alex, sam&#10;Juniors: jo, kim"></textarea></label>
    <label id="tf_cap_w" style="display:none;grid-column:1/-1">Captains, comma separated (2 to 8)<input id="tf_cp" placeholder="captain1, captain2"><span class="mut">Seconds per pick</span><input id="tf_ps" type="number" min="15" max="600" value="90"></label>
    <label style="grid-column:1/-1">Only these markets (optional, arena only; hold Ctrl or Cmd to pick several)<select id="tf_mk" multiple size="4">${openMk().map(m => `<option value="${m.id}">${esc(m.question.slice(0, 90))}</option>`).join('')}</select></label>
    <label>Invite-only<span><input id="tf_io" type="checkbox"> only invited players can join</span></label>
    <label>Invite players now (usernames)<input id="tf_iu" placeholder="optional, comma separated" list="hfl3"><datalist id="hfl3">${frs('friend').map(f => `<option value="${esc(f.username)}"></option>`).join('')}</datalist></label>
    <label style="grid-column:1/-1">Prize note (optional)<input id="tf_p" placeholder="loser buys lunch" maxlength="120"></label>
    ${owner ? `<label style="grid-column:1/-1"><span><input id="tf_site" type="checkbox"> <b>Site-wide tournament</b> (you host, everyone can join)</span></label>
    <div id="tf_site_w" class="tform" style="display:none;grid-column:1/-1;padding:0"><label>Cash or token prize (tokens)<input id="tf_pt" type="number" min="0" value="0"></label><label>Banner or icon prize<select id="tf_pi">${prizeOpts}</select></label>
    <label><span><input id="tf_ch" type="checkbox"> Champion banner and icon, plus the big congratulations banner on the site</span></label><label><span><input id="tf_mail" type="checkbox" checked> Email every player</span></label></div>` : ''}
  </div><div class="row" style="margin-top:12px"><button onclick="tnSubmit()">Create tournament</button></div></div>`;
}
function tnHome(){
  const owner = me.role === 'owner';
  const invited = TN.filter(t => t.invited && !t.joined && t.status === 'open');
  const row = t => `<tr><td><a href="#/tournaments/${t.id}"><b>${esc(t.name)}</b></a> ${t.kind === 'sitewide' ? '<span class="chip">SITE-WIDE</span>' : ''}<div class="mut">${tnChips(t)}</div><div class="mut">${t.status} · ${t.players} ${t.entrants === 'solo' || t.entrants === 'draft' ? 'player' : 'team'}${t.players === 1 ? '' : 's'} · ${t.duration_minutes} min · ${t.status === 'open' ? 'starts ' + when(t.start_at) : t.status === 'done' ? 'won by ' + esc(t.winner_name || '?') : t.status === 'running' || t.status === 'drafting' ? (t.status === 'drafting' ? 'drafting' : 'round ' + t.current_round + '/' + t.round_count) : esc(t.note || '')}${tnPrize(t) ? ' · prize: ' + tnPrize(t) : ''}</div></td>
    <td style="text-align:right;white-space:nowrap"><a class="btn g" href="#/tournaments/${t.id}">View</a></td></tr>`;
  const ev = owner ? `<div class="card"><b>Host a free-for-all day</b> <span class="mut">(emails every player)</span><div class="tform"><label>Name<input id="fa_n" placeholder="Anything Goes Friday" maxlength="60"></label><label>Starts<input id="fa_s" type="datetime-local" value="${defStart()}"></label><label>Length (hours)<input id="fa_h" type="number" min="0.1" max="72" step="0.5" value="24"></label></div><div class="row" style="margin-top:10px"><button onclick="ffaCreate()">Schedule and email everyone</button></div><p class="mut">No cooldowns and no one-position limit for everyone while it runs.</p>
    ${SE.length ? `<table>${SE.map(e => `<tr><td>${esc(e.name)}<div class="mut">${when(e.starts_at)} to ${when(e.ends_at)}${e.cancelled ? ' · cancelled' : ''}</div></td><td style="text-align:right">${!e.cancelled && new Date(e.ends_at) > Date.now() ? `<button class="g" onclick="ffaCancel(${e.id})">Cancel</button>` : ''}</td></tr>`).join('')}</table>` : ''}</div>` : '';
  return `<h1>Tournaments</h1><p class="mut">Brackets and free-for-alls scored by <b>% return</b>. Real-balance rounds have no cooldowns for up to 20 minutes. Arena rounds give everyone equal tournament tokens. A no-show loses the round.</p>
  ${arenaHtml()}
  ${invited.length ? `<div class="card"><b>You're invited</b><table>${invited.map(t => `<tr><td><a href="#/tournaments/${t.id}"><b>${esc(t.name)}</b></a><div class="mut">${tnChips(t)} · starts ${when(t.start_at)}</div></td><td style="text-align:right"><button class="y" onclick='tnAnswer(${JSON.stringify({id: t.id, entrants: t.entrants})},true)'>Accept</button> <button class="g" onclick='tnAnswer(${JSON.stringify({id: t.id, entrants: t.entrants})},false)'>Decline</button></td></tr>`).join('')}</table></div>` : ''}
  <div class="card"><b>Join with a code</b><div class="row"><input id="tc" placeholder="Invite code" maxlength="8" style="text-transform:uppercase" onkeydown="if(event.key==='Enter')tnJoinCode()"><button onclick="tnJoinCode()">Join</button></div></div>
  <div class="card"><b>All tournaments</b>${TN.length ? `<table>${TN.map(row).join('')}</table>` : '<p class="mut">Nothing yet. Host one below or join with a code.</p>'}</div>
  ${tnForm(owner)}${ev}`;
}
function pgTournaments(arg){
  if (arg && +arg) { if (TNOPEN !== +arg) { TNOPEN = +arg; if (!TND[+arg]) tnFetch(+arg); } } else TNOPEN = null;
  return TNOPEN ? tnDetail(TNOPEN) : tnHome();
}

async function svFetch(id){ const {data, error} = await sb.rpc('survivor_detail', {p_id: id}); if (error) return toast(error.message); SVD[id] = data; render(); }
const svOpen = id => { if (location.hash === '#/survivor/' + id) svFetch(id); else location.hash = '#/survivor/' + id; };
const svClose = () => { location.hash = '#/survivor'; };
async function svJoinCode(){ const id = await rpc('survivor_join', {p_code: val('svc')}, 'You are in!'); AT.sv = 0; await ensureExtras(); if (id) svOpen(id); }
async function svJoin(code){ const id = await rpc('survivor_join', {p_code: code}, 'You are in!'); AT.sv = 0; await ensureExtras(); if (id) svOpen(id); }
const svLeave = async id => { await rpc('survivor_leave', {p_id: id}, 'You left.'); AT.sv = 0; await ensureExtras(); };
const svCancel = async id => { if (!confirm('Cancel this Survivor game?')) return; await rpc('survivor_cancel', {p_id: id}, 'Cancelled.'); AT.sv = 0; await ensureExtras(); svClose(); };
const svAnswer = async (id, yes) => { await rpc('survivor_invite_respond', {p_id: id, p_accept: yes}, yes ? 'You are in!' : 'Declined.'); AT.sv = 0; await ensureExtras(); };
async function svInvite(id){ const u = val('svi').trim(); if (!u) return; await rpc('survivor_invite_user', {p_id: id, p_username: u}, 'Invite sent.'); svFetch(id); }
async function svPick(id){ const m = mkFind(val('svm')); if (!m) return toast('Pick a market from the list.'); await rpc('survivor_pick', {p_id: id, p_market: m.id, p_side: val('svs')}, 'Pick locked in. You can change it until the deadline.'); AT.sv = 0; await ensureExtras(); svFetch(id); }
async function svCreate(){
  const s = isoOf(val('sv_s')); if (!s) return toast('Pick a start time.');
  const site = chk('sv_site'), o = {name: val('sv_n').trim(), start: s, pick_hours: +val('sv_h') || 24, max: +val('sv_x') || 64, invite_only: chk('sv_io'), invite_users: csv(val('sv_iu')), prize: val('sv_p')};
  if (site) { o.prize_tokens = +val('sv_pt') || 0; o.prize_item = val('sv_pi') || null; o.champion = chk('sv_ch'); }
  const d = await rpc(site ? 'survivor_create_sitewide' : 'survivor_create', {o}); if (!d) return;
  toast('Created! Invite code: ' + d.code); AT.sv = 0; await ensureExtras();
  if (site && chk('sv_mail')) { const prizes = [o.prize, o.prize_tokens ? o.prize_tokens + ' tokens' : '', o.prize_item ? (itemById(o.prize_item) || {}).name : '', o.champion ? 'the Champion banner and icon' : ''].filter(Boolean).join(' + ');
    await emailAllPlayers('EagleEye Survivor: ' + o.name, 'Hi {username},\n\nSurvivor is back: ' + o.name + '.\n\nStarts: ' + longWhen(s) + '\nEach day you pick ONE market and a side. When the market resolves, anyone who was wrong is eliminated. Last players standing win' + (prizes ? ': ' + prizes : '') + '.\n\nJoin in the Survivor tab before it starts (invite code: ' + d.code + ').\n\nGood luck!\nEagleEye'); }
  svOpen(d.id);
}
const SVF = {};
function pgSurvivor(arg){
  const id = arg && +arg ? +arg : null; if (id && !SVD[id] && !SVF[id]) { SVF[id] = 1; svFetch(id); }
  const owner = me.role === 'owner';
  if (id) {
    const g = SV.find(x => x.id === id), d = SVD[id];
    if (!g || !d) return `<div class="card split"><span class="mut">Loading...</span><button class="g" onclick="svClose()">Back</button></div>`;
    const alive = d.players.filter(p => p.alive), out = d.players.filter(p => !p.alive);
    const canHost = g.is_host || owner;
    const pickUi = g.status === 'running' && g.me_alive && new Date(g.day_deadline) > Date.now() ? `<div class="card"><b>Your pick for day ${g.day}</b><p class="mut">Pick one market and a side. If the market resolves against you, you're out. Deadline in ${hms(new Date(g.day_deadline) - Date.now())}.${g.my_pick ? ' Current pick: ' + esc((markets.find(m => m.id === g.my_pick.market_id) || {}).question || '#' + g.my_pick.market_id) + ' (' + g.my_pick.side.toUpperCase() + ')' : ''}</p>
      <div class="stack"><input id="svm" list="svml" placeholder="Type to search markets">${mkList('svml', markets.filter(m => m.status === 'open'))}<div class="row"><select id="svs"><option value="yes">YES</option><option value="no">NO</option></select><button onclick="svPick(${id})">Lock in pick</button></div></div></div>` : '';
    return `<div class="card"><div class="split"><b style="font-size:20px">${esc(g.name)}</b><button class="g" onclick="svClose()">All games</button></div>
      <p class="mut">Hosted by ${nm(g.host_name, 22)} · ${g.status}${g.status === 'running' ? ' · day ' + g.day + ' · picks close in ' + hms(new Date(g.day_deadline) - Date.now()) : ''}${g.status === 'open' ? ' · starts ' + when(g.start_at) : ''} · code <b>${esc(g.code)}</b></p>
      <p class="mut">${g.pick_hours}h per day · ${g.players} player${g.players === 1 ? '' : 's'} · ${g.alive_count} alive${g.status === 'running' ? ' · ' + d.picked_today + ' picked today' : ''}${g.invite_only ? ' · invite only' : ''}</p>
      ${(g.prize_text || +g.prize_tokens || g.prize_item_name || g.champion_prize) ? `<p>Prize: ${[g.prize_text, +g.prize_tokens ? g.prize_tokens + ' tokens' : '', g.prize_item_name, g.champion_prize ? 'Champion banner and icon' : ''].filter(Boolean).map(esc).join(' + ')}</p>` : ''}${g.note ? `<p class="mut">${esc(g.note)}</p>` : ''}
      <div class="row">${g.status === 'open' && !g.joined && !(g.kind === 'sitewide' && g.is_host) && (!g.invite_only || g.invited) ? `<button onclick="svJoin('${esc(g.code)}')">Join</button>` : ''}${g.invited && !g.joined && g.status === 'open' ? `<button class="y" onclick="svAnswer(${g.id},true)">Accept invite</button><button class="g" onclick="svAnswer(${g.id},false)">Decline</button>` : ''}${g.status === 'open' && g.joined && !g.is_host ? `<button class="g" onclick="svLeave(${g.id})">Leave</button>` : ''}${canHost && ['open', 'running'].includes(g.status) ? `<button class="g" onclick="svCancel(${g.id})">Cancel</button>` : ''}</div></div>
      ${pickUi}${canHost && g.status === 'open' ? `<div class="card"><b>Invite a player</b><div class="row"><input id="svi" placeholder="Username" list="hfl4"><datalist id="hfl4">${frs('friend').map(f => `<option value="${esc(f.username)}"></option>`).join('')}</datalist><button onclick="svInvite(${g.id})">Invite</button></div></div>` : ''}
      <div class="fl"><div class="card"><b>Still standing (${alive.length})</b><div class="pool">${alive.map(p => `<div class="pk">${nm(p.username, 24, true)}</div>`).join('') || '<span class="mut">Nobody yet.</span>'}</div></div>
      <div class="card"><b>Eliminated (${out.length})</b><div class="pool">${out.map(p => `<div class="pk" style="opacity:.55">${nm(p.username, 22, true)}<span class="mut">day ${p.eliminated_day}</span></div>`).join('') || '<span class="mut">Nobody yet.</span>'}</div></div></div>
      <div class="card"><b>Picks</b>${d.picks.length ? `<div class="scroll"><table><tr><th>Day</th><th>Player</th><th>Market</th><th>Side</th><th></th></tr>${d.picks.map(k => `<tr><td>${k.day}</td><td>${nm(k.username, 20, true)}</td><td><a href="#/market/${k.market_id}">${esc(k.question)}</a></td><td>${k.side.toUpperCase()}</td><td>${k.correct === true ? '<span class="chip">SAFE</span>' : k.correct === false ? '<span class="chip">OUT</span>' : 'pending'}</td></tr>`).join('')}</table></div>` : '<p class="mut">Picks from today are revealed when the day closes.</p>'}</div>`;
  }
  const invited = SV.filter(g => g.invited && !g.joined && g.status === 'open');
  const row = g => `<tr><td><a href="#/survivor/${g.id}"><b>${esc(g.name)}</b></a> ${g.kind === 'sitewide' ? '<span class="chip">SITE-WIDE</span>' : ''}<div class="mut">${g.status} · ${g.players} players${g.status === 'running' ? ' · ' + g.alive_count + ' alive · day ' + g.day : ''} · ${g.status === 'open' ? 'starts ' + when(g.start_at) : ''}${g.prize_text ? ' · ' + esc(g.prize_text) : ''}</div></td><td style="text-align:right">${g.me_alive && g.status === 'running' && !g.my_pick ? '<span class="chip">PICK NOW</span> ' : ''}<a class="btn g" href="#/survivor/${g.id}">Open</a></td></tr>`;
  const prizeOpts = '<option value="">No banner or icon</option>' + [...SHOP, ...SPECIAL].filter(x => x.kind === 'banner' || x.kind === 'icon').map(x => `<option value="${esc(x.id)}">${esc(x.name)}</option>`).join('');
  return `<h1>Survivor</h1><p class="mut">Every day each player picks <b>one market and a side</b> to survive on. When it resolves, everyone who was wrong is eliminated and everyone who was right moves on. Last players standing win.</p>
  ${invited.length ? `<div class="card"><b>You're invited</b><table>${invited.map(g => `<tr><td><a href="#/survivor/${g.id}"><b>${esc(g.name)}</b></a></td><td style="text-align:right"><button class="y" onclick="svAnswer(${g.id},true)">Accept</button> <button class="g" onclick="svAnswer(${g.id},false)">Decline</button></td></tr>`).join('')}</table></div>` : ''}
  <div class="card"><b>Join with a code</b><div class="row"><input id="svc" placeholder="Invite code" maxlength="8" style="text-transform:uppercase"><button onclick="svJoinCode()">Join</button></div></div>
  <div class="card"><b>Games</b>${SV.length ? `<table>${SV.map(row).join('')}</table>` : '<p class="mut">No games yet. Host one below.</p>'}</div>
  <div class="card"><b>Host a Survivor game</b><div class="tform"><label>Name<input id="sv_n" placeholder="Friday Survivor" maxlength="60"></label><label>Starts<input id="sv_s" type="datetime-local" value="${defStart()}"></label><label>Hours per day<input id="sv_h" type="number" min="1" max="168" value="24"></label><label>Max players<input id="sv_x" type="number" min="2" max="500" value="64"></label>
    <label>Invite-only<span><input id="sv_io" type="checkbox"> only invited players can join</span></label><label>Invite players now<input id="sv_iu" placeholder="comma separated usernames"></label><label style="grid-column:1/-1">Prize note<input id="sv_p" maxlength="120" placeholder="optional"></label>
    ${owner ? `<label style="grid-column:1/-1"><span><input id="sv_site" type="checkbox" onchange="document.getElementById('sv_site_w').style.display=this.checked?'':'none'"> <b>Site-wide game</b> (you host, everyone can join)</span></label><div id="sv_site_w" class="tform" style="display:none;grid-column:1/-1;padding:0"><label>Token prize (split between survivors)<input id="sv_pt" type="number" min="0" value="0"></label><label>Banner or icon prize<select id="sv_pi">${prizeOpts}</select></label><label><span><input id="sv_ch" type="checkbox"> Champion banner and icon, plus the site banner</span></label><label><span><input id="sv_mail" type="checkbox" checked> Email every player</span></label></div>` : ''}</div>
    <div class="row" style="margin-top:12px"><button onclick="svCreate()">Create game</button></div></div>`;
}

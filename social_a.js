
// ================= EagleEye social + competition layer (part A: core) =================
let TEAM = null, TBOARD = [], POLLS = [], SV = [], SVD = {}, EX = {offers: [], trades: [], prices: [], chat: []}, FEED = [], FEEDC = {}, ACH = null, PST = {}, ACHC = {};
Object.assign(FETCH, {
  team: async () => { const r = await sb.rpc('my_team'); TEAM = r.data || null; return r; },
  tboard: async () => { const r = await sb.rpc('team_board'); TBOARD = r.data || []; return r; },
  polls: async () => { const r = await sb.rpc('polls_list'); POLLS = r.data || []; return r; },
  sv: async () => { const r = await sb.rpc('survivor_overview'); SV = r.data || []; return r; },
  ex: async () => { const r = await sb.rpc('ex_board'); EX = r.data || EX; return r; },
  feed: async () => { const r = await sb.rpc('feed_list', {p_limit: 80}); FEED = r.data || []; return r; },
  ach: async () => { const r = await sb.rpc('achievements_list'); ACH = r.data || null; return r; },
  achc: async () => { const r = await sb.rpc('achievements_catalog'); (r.data || []).forEach(a => ACHC[a.id] = a); return r; }
});
Object.assign(TTL, {team: 30e3, tboard: 30e3, polls: 20e3, sv: 30e3, ex: 10e3, feed: 20e3, ach: 60e3, achc: 600e3});
Object.assign(EXTRAS, {teams: ['team', 'tboard', 'tn', 'fr'], polls: ['polls'], survivor: ['sv', 'fr', 'tn'], exchange: ['ex', 'shop'], feed: ['feed', 'frx'], achievements: ['ach'], leaderboard: (EXTRAS.leaderboard || []).concat(['tboard']), friends: ['fr', 'frx', 'shop', 'team', 'sv', 'tn'], tournaments: ['tn', 'fr', 'team', 'sv']});
Object.assign(BLOCKING, {teams: 1, polls: 1, survivor: 1, exchange: 1, feed: 1, achievements: 1});

const pct = v => v == null ? '–' : (v >= 0 ? '+' : '') + (v * 100).toFixed(1) + '%';
const when = iso => new Date(iso).toLocaleString([], {month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit'});
const mmss = ms => { const s = Math.max(0, Math.round(ms / 1000)); return Math.floor(s / 60) + ':' + String(s % 60).padStart(2, '0'); };
const hms = ms => { const s = Math.max(0, Math.round(ms / 1000)), d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60); return d ? d + 'd ' + h + 'h' : h ? h + 'h ' + m + 'm' : m + 'm ' + (s % 60) + 's'; };
const frs = st => FR.filter(f => f.status === st);
const isFriend = u => FR.some(f => f.status === 'friend' && f.username === u);
const defStart = () => toLocalInput(new Date(Date.now() + 10 * 60e3).toISOString());
const isoOf = v => { const d = new Date(v); return isNaN(d) ? null : d.toISOString(); };
const openMk = () => markets.filter(m => m.status === 'open' && !(m.closes_at && new Date(m.closes_at) <= Date.now()));
const mkList = (id, list) => `<datalist id="${id}">${list.map(m => `<option value="${esc(m.question)}"></option>`).join('')}</datalist>`;
const mkFind = txt => { txt = String(txt || '').trim(); if (!txt) return null; const low = txt.toLowerCase(); return markets.find(x => x.question === txt) || markets.find(x => String(x.id) === txt.replace('#', '')) || markets.find(x => x.question.toLowerCase().includes(low)) || null; };
const val = id => { const e = document.getElementById(id); return e ? e.value : ''; };
const chk = id => { const e = document.getElementById(id); return !!(e && e.checked); };
const csv = s => String(s || '').split(/[,\n]/).map(x => x.trim()).filter(Boolean);
const TITLES = {trader: 'Trader of the Week', winner: 'Weekly Winner', sharp: 'Sharpshooter of the Week', contrarian: 'Contrarian of the Week', gifter: 'Gifter of the Week'};
const titleChips = u => { const c = CO[u] || {}; return (c.titles || []).map(t => { const [k, n] = t.split(':'); return `<span class="ttl" title="${esc(TITLES[k] || k)}${+n > 1 ? ' (' + n + ' weeks in a row)' : ''}">${esc(TITLES[k] || k)}${+n > 1 ? ' ×' + n : ''}</span>`; }).join(''); };

function openModal(html){ closeModal(); const d = document.createElement('div'); d.id = 'mdl'; d.className = 'mdl'; d.innerHTML = `<div class="mdc"><button class="g mx" onclick="closeModal()" aria-label="Close">×</button>${html}</div>`; d.addEventListener('click', e => { if (e.target === d) closeModal(); }); document.body.appendChild(d); }
function closeModal(){ const d = document.getElementById('mdl'); if (d) d.remove(); }
addEventListener('keydown', e => { if (e.key === 'Escape') closeModal(); });

const GL = {
  star: 'M12 2l2.9 6.3 6.9.8-5.1 4.7 1.4 6.8L12 17l-6.1 3.6 1.4-6.8L2.2 9.1l6.9-.8z', bolt: 'M13 2L4 14h6l-1 8 9-12h-6z', crown: 'M3 18L2 7l6 5 4-8 4 8 6-5-1 11zM3 21h18',
  flame: 'M12 2c1 4 5 5 5 10a5 5 0 01-10 0c0-2 1-3 2-4 0 2 1 3 2 3 0-3-1-5 1-9z', coin: 'M12 3a9 9 0 100 18 9 9 0 000-18zM12 7v10M9.5 9.5c0-1 1-1.5 2.5-1.5s2.5.5 2.5 1.5-1 1.5-2.5 1.5-2.5.5-2.5 1.5 1 1.5 2.5 1.5 2.5-.5 2.5-1.5',
  chart: 'M3 20h18M5 16l4-5 4 3 6-8', heart: 'M12 20s-7-4.5-7-10a4 4 0 017-2.5A4 4 0 0119 10c0 5.5-7 10-7 10z', shield: 'M12 3l8 3v6c0 5-4 8-8 9-4-1-8-4-8-9V6z',
  diamond: 'M6 4h12l4 6-10 11L2 10zM2 10h20M9 4l3 6 3-6', rocket: 'M12 2c3 2 5 6 5 10l-2 3H9l-2-3c0-4 2-8 5-10zM9 15l-3 4 4-1M15 15l3 4-4-1M12 9v.01',
  target: 'M12 3a9 9 0 100 18 9 9 0 000-18zM12 7a5 5 0 100 10 5 5 0 000-10zM12 11a1 1 0 100 2 1 1 0 000-2', eye: 'M2 12s4-7 10-7 10 7 10 7-4 7-10 7S2 12 2 12zM12 9a3 3 0 100 6 3 3 0 000-6',
  clock: 'M12 3a9 9 0 100 18 9 9 0 000-18zM12 7v5l3 2', flag: 'M5 21V4M5 4h11l-2 4 2 4H5', book: 'M4 5a2 2 0 012-2h13v17H6a2 2 0 00-2 2zM8 7h7',
  gift: 'M4 10h16v10H4zM3 7h18v3H3zM12 7v13M12 7C9 7 8 3 11 3c2 0 1 4 1 4zM12 7c3 0 4-4 1-4-2 0-1 4-1 4z', users: 'M9 11a3 3 0 100-6 3 3 0 000 6zM3 20c0-3 3-5 6-5s6 2 6 5M17 11a3 3 0 100-6M17 15c3 0 5 2 5 5',
  swords: 'M5 3l9 9M19 3l-9 9M13 14l-4 4M11 14l4 4M4 20l3-3M20 20l-3-3', key: 'M8 15a4 4 0 110-8 4 4 0 010 8zM11 12h10M18 12v4M21 12v3', medal: 'M8 3l4 6 4-6M12 9a6 6 0 100 12 6 6 0 000-12zM12 13v4',
  bull: 'M4 5c1 4 3 5 5 5h6c2 0 4-1 5-5M7 10v4a5 5 0 0010 0v-4M10 15h.01M14 15h.01', mountain: 'M2 20l7-12 4 6 3-4 6 10z', leaf: 'M5 19C5 9 11 4 20 4c0 9-5 15-15 15zM5 19l8-8',
  poll: 'M12 3v9h9a9 9 0 11-9-9zM15 3a9 9 0 016 6h-6z', exchange: 'M4 8h14l-3-3M20 16H6l3 3', chat: 'M4 5h16v11H9l-5 4z', trophy: 'M8 4h8v6a4 4 0 01-8 0zM8 6H4v2a3 3 0 003 3M16 6h4v2a3 3 0 01-3 3M12 14v4M8 20h8',
  sun: 'M12 8a4 4 0 100 8 4 4 0 000-8zM12 2v3M12 19v3M2 12h3M19 12h3M5 5l2 2M17 17l2 2M19 5l-2 2M7 17l-2 2'
};
const TIERC = {1: ['#e7a977', '#8a5a2b'], 2: ['#f1f5f9', '#8a94a6'], 3: ['#fde68a', '#b7791f'], 4: ['#bff3ff', '#3b9fc4'], 5: ['#f0abfc', '#7c3aed', '#22d3ee']};
const TIERN = {1: 'Bronze', 2: 'Silver', 3: 'Gold', 4: 'Platinum', 5: 'Legendary'};
let BDGN = 0;
const burst = () => { let p = []; for (let i = 0; i < 24; i++) { const a = Math.PI * 2 * i / 24 - Math.PI / 2, r = i % 2 ? 19.5 : 23.5; p.push((24 + r * Math.cos(a)).toFixed(1) + ',' + (24 + r * Math.sin(a)).toFixed(1)); } return p.join(' '); };
const BFRAME = {1: '<circle cx="24" cy="24" r="21"/>', 2: '<polygon points="24,2 43,13 43,35 24,46 5,35 5,13"/>', 3: '<path d="M24 2L43 9V26C43 36 35 43 24 46 13 43 5 36 5 26V9Z"/>', 4: '<polygon points="16,3 32,3 45,16 45,32 32,45 16,45 3,32 3,16"/>', 5: `<polygon points="${burst()}"/>`};
function badgeSvg(a, s, locked){
  if (!a) return '';
  s = s || 44; const t = a.tier, id = 'bg' + (++BDGN), cs = TIERC[t] || TIERC[1];
  const stops = cs.map((c, i) => `<stop offset="${Math.round(i * 100 / (cs.length - 1))}%" stop-color="${c}"/>`).join('');
  return `<svg class="bdg t${t}${locked ? ' lk' : ''}" viewBox="0 0 48 48" width="${s}" height="${s}" role="img" aria-label="${esc(a.name)}"><title>${esc(a.name)} (${TIERN[t] || ''}): ${esc(a.descr || '')}</title>
  <defs><linearGradient id="${id}" x1="0" y1="0" x2="1" y2="1">${stops}</linearGradient></defs>
  <g fill="url(#${id})" stroke="rgba(0,0,0,.35)" stroke-width="1">${BFRAME[t] || BFRAME[1]}</g>
  <g fill="#0b1226" transform="translate(24 24) scale(.8) translate(-24 -24)">${BFRAME[t] || BFRAME[1]}</g>
  <g transform="translate(12 12)" fill="none" stroke="${esc(a.color)}" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" style="filter:drop-shadow(0 0 2.5px ${esc(a.color)})"><path d="${GL[a.glyph] || GL.star}"/></g></svg>`;
}
const badgesOf = (u, s) => ((CO[u] || {}).badges || []).slice(0, 3).map(id => badgeSvg(ACHC[id], s)).join('');

nm = (u, s, flat) => {
  const c = CO[u] || {}, ic = itemById(c.icon), bn = flat ? null : itemById(c.banner), bd = badgesOf(u, s && s > 30 ? 34 : 26);
  return `<span class="nm${bn ? ' bn' : ''}"${bn ? ` style="${esc(bannerStyle(bn))}"` : ''}>${avatar(u, s)}${esc(u)}${ic ? iconHtml(ic) : ''}${bd ? `<span class="bdgs">${bd}</span>` : ''}</span>`;
};
lbRow = (i, u, v, s) => {
  const c = CO[u] || {}, bn = itemById(c.banner), fr = isFriend(u);
  return `<a class="lbr${me && u === me.username ? ' mine' : ''}${fr ? ' fr' : ''}" href="#/user/${encodeURIComponent(u)}"${bn ? ` style="${esc(bannerStyle(bn))}"` : ''}><span class="rank r${i < 3 ? i + 1 : 0}">${i + 1}</span><span>${nm(u, s, true)}${fr ? '<span class="chip frc">FRIEND</span>' : ''}${titleChips(u)}</span><span class="val">${v}</span></a>`;
};

function renderChamp(){
  const el = document.getElementById('champ'); if (!el) return;
  const c = TNS && TNS.champion; let dis = false;
  try { dis = c && localStorage.getItem('champ_' + c.id); } catch (e) {}
  if (!c || dis) { el.innerHTML = ''; return; }
  const nameSize = c.name.length > 22 ? 24 : c.name.length > 14 ? 30 : 38;
  el.innerHTML = `<div class="hang"><svg viewBox="0 0 1200 190" preserveAspectRatio="xMidYMin meet" role="img" aria-label="Congratulations ${esc(c.name)}">
    <defs><linearGradient id="hg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff3bf"/><stop offset=".55" stop-color="#f7c948"/><stop offset="1" stop-color="#d99a1f"/></linearGradient>
    <filter id="hs" x="-5%" y="-20%" width="110%" height="150%"><feDropShadow dx="0" dy="6" stdDeviation="6" flood-color="#000" flood-opacity=".45"/></filter>
    <path id="hl1" d="M70 76 Q600 150 1130 76"/><path id="hl2" d="M70 112 Q600 186 1130 112"/></defs>
    <g stroke="#c9a227" stroke-width="3" fill="none"><path d="M70 0V54"/><path d="M1130 0V54"/></g><g fill="#7a5a00"><circle cx="70" cy="54" r="6"/><circle cx="1130" cy="54" r="6"/></g>
    <path d="M70 54Q600 128 1130 54L1148 86 1130 118Q600 192 70 118L52 86Z" fill="url(#hg)" stroke="#8a5a00" stroke-width="2.5" filter="url(#hs)"/>
    <path d="M86 62Q600 134 1114 62M86 110Q600 184 1114 110" fill="none" stroke="#8a5a00" stroke-dasharray="6 6" opacity=".45"/>
    <text font-family="Georgia,serif" font-size="17" font-weight="700" letter-spacing="9" fill="#5b2a00"><textPath href="#hl1" startOffset="50%" text-anchor="middle">CONGRATULATIONS</textPath></text>
    <text font-family="Georgia,serif" font-size="${nameSize}" font-weight="800" fill="#3b1700" stroke="#fff6cf" stroke-width=".8"><textPath href="#hl2" startOffset="50%" text-anchor="middle">${esc(c.name)}</textPath></text></svg>
    <div class="hsub">${esc(c.tournament)} champion</div><button class="g hx" onclick="dismissChamp(${c.id})" aria-label="Dismiss">×</button></div>`;
}
function dismissChamp(id){ try { localStorage.setItem('champ_' + id, '1'); } catch (e) {} renderChamp(); }

function liveBar(){
  if (!TNS) return '';
  let h = '';
  if (TNS.ffa) h += `<div class="card split"><span><span class="chip">FREE-FOR-ALL</span> <b style="font-weight:500">${esc(TNS.ffa.name)}: no cooldowns, no limits until ${when(TNS.ffa.ends_at)}</b></span><a href="#/markets">Trade</a></div>`;
  if (TNS.live) { const l = TNS.live; h += `<div class="card split"><span><span class="chip">MATCH LIVE</span> <b style="font-weight:500">${esc(l.name)} vs ${esc(l.opponents || '')} · <span id="tnt">${mmss(new Date(l.window_end) - Date.now())}</span> left · you ${pct(l.my_pct)}${l.best_other_pct != null ? ', best rival ' + pct(l.best_other_pct) : ''}${l.money === 'real' ? ' · no cooldowns' : ' · tournament cash ' + Math.round(l.cash)}</b></span><a href="#/tournaments/${l.tournament_id}">${l.money === 'sandbox' ? 'Open arena' : 'View'}</a></div>`; }
  else if (TNS.next) h += `<div class="card split"><span><span class="chip">NEXT</span> <b style="font-weight:500">${esc(TNS.next.name)} ${TNS.next.kind === 'match' ? 'match' : TNS.next.kind === 'draft' ? 'draft pick' : 'starts'} ${when(TNS.next.at)}</b></span><a href="#/tournaments/${TNS.next.tournament_id}">View</a></div>`;
  return h;
}
async function pollTn(force){
  if (!me || document.hidden) return;
  const {data} = await sb.rpc('my_tournament_state');
  const sig = JSON.stringify(data || null);
  if (sig === TNSIG && !force) return;
  const was = !!(TNS && (TNS.live || TNS.ffa)), had = TNS && TNS.live, hadChamp = TNS && TNS.champion && TNS.champion.id;
  TNS = data; TNSIG = sig;
  const isNow = !!(TNS && (TNS.live || TNS.ffa));
  const el = document.getElementById('lvbar'); if (el) el.innerHTML = liveBar();
  if (!hadChamp || (TNS && TNS.champion && TNS.champion.id !== hadChamp)) renderChamp();
  const typing = document.activeElement && /^(INPUT|SELECT|TEXTAREA)$/.test(document.activeElement.tagName);
  const onTn = location.hash.startsWith('#/tournaments');
  if (((was !== isNow || (had && !(TNS && TNS.live))) || (onTn && TNS && TNS.live && TNS.live.money === 'sandbox')) && !typing) { AT.tn = 0; render(); }
}
setInterval(pollTn, 15000);
setInterval(() => { const e = document.getElementById('tnt'); if (e && TNS && TNS.live) e.textContent = mmss(new Date(TNS.live.window_end) - Date.now()); }, 1000);
setInterval(() => { if (TNOPEN && !document.hidden && location.hash.startsWith('#/tournaments')) { const t = document.activeElement; if (!(t && /^(INPUT|SELECT|TEXTAREA)$/.test(t.tagName))) tnOpen(TNOPEN, true); } }, 20000);

async function loadSeason(){
  const {data} = await sb.rpc('site_season'); if (!data) return;
  const was = SEASON_NO;
  SEASON_END = new Date(data.ends_at); SEASON_NO = data.number; seasonOver = Date.now() >= SEASON_END;
  if (was && was !== SEASON_NO) { toast('A new season has started! Balances, streaks and open positions were reset.'); bust(true); await load(); }
}
setInterval(() => { if (me && !document.hidden) loadSeason(); }, 60000);

async function checkGiftAlerts(){
  if (!me) return;
  const {data} = await sb.rpc('claim_gift_alerts');
  if (data && data.length) { toast('Gift! ' + data.map(g => g.username + ' sent you ' + (g.kind === 'tokens' ? Math.round(g.amount) + ' tokens' : (g.item_name || 'an item'))).join(', ')); bust(true); load(); }
}
setInterval(() => { if (!document.hidden) checkGiftAlerts(); }, 60000);
async function checkAch(){
  if (!me) return;
  const {data} = await sb.rpc('check_achievements');
  if (data && data.length) {
    AT.ach = 0; bust(true); load();
    openModal(`<h2 style="margin-top:0">Achievement unlocked!</h2><div class="achpop">${data.map(a => `<div class="ap">${badgeSvg(ACHC[a.id] || {id: a.id, name: a.name, tier: a.tier, glyph: 'star', color: '#fbbf24'}, 84)}<b>${esc(a.name)}</b><span class="mut">${TIERN[a.tier]} · +${a.reward} tokens</span></div>`).join('')}</div><p class="mut" style="text-align:center"><a href="#/achievements" onclick="closeModal()">Choose which 3 to show on your banner</a></p>`);
  }
}
setInterval(() => { if (!document.hidden) checkAch(); }, 180000);

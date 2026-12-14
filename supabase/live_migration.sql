-- ==========================================================================
-- EagleEye: social + competition layer (schema, functions and feature content only)
-- Friends and gifts, Head-to-Head, Tournaments (solo/team/group/draft, bracket/FFA,
-- Last Stander), Free-for-all days, Survivor, Polls, Teams, Exchange, Activity feed,
-- Achievements, weekly titles, profile stats, season reset, streak bonus +1%/day,
-- contrarian bonus.
--
-- NO USER DATA IS COPIED. This only creates tables, functions, cron jobs and a few
-- seed rows (achievement catalog, two champion shop items, the season_state row).
--
-- Run once, top to bottom, on a database that already has the base app schema.
-- It replaces these existing functions: trade, resolve_market, leaderboard,
-- leaderboard_plus, cosmetics, user_profile, streak_days, season_end,
-- pay_streak_bonus, my_streak. Needs the pg_cron extension (enabled below).
-- ==========================================================================
create extension if not exists pg_cron;

-- ===== friends_and_gifts =====

create table public.friendships (
  id bigint generated always as identity primary key,
  requester uuid not null references public.profiles(id) on delete cascade,
  addressee uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','accepted')),
  created_at timestamptz not null default now(),
  check (requester <> addressee)
);
create unique index friendships_pair_uq on public.friendships (least(requester, addressee), greatest(requester, addressee));
create index friendships_addressee_idx on public.friendships (addressee);
alter table public.friendships enable row level security;

create table public.gifts (
  id bigint generated always as identity primary key,
  from_id uuid not null references public.profiles(id) on delete cascade,
  to_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('tokens','banner','icon')),
  amount numeric not null default 0,
  item_id text references public.shop_items(id) on delete set null,
  seen boolean not null default false,
  created_at timestamptz not null default now()
);
create index gifts_to_idx on public.gifts (to_id, created_at desc);
create index gifts_from_idx on public.gifts (from_id, created_at desc);
alter table public.gifts enable row level security;

create or replace function public._are_friends(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.friendships f
                  where f.status = 'accepted'
                    and ((f.requester = a and f.addressee = b) or (f.requester = b and f.addressee = a)))
$$;

create or replace function public.friend_request(p_username text) returns text
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_to uuid; f public.friendships%rowtype;
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  select id into v_to from public.profiles where lower(username) = lower(btrim(p_username));
  if v_to is null then raise exception 'No player with that username.'; end if;
  if v_to = v_me then raise exception 'You cannot friend yourself.'; end if;
  select * into f from public.friendships
   where (requester = v_me and addressee = v_to) or (requester = v_to and addressee = v_me);
  if found then
    if f.status = 'accepted' then raise exception 'You are already friends.'; end if;
    if f.requester = v_me then raise exception 'You already sent this player a request.'; end if;
    update public.friendships set status = 'accepted' where id = f.id;
    return 'accepted';
  end if;
  if (select count(*) from public.friendships where requester = v_me and status = 'pending') >= 20 then
    raise exception 'You have 20 pending friend requests already.';
  end if;
  insert into public.friendships (requester, addressee) values (v_me, v_to);
  return 'sent';
end $$;

create or replace function public.friend_respond(p_id bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if not exists (select 1 from public.friendships where id = p_id and addressee = auth.uid() and status = 'pending') then
    raise exception 'Request not found.';
  end if;
  if p_accept then update public.friendships set status = 'accepted' where id = p_id;
  else delete from public.friendships where id = p_id; end if;
end $$;

create or replace function public.friend_remove(p_username text) returns void
language plpgsql security definer set search_path = public as $$
declare v_to uuid;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select id into v_to from public.profiles where lower(username) = lower(btrim(p_username));
  delete from public.friendships
   where (requester = auth.uid() and addressee = v_to) or (requester = v_to and addressee = auth.uid());
end $$;

create or replace function public.my_friends()
returns table(id bigint, username text, status text, created_at timestamptz, show_activity boolean)
language sql stable security definer set search_path = public as $$
  select f.id, p.username::text,
         case when f.status = 'accepted' then 'friend' when f.requester = auth.uid() then 'outgoing' else 'incoming' end,
         f.created_at, p.show_activity
    from public.friendships f
    join public.profiles p on p.id = case when f.requester = auth.uid() then f.addressee else f.requester end
   where auth.uid() in (f.requester, f.addressee)
   order by lower(p.username::text)
$$;

create or replace function public.friend_trades()
returns table(ts timestamptz, username text, market_id bigint, question text, kind text, side text, tokens numeric, price_yes numeric)
language sql stable security definer set search_path = public as $$
  select t.ts, p.username::text, t.market_id, m.question, t.kind, t.side, t.tokens, t.price_yes
    from public.trade_log t
    join public.profiles p on p.id = t.user_id
    join public.markets m on m.id = t.market_id
   where t.kind in ('buy','sell') and p.show_activity
     and t.user_id in (select case when f.requester = auth.uid() then f.addressee else f.requester end
                         from public.friendships f
                        where f.status = 'accepted' and auth.uid() in (f.requester, f.addressee))
   order by t.id desc limit 150
$$;

create or replace function public.send_gift(p_username text, p_kind text, p_amount numeric default null, p_item text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_to uuid; v_bal numeric; it public.shop_items%rowtype; v_sent numeric;
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  select id into v_to from public.profiles where lower(username) = lower(btrim(p_username));
  if v_to is null or not public._are_friends(v_me, v_to) then raise exception 'You can only send gifts to friends.'; end if;
  if p_kind not in ('tokens','banner','icon') then raise exception 'Pick tokens, a banner or an icon.'; end if;
  select balance into v_bal from public.profiles where id = v_me for update;
  if p_kind = 'tokens' then
    if p_amount is null or p_amount < 1 or p_amount <> floor(p_amount) then raise exception 'Gift a whole number of tokens (1 or more).'; end if;
    if p_amount > 500 then raise exception 'One gift can be at most 500 tokens.'; end if;
    select coalesce(sum(amount), 0) into v_sent from public.gifts
     where from_id = v_me and kind = 'tokens' and created_at > now() - interval '24 hours';
    if v_sent + p_amount > 1000 then
      raise exception 'You can gift at most 1,000 tokens per 24 hours (you have sent % so far).', v_sent;
    end if;
    if v_bal < p_amount then raise exception 'You do not have enough tokens.'; end if;
    update public.profiles set balance = balance - p_amount where id = v_me;
    update public.profiles set balance = balance + p_amount where id = v_to;
    insert into public.bonus_awards (user_id, amount, reason)
      values (v_me, -p_amount, 'gift sent'), (v_to, p_amount, 'gift received');
    insert into public.gifts (from_id, to_id, kind, amount) values (v_me, v_to, 'tokens', p_amount);
  else
    select * into it from public.shop_items where id = p_item and kind = p_kind;
    if not found then raise exception 'No such item.'; end if;
    if it.listed is false then raise exception 'This item is not for sale.'; end if;
    if exists (select 1 from public.user_items where user_id = v_to and item_id = p_item) then raise exception 'They already own that one.'; end if;
    if v_bal < it.price then raise exception 'You do not have enough tokens.'; end if;
    update public.profiles set balance = balance - it.price where id = v_me;
    insert into public.user_items (user_id, item_id) values (v_to, p_item);
    insert into public.bonus_awards (user_id, amount, reason) values (v_me, -it.price, 'gift item: ' || p_item);
    insert into public.gifts (from_id, to_id, kind, amount, item_id) values (v_me, v_to, p_kind, it.price, p_item);
  end if;
end $$;

create or replace function public.my_gifts()
returns table(id bigint, direction text, username text, kind text, amount numeric, item_id text, item_name text, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select g.id, case when g.to_id = auth.uid() then 'received' else 'sent' end, p.username::text, g.kind, g.amount, g.item_id, s.name, g.created_at
    from public.gifts g
    join public.profiles p on p.id = case when g.to_id = auth.uid() then g.from_id else g.to_id end
    left join public.shop_items s on s.id = g.item_id
   where auth.uid() in (g.from_id, g.to_id)
   order by g.id desc limit 50
$$;

create or replace function public.claim_gift_alerts()
returns table(username text, kind text, amount numeric, item_name text)
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
    with u as (update public.gifts set seen = true where to_id = auth.uid() and not seen returning from_id, kind, amount, item_id)
    select p.username::text, u.kind, u.amount, s.name
      from u join public.profiles p on p.id = u.from_id left join public.shop_items s on s.id = u.item_id;
end $$;

revoke all on function public._are_friends(uuid, uuid) from public, anon, authenticated;
revoke all on function public.friend_request(text), public.friend_respond(bigint, boolean), public.friend_remove(text), public.my_friends(), public.friend_trades(),
  public.send_gift(text, text, numeric, text), public.my_gifts(), public.claim_gift_alerts() from public, anon;
grant execute on function public.friend_request(text), public.friend_respond(bigint, boolean), public.friend_remove(text), public.my_friends(), public.friend_trades(),
  public.send_gift(text, text, numeric, text), public.my_gifts(), public.claim_gift_alerts() to authenticated;
;

-- ===== head_to_head =====

create table public.h2h (
  id bigint generated always as identity primary key,
  market_id bigint not null references public.markets(id),
  challenger uuid not null references public.profiles(id) on delete cascade,
  opponent uuid not null references public.profiles(id) on delete cascade,
  stake numeric not null check (stake >= 10),
  challenger_side text not null check (challenger_side in ('yes','no')),
  status text not null default 'pending' check (status in ('pending','active','declined','cancelled','expired','resolved','void')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '24 hours',
  accepted_at timestamptz,
  winner uuid references public.profiles(id) on delete set null,
  bonus numeric,
  payout numeric,
  note text,
  check (challenger <> opponent)
);
create index h2h_market_idx on public.h2h (market_id, status);
create index h2h_challenger_idx on public.h2h (challenger);
create index h2h_opponent_idx on public.h2h (opponent);
alter table public.h2h enable row level security;

create or replace function public._h2h_locked(p_uid uuid, p_market bigint) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.h2h where market_id = p_market and status = 'active' and p_uid in (challenger, opponent))
$$;

-- internal: place one side of an accepted Head-to-Head as a normal position (no cooldown, no cash-out until resolved)
create or replace function public._h2h_buy(p_uid uuid, p_market bigint, p_side text, p_tokens numeric, p_charge boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_m public.markets%rowtype; v_yes numeric; v_no numeric; v_p numeric; v_shares numeric;
begin
  select * into v_m from public.markets where id = p_market for update;
  v_yes := v_m.money_yes; v_no := v_m.money_no;
  if not exists (select 1 from public.trade_log where market_id = p_market) then
    insert into public.trade_log (market_id, kind, price_yes) values (p_market, 'open', v_yes / (v_yes + v_no));
  end if;
  if p_side = 'yes' then v_yes := v_yes + p_tokens; v_p := v_yes / (v_yes + v_no);
  else v_no := v_no + p_tokens; v_p := v_no / (v_yes + v_no); end if;
  v_shares := p_tokens / v_p;
  if p_charge then update public.profiles set balance = balance - p_tokens where id = p_uid; end if;
  insert into public.positions (user_id, market_id, side, shares, invested) values (p_uid, p_market, p_side, v_shares, p_tokens);
  update public.markets set money_yes = v_yes, money_no = v_no where id = p_market;
  insert into public.trade_log (market_id, user_id, kind, side, tokens, price_yes)
    values (p_market, p_uid, 'buy', p_side, p_tokens, v_yes / (v_yes + v_no));
end $$;

-- internal: called by resolve_market. The winner already received the normal payout; this adds the same amount of profit again (stake + 2x profit in total).
create or replace function public._h2h_settle(p_market bigint, p_outcome text, p_motw boolean) returns void
language plpgsql security definer set search_path = public as $$
declare r public.h2h%rowtype; v_w uuid; v_sh numeric; v_inv numeric; v_pay numeric; v_bonus numeric;
begin
  for r in select * from public.h2h where market_id = p_market and status = 'active' for update loop
    if p_outcome = 'void' then
      update public.h2h set status = 'void' where id = r.id;
    else
      v_w := case when r.challenger_side = p_outcome then r.challenger else r.opponent end;
      select shares, invested into v_sh, v_inv from public.positions where user_id = v_w and market_id = p_market and side = p_outcome;
      v_pay := coalesce(case when p_motw then 2 * v_sh - v_inv else v_sh end, 0);
      v_bonus := greatest(v_pay - r.stake, 0);
      if v_bonus > 0 then update public.profiles set balance = balance + v_bonus where id = v_w; end if;
      update public.h2h set status = 'resolved', winner = v_w, bonus = v_bonus, payout = v_pay + v_bonus where id = r.id;
    end if;
  end loop;
end $$;

create or replace function public.h2h_create(p_username text, p_market bigint, p_side text, p_stake numeric) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_opp uuid; m public.markets%rowtype; v_bal numeric; v_id bigint;
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  if now() >= public.season_end() then raise exception 'The season has ended.'; end if;
  if p_side not in ('yes','no') then raise exception 'Pick YES or NO.'; end if;
  select id into v_opp from public.profiles where lower(username) = lower(btrim(p_username));
  if v_opp is null then raise exception 'No player with that username.'; end if;
  if v_opp = v_me then raise exception 'You cannot challenge yourself.'; end if;
  if p_stake is null or p_stake < 10 or p_stake <> floor(p_stake) then raise exception 'The stake must be a whole number, at least 10 tokens.'; end if;
  select * into m from public.markets where id = p_market;
  if not found or m.status <> 'open' or (m.closes_at is not null and m.closes_at <= now()) then
    raise exception 'That market is not open for trading.';
  end if;
  if exists (select 1 from public.positions where market_id = p_market and user_id = v_me and shares > 0) then
    raise exception 'You already hold a position in that market. Cash out first.';
  end if;
  if exists (select 1 from public.h2h where market_id = p_market and status in ('pending','active') and v_me in (challenger, opponent)) then
    raise exception 'You already have a Head-to-Head on that market.';
  end if;
  if (select count(*) from public.h2h where challenger = v_me and status = 'pending') >= 5 then
    raise exception 'You already have 5 pending invites.';
  end if;
  select balance into v_bal from public.profiles where id = v_me for update;
  if v_bal < p_stake then raise exception 'You do not have enough tokens.'; end if;
  update public.profiles set balance = balance - p_stake where id = v_me;   -- held until the invite is answered
  insert into public.h2h (market_id, challenger, opponent, stake, challenger_side)
    values (p_market, v_me, v_opp, p_stake, p_side) returning id into v_id;
  return v_id;
end $$;

create or replace function public.h2h_respond(p_id bigint, p_accept boolean) returns text
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); h public.h2h%rowtype; m public.markets%rowtype; v_bal numeric; v_oside text;
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  select * into h from public.h2h where id = p_id for update;
  if not found or h.opponent <> v_me then raise exception 'Invite not found.'; end if;
  if h.status <> 'pending' then raise exception 'That invite is no longer open.'; end if;
  if h.expires_at <= now() then
    update public.profiles set balance = balance + h.stake where id = h.challenger;
    update public.h2h set status = 'expired' where id = p_id;
    return 'That invite expired. The stake went back to the sender.';
  end if;
  if not p_accept then
    update public.profiles set balance = balance + h.stake where id = h.challenger;
    update public.h2h set status = 'declined' where id = p_id;
    return 'Invite declined.';
  end if;
  select * into m from public.markets where id = h.market_id for update;
  if m.status <> 'open' or (m.closes_at is not null and m.closes_at <= now()) or now() >= public.season_end() then
    update public.profiles set balance = balance + h.stake where id = h.challenger;
    update public.h2h set status = 'cancelled', note = 'Market closed' where id = p_id;
    return 'That market is no longer open, so the Head-to-Head was cancelled and the stake returned.';
  end if;
  if exists (select 1 from public.positions where market_id = h.market_id and user_id in (h.challenger, v_me) and shares > 0) then
    update public.profiles set balance = balance + h.stake where id = h.challenger;
    update public.h2h set status = 'cancelled', note = 'Position already held' where id = p_id;
    return 'One of you already holds a position in that market, so the Head-to-Head was cancelled and the stake returned.';
  end if;
  select balance into v_bal from public.profiles where id = v_me for update;
  if v_bal < h.stake then raise exception 'You do not have enough tokens.'; end if;
  v_oside := case when h.challenger_side = 'yes' then 'no' else 'yes' end;
  perform public._h2h_buy(h.challenger, h.market_id, h.challenger_side, h.stake, false);   -- challenger's stake is already held
  perform public._h2h_buy(v_me, h.market_id, v_oside, h.stake, true);
  update public.h2h set status = 'active', accepted_at = now() where id = p_id;
  return 'Head-to-Head is on! Both positions are locked until the market resolves.';
end $$;

create or replace function public.h2h_cancel(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare h public.h2h%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select * into h from public.h2h where id = p_id for update;
  if not found or h.challenger <> auth.uid() then raise exception 'Invite not found.'; end if;
  if h.status <> 'pending' then raise exception 'That invite is no longer open.'; end if;
  update public.profiles set balance = balance + h.stake where id = h.challenger;
  update public.h2h set status = 'cancelled', note = 'Cancelled by sender' where id = p_id;
end $$;

create or replace function public.my_h2h()
returns table(id bigint, market_id bigint, question text, role text, other text, my_side text, stake numeric, status text,
              created_at timestamptz, expires_at timestamptz, winner text, bonus numeric, payout numeric, note text, market_status text, market_outcome text)
language plpgsql security definer set search_path = public as $$
declare r public.h2h%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  for r in select * from public.h2h where status = 'pending' and expires_at <= now() and auth.uid() in (challenger, opponent) for update loop
    update public.profiles set balance = balance + r.stake where id = r.challenger;
    update public.h2h set status = 'expired' where public.h2h.id = r.id;
  end loop;
  return query
    select h.id, h.market_id, m.question,
           case when h.challenger = auth.uid() then 'challenger' else 'opponent' end,
           o.username::text,
           case when h.challenger = auth.uid() then h.challenger_side when h.challenger_side = 'yes' then 'no' else 'yes' end,
           h.stake, h.status, h.created_at, h.expires_at, w.username::text, h.bonus, h.payout, h.note, m.status, m.outcome
      from public.h2h h
      join public.markets m on m.id = h.market_id
      join public.profiles o on o.id = case when h.challenger = auth.uid() then h.opponent else h.challenger end
      left join public.profiles w on w.id = h.winner
     where auth.uid() in (h.challenger, h.opponent)
     order by h.id desc limit 100;
end $$;

revoke all on function public._h2h_locked(uuid, bigint), public._h2h_buy(uuid, bigint, text, numeric, boolean), public._h2h_settle(bigint, text, boolean) from public, anon, authenticated;
revoke all on function public.h2h_create(text, bigint, text, numeric), public.h2h_respond(bigint, boolean), public.h2h_cancel(bigint), public.my_h2h() from public, anon;
grant execute on function public.h2h_create(text, bigint, text, numeric), public.h2h_respond(bigint, boolean), public.h2h_cancel(bigint), public.my_h2h() to authenticated;
;

-- ===== tournaments_and_free_for_all =====

create table public.tournaments (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 3 and 60),
  code text not null unique,
  kind text not null default 'private' check (kind in ('private','sitewide')),
  host uuid not null references public.profiles(id) on delete cascade,
  start_at timestamptz not null,
  duration_minutes int not null check (duration_minutes between 1 and 20),
  round_gap_minutes int not null default 1440 check (round_gap_minutes between 5 and 10080),
  prize_text text check (prize_text is null or char_length(prize_text) <= 120),
  prize_tokens numeric not null default 0 check (prize_tokens >= 0),
  prize_item text references public.shop_items(id) on delete set null,
  max_players int not null default 32 check (max_players between 2 and 256),
  status text not null default 'open' check (status in ('open','running','done','cancelled')),
  current_round int not null default 0,
  round_count int,
  winner uuid references public.profiles(id) on delete set null,
  note text,
  created_at timestamptz not null default now()
);
alter table public.tournaments enable row level security;

create table public.tournament_players (
  tournament_id bigint not null references public.tournaments(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  joined_at timestamptz not null default now(),
  eliminated_round int,
  primary key (tournament_id, user_id)
);
alter table public.tournament_players enable row level security;

create table public.tournament_matches (
  id bigint generated always as identity primary key,
  tournament_id bigint not null references public.tournaments(id) on delete cascade,
  round int not null,
  slot int not null,
  p1 uuid not null references public.profiles(id) on delete cascade,
  p2 uuid references public.profiles(id) on delete cascade,
  window_start timestamptz not null,
  window_end timestamptz not null,
  status text not null default 'scheduled' check (status in ('scheduled','live','done')),
  p1_start numeric, p2_start numeric, p1_end numeric, p2_end numeric,
  p1_trades int, p2_trades int,
  bye boolean not null default false,
  winner uuid references public.profiles(id) on delete set null,
  decided_by text
);
create index tournament_matches_t_idx on public.tournament_matches (tournament_id, round);
create index tournament_matches_live_idx on public.tournament_matches (status, window_start, window_end);
alter table public.tournament_matches enable row level security;

create table public.tournament_market_use (
  match_id bigint not null references public.tournament_matches(id) on delete cascade,
  market_id bigint not null,
  user_id uuid not null,
  primary key (match_id, market_id)
);
alter table public.tournament_market_use enable row level security;

create table public.site_events (
  id bigint generated always as identity primary key,
  kind text not null default 'free_for_all' check (kind in ('free_for_all')),
  name text not null check (char_length(name) between 3 and 60),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  created_by uuid references public.profiles(id) on delete set null,
  cancelled boolean not null default false,
  created_at timestamptz not null default now(),
  check (ends_at > starts_at)
);
alter table public.site_events enable row level security;

create or replace function public._ffa_active() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.site_events where kind = 'free_for_all' and not cancelled and starts_at <= now() and ends_at > now())
$$;

create or replace function public._nw(p_uid uuid) returns numeric
language sql stable security definer set search_path = public as $$
  select coalesce(p.balance, 0) + coalesce((
    select sum(x.shares * (case when x.side = 'yes' then m.money_yes else m.money_no end) / nullif(m.money_yes + m.money_no, 0))
      from public.positions x join public.markets m on m.id = x.market_id
     where x.user_id = p_uid and m.status = 'open' and x.shares > 0
       and not exists (select 1 from public.h2h h where h.status = 'active' and h.market_id = x.market_id and p_uid in (h.challenger, h.opponent))
  ), 0)
  from public.profiles p where p.id = p_uid
$$;

create or replace function public._t_live_match(p_uid uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select m.id from public.tournament_matches m join public.tournaments t on t.id = m.tournament_id
   where m.status = 'live' and m.window_end > now() and t.status = 'running' and p_uid in (m.p1, m.p2)
   order by m.window_end limit 1
$$;

create or replace function public._t_code() returns text
language plpgsql security definer set search_path = public as $$
declare c text;
begin
  loop
    c := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
    exit when not exists (select 1 from public.tournaments where code = c);
  end loop;
  return c;
end $$;

create or replace function public._t_make_round(p_t bigint, p_round int) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; ids uuid[]; n int; i int; v_start timestamptz; v_end timestamptz; v_bye uuid; v_slot int := 0; v_prior uuid[];
begin
  select * into t from public.tournaments where id = p_t;
  if p_round = 1 then
    select array_agg(user_id order by random()) into ids from public.tournament_players where tournament_id = p_t;
    v_start := t.start_at;
  else
    select array_agg(winner order by random()) into ids from public.tournament_matches where tournament_id = p_t and round = p_round - 1;
    v_start := greatest(t.start_at + (p_round - 1) * t.round_gap_minutes * interval '1 minute', now() + interval '20 seconds');
  end if;
  v_end := v_start + t.duration_minutes * interval '1 minute';
  n := cardinality(ids);
  if n % 2 = 1 then
    select array_agg(p1) into v_prior from public.tournament_matches where tournament_id = p_t and bye;
    v_bye := coalesce((select x from unnest(ids) x where x <> all (coalesce(v_prior, '{}'::uuid[])) limit 1), ids[1]);
    ids := array_remove(ids, v_bye);
    v_slot := v_slot + 1;
    insert into public.tournament_matches (tournament_id, round, slot, p1, p2, window_start, window_end, status, winner, bye, decided_by)
      values (p_t, p_round, v_slot, v_bye, null, v_start, v_end, 'done', v_bye, true, 'bye');
  end if;
  i := 1;
  while i < cardinality(ids) loop
    v_slot := v_slot + 1;
    insert into public.tournament_matches (tournament_id, round, slot, p1, p2, window_start, window_end)
      values (p_t, p_round, v_slot, ids[i], ids[i + 1], v_start, v_end);
    i := i + 2;
  end loop;
  update public.tournaments set current_round = p_round where id = p_t;
end $$;

create or replace function public._t_finish_match(p_match bigint) returns void
language plpgsql security definer set search_path = public as $$
declare mt public.tournament_matches%rowtype; e1 numeric; e2 numeric; c1 numeric; c2 numeric; n1 int; n2 int; v_w uuid; v_by text;
begin
  select * into mt from public.tournament_matches where id = p_match for update;
  e1 := public._nw(mt.p1); e2 := public._nw(mt.p2);
  c1 := (e1 - mt.p1_start) / nullif(mt.p1_start, 0);   -- percentage return on the starting balance
  c2 := (e2 - mt.p2_start) / nullif(mt.p2_start, 0);
  select count(*) into n1 from public.trade_log where user_id = mt.p1 and kind in ('buy','sell') and ts >= mt.window_start and ts < mt.window_end;
  select count(*) into n2 from public.trade_log where user_id = mt.p2 and kind in ('buy','sell') and ts >= mt.window_start and ts < mt.window_end;
  if n1 > 0 and n2 = 0 then v_w := mt.p1; v_by := 'no-show';
  elsif n2 > 0 and n1 = 0 then v_w := mt.p2; v_by := 'no-show';
  elsif n1 = 0 and n2 = 0 then v_w := case when random() < .5 then mt.p1 else mt.p2 end; v_by := 'both no-show (coin flip)';
  elsif coalesce(c1, 0) > coalesce(c2, 0) then v_w := mt.p1; v_by := 'higher % return';
  elsif coalesce(c2, 0) > coalesce(c1, 0) then v_w := mt.p2; v_by := 'higher % return';
  else v_w := case when random() < .5 then mt.p1 else mt.p2 end; v_by := 'tie (coin flip)'; end if;
  update public.tournament_matches
     set status = 'done', p1_end = e1, p2_end = e2, p1_trades = n1, p2_trades = n2, winner = v_w, decided_by = v_by
   where id = p_match;
  update public.tournament_players set eliminated_round = mt.round
   where tournament_id = mt.tournament_id and user_id = case when v_w = mt.p1 then mt.p2 else mt.p1 end;
end $$;

create or replace function public.t_tick() returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; mt public.tournament_matches%rowtype; n int; x int; rc int; ids uuid[];
begin
  if not pg_try_advisory_xact_lock(884422) then return; end if;

  -- 1. tournaments whose sign-up time is over
  for t in select * from public.tournaments where status = 'open' and start_at <= now() for update loop
    select count(*) into n from public.tournament_players where tournament_id = t.id;
    if n < 2 then
      update public.tournaments set status = 'cancelled', note = 'Not enough players joined (at least 2 needed).' where id = t.id;
    else
      rc := 0; x := 1; while x < n loop x := x * 2; rc := rc + 1; end loop;
      update public.tournaments set status = 'running', round_count = rc where id = t.id;
      perform public._t_make_round(t.id, 1);
    end if;
  end loop;

  -- 2. matches whose trading window opens
  for mt in select m.* from public.tournament_matches m join public.tournaments tt on tt.id = m.tournament_id
             where m.status = 'scheduled' and m.window_start <= now() and tt.status = 'running' for update of m loop
    update public.tournament_matches set status = 'live', p1_start = public._nw(mt.p1), p2_start = public._nw(mt.p2) where id = mt.id;
  end loop;

  -- 3. matches whose trading window just closed
  for mt in select m.* from public.tournament_matches m join public.tournaments tt on tt.id = m.tournament_id
             where m.status = 'live' and m.window_end <= now() and tt.status = 'running' for update of m loop
    perform public._t_finish_match(mt.id);
  end loop;

  -- 4. finished rounds: next round, or crown the champion
  for t in select * from public.tournaments where status = 'running' loop
    if exists (select 1 from public.tournament_matches where tournament_id = t.id and round = t.current_round)
       and not exists (select 1 from public.tournament_matches where tournament_id = t.id and round = t.current_round and status <> 'done') then
      select array_agg(winner) into ids from public.tournament_matches where tournament_id = t.id and round = t.current_round;
      if cardinality(ids) = 1 then
        update public.tournaments set status = 'done', winner = ids[1] where id = t.id;
        if t.prize_tokens > 0 then
          update public.profiles set balance = balance + t.prize_tokens where id = ids[1];
          insert into public.bonus_awards (user_id, amount, reason) values (ids[1], t.prize_tokens, 'tournament prize: ' || t.name);
        end if;
        if t.prize_item is not null then
          insert into public.user_items (user_id, item_id) values (ids[1], t.prize_item) on conflict do nothing;
        end if;
      else
        perform public._t_make_round(t.id, t.current_round + 1);
      end if;
    end if;
  end loop;
end $$;

create or replace function public.tournament_create(p_name text, p_start timestamptz, p_minutes int, p_gap int, p_prize text, p_max int default 32) returns json
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_id bigint; v_code text;
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  if p_minutes is null or p_minutes < 1 or p_minutes > 20 then raise exception 'Trading time must be between 1 and 20 minutes.'; end if;
  if p_gap is null or p_gap < p_minutes + 2 then raise exception 'Rounds must start at least % minutes apart.', p_minutes + 2; end if;
  if p_start is null or p_start < now() + interval '1 minute' then raise exception 'Pick a start time at least 1 minute from now.'; end if;
  if p_start > now() + interval '30 days' then raise exception 'Start time is too far away (30 days max).'; end if;
  if (select count(*) from public.tournaments where host = v_me and status in ('open','running')) >= 3 then
    raise exception 'You already host 3 active tournaments.';
  end if;
  v_code := public._t_code();
  insert into public.tournaments (name, code, kind, host, start_at, duration_minutes, round_gap_minutes, prize_text, max_players)
    values (btrim(p_name), v_code, 'private', v_me, p_start, p_minutes, p_gap, nullif(btrim(p_prize), ''), least(greatest(coalesce(p_max, 32), 2), 64))
    returning id into v_id;
  insert into public.tournament_players (tournament_id, user_id) values (v_id, v_me);
  return json_build_object('id', v_id, 'code', v_code);
end $$;

create or replace function public.tournament_create_sitewide(p_name text, p_start timestamptz, p_minutes int, p_gap int, p_prize text, p_prize_tokens numeric, p_prize_item text) returns json
language plpgsql security definer set search_path = public as $$
declare v_id bigint; v_code text;
begin
  perform public.require_owner();
  if p_minutes is null or p_minutes < 1 or p_minutes > 20 then raise exception 'Trading time must be between 1 and 20 minutes.'; end if;
  if p_gap is null or p_gap < p_minutes + 2 then raise exception 'Rounds must start at least % minutes apart.', p_minutes + 2; end if;
  if p_start is null or p_start < now() + interval '1 minute' then raise exception 'Pick a start time at least 1 minute from now.'; end if;
  if coalesce(p_prize_tokens, 0) < 0 then raise exception 'Token prize cannot be negative.'; end if;
  if nullif(p_prize_item, '') is not null and not exists (select 1 from public.shop_items where id = p_prize_item) then raise exception 'That prize banner or icon does not exist.'; end if;
  v_code := public._t_code();
  insert into public.tournaments (name, code, kind, host, start_at, duration_minutes, round_gap_minutes, prize_text, prize_tokens, prize_item, max_players)
    values (btrim(p_name), v_code, 'sitewide', auth.uid(), p_start, p_minutes, p_gap, nullif(btrim(p_prize), ''), coalesce(p_prize_tokens, 0), nullif(p_prize_item, ''), 256)
    returning id into v_id;
  return json_build_object('id', v_id, 'code', v_code);
end $$;

create or replace function public.tournament_join(p_code text) returns bigint
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select * into t from public.tournaments where code = upper(btrim(p_code)) for update;
  if not found then raise exception 'No tournament has that code.'; end if;
  if t.status <> 'open' or t.start_at <= now() then raise exception 'Sign-ups for that tournament are closed.'; end if;
  if t.host = auth.uid() and t.kind = 'sitewide' then raise exception 'The host of a site-wide tournament cannot play in it.'; end if;
  if exists (select 1 from public.tournament_players where tournament_id = t.id and user_id = auth.uid()) then raise exception 'You already joined this tournament.'; end if;
  if (select count(*) from public.tournament_players where tournament_id = t.id) >= t.max_players then raise exception 'That tournament is full.'; end if;
  insert into public.tournament_players (tournament_id, user_id) values (t.id, auth.uid());
  return t.id;
end $$;

create or replace function public.tournament_leave(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  select * into t from public.tournaments where id = p_id;
  if not found or t.status <> 'open' or t.start_at <= now() then raise exception 'You can only leave before the tournament starts.'; end if;
  if t.host = auth.uid() then raise exception 'The host cannot leave. Cancel the tournament instead.'; end if;
  delete from public.tournament_players where tournament_id = p_id and user_id = auth.uid();
end $$;

create or replace function public.tournament_cancel(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  select * into t from public.tournaments where id = p_id for update;
  if not found or (t.host <> auth.uid() and not public.is_owner()) then raise exception 'Not allowed.'; end if;
  if t.status not in ('open','running') then raise exception 'That tournament is already over.'; end if;
  update public.tournaments set status = 'cancelled', note = 'Cancelled by the host.' where id = p_id;
end $$;

create or replace function public.tournament_overview() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.start_at desc), '[]'::json) from (
    select t.id, t.name, t.code, t.kind, ph.username::text as host_name, t.host = auth.uid() as is_host, t.start_at, t.duration_minutes, t.round_gap_minutes,
           t.prize_text, t.prize_tokens, t.prize_item, si.name as prize_item_name, t.max_players, t.status, t.current_round, t.round_count, t.note,
           (select count(*) from public.tournament_players tp where tp.tournament_id = t.id)::int as players,
           exists (select 1 from public.tournament_players tp where tp.tournament_id = t.id and tp.user_id = auth.uid()) as joined,
           pw.username::text as winner_name
      from public.tournaments t
      join public.profiles ph on ph.id = t.host
      left join public.profiles pw on pw.id = t.winner
      left join public.shop_items si on si.id = t.prize_item
     where auth.uid() is not null
       and (t.kind = 'sitewide' or t.host = auth.uid()
            or exists (select 1 from public.tournament_players tp where tp.tournament_id = t.id and tp.user_id = auth.uid()))
       and (t.status in ('open','running') or t.created_at > now() - interval '14 days')
  ) x
$$;

create or replace function public.tournament_detail(p_id bigint) returns json
language plpgsql stable security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select * into t from public.tournaments where id = p_id;
  if not found then return null; end if;
  if t.kind <> 'sitewide' and t.host <> auth.uid() and not exists (select 1 from public.tournament_players where tournament_id = p_id and user_id = auth.uid()) then
    raise exception 'Join the tournament with its code to see it.';
  end if;
  return json_build_object(
    'players', coalesce((select json_agg(json_build_object('username', p.username::text, 'eliminated_round', tp.eliminated_round) order by lower(p.username::text))
                           from public.tournament_players tp join public.profiles p on p.id = tp.user_id where tp.tournament_id = p_id), '[]'::json),
    'matches', coalesce((select json_agg(json_build_object(
        'id', m.id, 'round', m.round, 'slot', m.slot, 'status', m.status, 'bye', m.bye,
        'p1', a.username::text, 'p2', b.username::text, 'window_start', m.window_start, 'window_end', m.window_end,
        'p1_pct', case when m.status = 'done' then (m.p1_end - m.p1_start) / nullif(m.p1_start, 0)
                       when m.status = 'live' then (public._nw(m.p1) - m.p1_start) / nullif(m.p1_start, 0) end,
        'p2_pct', case when m.status = 'done' then (m.p2_end - m.p2_start) / nullif(m.p2_start, 0)
                       when m.status = 'live' then (public._nw(m.p2) - m.p2_start) / nullif(m.p2_start, 0) end,
        'p1_trades', m.p1_trades, 'p2_trades', m.p2_trades, 'winner', w.username::text, 'decided_by', m.decided_by) order by m.round, m.slot)
        from public.tournament_matches m
        join public.profiles a on a.id = m.p1 left join public.profiles b on b.id = m.p2 left join public.profiles w on w.id = m.winner
       where m.tournament_id = p_id), '[]'::json));
end $$;

create or replace function public.my_tournament_state() returns json
language plpgsql stable security definer set search_path = public as $$
declare v_me uuid := auth.uid(); mt public.tournament_matches%rowtype; v_live json; v_next json; v_opp uuid;
begin
  if v_me is null then return null; end if;
  select m.* into mt from public.tournament_matches m join public.tournaments t on t.id = m.tournament_id
   where m.status = 'live' and m.window_end > now() and t.status = 'running' and v_me in (m.p1, m.p2) order by m.window_end limit 1;
  if found then
    v_opp := case when mt.p1 = v_me then mt.p2 else mt.p1 end;
    select json_build_object('match_id', mt.id, 'tournament_id', mt.tournament_id, 'name', t.name, 'round', mt.round,
             'opponent', (select username::text from public.profiles where id = v_opp), 'window_end', mt.window_end,
             'my_pct', (public._nw(v_me) - case when mt.p1 = v_me then mt.p1_start else mt.p2_start end) / nullif(case when mt.p1 = v_me then mt.p1_start else mt.p2_start end, 0),
             'opp_pct', (public._nw(v_opp) - case when mt.p1 = v_me then mt.p2_start else mt.p1_start end) / nullif(case when mt.p1 = v_me then mt.p2_start else mt.p1_start end, 0))
      into v_live from public.tournaments t where t.id = mt.tournament_id;
  end if;
  select json_build_object('tournament_id', x.tid, 'name', x.name, 'at', x.at, 'kind', x.k) into v_next from (
    select t.id tid, t.name, t.start_at at, 'signup' k from public.tournaments t
      join public.tournament_players tp on tp.tournament_id = t.id and tp.user_id = v_me where t.status = 'open' and t.start_at > now()
    union all
    select t.id, t.name, m.window_start, 'match' from public.tournament_matches m join public.tournaments t on t.id = m.tournament_id
     where m.status = 'scheduled' and m.window_start > now() and t.status = 'running' and v_me in (m.p1, m.p2)
    order by 3 limit 1) x;
  return json_build_object('live', v_live, 'next', v_next, 'ffa', (select json_build_object('name', e.name, 'ends_at', e.ends_at) from public.site_events e
       where e.kind = 'free_for_all' and not e.cancelled and e.starts_at <= now() and e.ends_at > now() order by e.ends_at limit 1));
end $$;

create or replace function public.ffa_start(p_name text, p_start timestamptz, p_hours numeric) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  perform public.require_owner();
  if p_start is null or p_start < now() - interval '1 minute' then raise exception 'Pick a start time that has not passed.'; end if;
  if p_hours is null or p_hours <= 0 or p_hours > 72 then raise exception 'Length must be between a few minutes and 72 hours.'; end if;
  insert into public.site_events (name, starts_at, ends_at, created_by) values (btrim(p_name), p_start, p_start + p_hours * interval '1 hour', auth.uid()) returning id into v_id;
  return v_id;
end $$;

create or replace function public.ffa_cancel(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_owner();
  update public.site_events set cancelled = true where id = p_id;
end $$;

create or replace function public.site_events_list() returns table(id bigint, name text, starts_at timestamptz, ends_at timestamptz, cancelled boolean)
language sql stable security definer set search_path = public as $$
  select e.id, e.name, e.starts_at, e.ends_at, e.cancelled from public.site_events e
   where auth.uid() is not null and e.ends_at > now() - interval '1 day' order by e.starts_at desc limit 20
$$;

revoke all on function public._ffa_active(), public._nw(uuid), public._t_live_match(uuid), public._t_code(), public._t_make_round(bigint, int), public._t_finish_match(bigint), public.t_tick() from public, anon, authenticated;
revoke all on function public.tournament_create(text, timestamptz, int, int, text, int), public.tournament_create_sitewide(text, timestamptz, int, int, text, numeric, text),
  public.tournament_join(text), public.tournament_leave(bigint), public.tournament_cancel(bigint), public.tournament_overview(), public.tournament_detail(bigint),
  public.my_tournament_state(), public.ffa_start(text, timestamptz, numeric), public.ffa_cancel(bigint), public.site_events_list() from public, anon;
grant execute on function public.tournament_create(text, timestamptz, int, int, text, int), public.tournament_create_sitewide(text, timestamptz, int, int, text, numeric, text),
  public.tournament_join(text), public.tournament_leave(bigint), public.tournament_cancel(bigint), public.tournament_overview(), public.tournament_detail(bigint),
  public.my_tournament_state(), public.ffa_start(text, timestamptz, numeric), public.ffa_cancel(bigint), public.site_events_list() to authenticated;
;

-- ===== hooks_trade_resolve_h2h_tournaments_ffa_contrarian =====

create or replace function public.resolve_market(p_market bigint, p_outcome text)
returns void language plpgsql security definer set search_path to 'public' as $function$
declare m markets%rowtype; r text; v_win int; v_lose int; v_loser text;
begin
  perform public.require_staff();
  if p_outcome not in ('yes','no','void') then raise exception 'Bad outcome'; end if;
  select * into m from markets where id = p_market for update;
  select role into r from profiles where id = auth.uid();
  if r is null or m.id is null or m.status <> 'open' or r not in ('owner','admin') then
    raise exception 'Not allowed'; end if;
  if p_outcome = 'void' then
    update profiles p set balance = p.balance + x.s
    from (select user_id, sum(invested) s from positions where market_id = p_market group by user_id) x
    where x.user_id = p.id;
  elsif m.is_motw then
    update profiles p set balance = p.balance + (2 * x.shares - x.invested)
    from positions x where x.user_id = p.id and x.market_id = p_market and x.side = p_outcome;
  else
    update profiles p set balance = p.balance + x.shares
    from positions x where x.user_id = p.id and x.market_id = p_market and x.side = p_outcome;
  end if;

  -- Head-to-Head: winner gets the same profit again (stake + 2x profit)
  perform public._h2h_settle(p_market, p_outcome, m.is_motw);

  -- Contrarian bonus: you were right and most of the people who bet on this market were on the other side -> +25% of your profit
  if p_outcome <> 'void' then
    v_loser := case when p_outcome = 'yes' then 'no' else 'yes' end;
    select count(distinct user_id) into v_win from trade_log where market_id = p_market and kind = 'buy' and side = p_outcome and user_id is not null;
    select count(distinct user_id) into v_lose from trade_log where market_id = p_market and kind = 'buy' and side = v_loser and user_id is not null;
    if v_lose > v_win then
      with w as (
        select x.user_id, round(0.25 * greatest((case when m.is_motw then 2 * x.shares - x.invested else x.shares end) - x.invested, 0), 2) b
          from positions x where x.market_id = p_market and x.side = p_outcome),
      paid as (update profiles p set balance = p.balance + w.b from w where p.id = w.user_id and w.b > 0 returning p.id, w.b)
      insert into bonus_awards (user_id, amount, reason) select id, b, 'contrarian bonus' from paid;
    end if;
  end if;

  update markets set status = 'resolved', outcome = p_outcome, is_motw = false where id = p_market;
end $function$;

create or replace function public.trade(p_market bigint, p_side text, p_tokens numeric, p_action text)
returns void language plpgsql security definer set search_path to 'public' as $function$
declare
  v_uid uuid := auth.uid();
  v_m public.markets%rowtype;
  v_bal numeric;
  v_last timestamptz;
  v_yes numeric;
  v_no numeric;
  v_side_money numeric;
  v_p numeric;
  v_shares numeric;
  v_pos_shares numeric;
  v_inv numeric;
  v_base numeric;
  v_pay numeric;
  v_tm bigint;
  v_ffa boolean;
begin
  if v_uid is null then raise exception 'Please log in.'; end if;
  if p_side not in ('yes','no') then raise exception 'Side must be yes or no.'; end if;
  if p_action not in ('buy','sell') then raise exception 'Action must be buy or sell.'; end if;
  if now() >= public.season_end() then
    raise exception 'The season has ended. Trading is closed.';
  end if;

  select * into v_m from public.markets where id = p_market for update;
  if not found then raise exception 'Market not found.'; end if;
  if v_m.status <> 'open' then raise exception 'This market is not open.'; end if;
  if v_m.closes_at is not null and v_m.closes_at <= now() then
    raise exception 'Trading is closed on this market.';
  end if;

  select balance into v_bal from public.profiles where id = v_uid for update;
  if not found then raise exception 'Profile not found.'; end if;

  v_tm := public._t_live_match(v_uid);       -- live tournament match? (no cooldowns during the trading window)
  v_ffa := public._ffa_active();             -- free-for-all day? (no cooldowns, no one-position rule)

  if v_tm is not null and exists (select 1 from public.tournament_market_use u where u.match_id = v_tm and u.market_id = p_market and u.user_id <> v_uid) then
    raise exception 'Your opponent already traded this market in this match. Pick a different market.';
  end if;

  if v_tm is null and not v_ffa and coalesce(v_m.cooldown_seconds, 0) > 0 then
    select last_trade_at into v_last from public.cooldowns
     where market_id = p_market and user_id = v_uid;
    if v_last is not null and v_last + v_m.cooldown_seconds * interval '1 second' > clock_timestamp() then
      raise exception 'You are on cooldown for this market.';
    end if;
  end if;

  v_yes := v_m.money_yes;
  v_no  := v_m.money_no;

  if not exists (select 1 from public.trade_log where market_id = p_market) then
    insert into public.trade_log (market_id, kind, price_yes)
    values (p_market, 'open', v_yes / (v_yes + v_no));
  end if;

  if p_action = 'buy' then
    if p_tokens is null or p_tokens < 10 then raise exception 'Minimum bet is 10 tokens.'; end if;
    if p_tokens > v_bal then raise exception 'You do not have enough tokens.'; end if;

    if not v_ffa and exists (select 1 from public.positions
               where market_id = p_market and user_id = v_uid and shares > 0) then
      raise exception 'You already have a position in this market. Cash out first.';
    end if;

    if p_side = 'yes' then
      v_yes := v_yes + p_tokens;
      v_p := v_yes / (v_yes + v_no);
    else
      v_no := v_no + p_tokens;
      v_p := v_no / (v_yes + v_no);
    end if;
    v_shares := p_tokens / v_p;
    v_pay := p_tokens;

    update public.profiles set balance = balance - p_tokens where id = v_uid;

    update public.positions
       set shares = shares + v_shares, invested = invested + p_tokens
     where market_id = p_market and user_id = v_uid and side = p_side;
    if not found then
      insert into public.positions (user_id, market_id, side, shares, invested)
      values (v_uid, p_market, p_side, v_shares, p_tokens);
    end if;

  else
    if public._h2h_locked(v_uid, p_market) then
      raise exception 'This position is locked in a Head-to-Head until the market resolves.';
    end if;
    select shares, invested into v_pos_shares, v_inv from public.positions
     where market_id = p_market and user_id = v_uid and side = p_side for update;
    if not found or v_pos_shares <= 0 then
      raise exception 'You have no position to cash out.';
    end if;

    v_side_money := case when p_side = 'yes' then v_yes else v_no end;
    v_p := v_side_money / (v_yes + v_no);
    v_base := v_pos_shares * v_p;                 -- normal cash-out value

    -- Market of the Week: double the profit, never the loss
    if v_m.is_motw and v_base > v_inv then
      v_pay := v_inv + 2 * (v_base - v_inv);
    else
      v_pay := v_base;
    end if;

    update public.profiles set balance = balance + v_pay where id = v_uid;

    if p_side = 'yes' then v_yes := greatest(1, v_yes - v_base); else v_no := greatest(1, v_no - v_base); end if;

    delete from public.positions
     where market_id = p_market and user_id = v_uid and side = p_side;
  end if;

  update public.markets set money_yes = v_yes, money_no = v_no where id = p_market;

  insert into public.trade_log (market_id, user_id, kind, side, tokens, price_yes)
  values (p_market, v_uid, p_action, p_side, v_pay, v_yes / (v_yes + v_no));

  if v_tm is not null then
    insert into public.tournament_market_use (match_id, market_id, user_id) values (v_tm, p_market, v_uid) on conflict do nothing;
  end if;

  if p_action = 'buy' and v_tm is null and not v_ffa then
    update public.cooldowns set last_trade_at = now()
     where market_id = p_market and user_id = v_uid;
    if not found then
      insert into public.cooldowns (market_id, user_id, last_trade_at)
      values (p_market, v_uid, now());
    end if;
  end if;
end;
$function$;

select cron.unschedule(jobid) from cron.job where jobname = 't_tick';
select cron.schedule('t_tick', '10 seconds', 'select public.t_tick()');
;

-- ===== fixes_and_teams =====

create or replace function public.my_h2h()
returns table(id bigint, market_id bigint, question text, role text, other text, my_side text, stake numeric, status text,
              created_at timestamptz, expires_at timestamptz, winner text, bonus numeric, payout numeric, note text, market_status text, market_outcome text)
language plpgsql security definer set search_path = public as $$
declare r public.h2h%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  for r in select * from public.h2h x where x.status = 'pending' and x.expires_at <= now() and auth.uid() in (x.challenger, x.opponent) for update loop
    update public.profiles set balance = balance + r.stake where public.profiles.id = r.challenger;
    update public.h2h set status = 'expired' where public.h2h.id = r.id;
  end loop;
  return query
    select h.id, h.market_id, m.question,
           case when h.challenger = auth.uid() then 'challenger' else 'opponent' end,
           o.username::text,
           case when h.challenger = auth.uid() then h.challenger_side when h.challenger_side = 'yes' then 'no' else 'yes' end,
           h.stake, h.status, h.created_at, h.expires_at, w.username::text, h.bonus, h.payout, h.note, m.status, m.outcome
      from public.h2h h
      join public.markets m on m.id = h.market_id
      join public.profiles o on o.id = case when h.challenger = auth.uid() then h.opponent else h.challenger end
      left join public.profiles w on w.id = h.winner
     where auth.uid() in (h.challenger, h.opponent)
     order by h.id desc limit 100;
end $$;

create or replace function public.claim_gift_alerts()
returns table(username text, kind text, amount numeric, item_name text)
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
    with u as (update public.gifts g set seen = true where g.to_id = auth.uid() and not g.seen returning g.from_id as f, g.kind as k, g.amount as a, g.item_id as i)
    select p.username::text, u.k, u.a, s.name
      from u join public.profiles p on p.id = u.f left join public.shop_items s on s.id = u.i;
end $$;

create or replace function public.friend_trades()
returns table(ts timestamptz, username text, market_id bigint, question text, kind text, side text, tokens numeric, price_yes numeric)
language sql stable security definer set search_path = public as $$
  select t.ts, p.username::text, t.market_id, m.question, t.kind, t.side, t.tokens, t.price_yes
    from public.trade_log t
    join public.profiles p on p.id = t.user_id
    join public.markets m on m.id = t.market_id
   where t.kind in ('buy','sell')
     and t.user_id in (select case when f.requester = auth.uid() then f.addressee else f.requester end
                         from public.friendships f
                        where f.status = 'accepted' and auth.uid() in (f.requester, f.addressee))
   order by t.id desc limit 150
$$;

create or replace function public.user_profile(p_username text)
returns json language plpgsql stable security definer set search_path to 'public' as $function$
declare v_id uuid; v_show boolean;
begin
  if auth.uid() is null then raise exception 'Not logged in.'; end if;
  select id, show_activity into v_id, v_show from profiles where username = p_username;
  if v_id is null then return null; end if;
  if v_id <> auth.uid() and not v_show and not public._are_friends(auth.uid(), v_id) then
    return json_build_object('username', p_username, 'hidden', true);
  end if;
  return json_build_object(
    'username', p_username, 'hidden', false,
    'trade_count', (select count(*) from trade_log where user_id = v_id and kind in ('buy','sell')),
    'positions', coalesce((select json_agg(json_build_object('market_id', x.market_id, 'side', x.side, 'shares', x.shares, 'invested', x.invested))
      from positions x join markets m on m.id = x.market_id where x.user_id = v_id and x.shares > 0 and m.status = 'open'), '[]'::json),
    'trades', coalesce((select json_agg(json_build_object('ts', t.ts, 'market_id', t.market_id, 'question', m.question, 'kind', t.kind, 'side', t.side, 'tokens', t.tokens, 'price_yes', t.price_yes) order by t.id desc)
      from (select * from trade_log where user_id = v_id and kind in ('buy','sell') order by id desc limit 100) t join markets m on m.id = t.market_id), '[]'::json));
end $function$;

create or replace function public.pay_streak_bonus() returns trigger
language plpgsql security definer set search_path to 'public' as $function$
declare v_cost numeric; v_bonus numeric;
begin
  if new.kind = 'sell' and new.user_id is not null then
    begin
      select l.tokens into v_cost from public.trade_log l
       where l.market_id = new.market_id and l.user_id = new.user_id and l.kind = 'buy' order by l.id desc limit 1;
      v_bonus := round(greatest(0, new.tokens - coalesce(v_cost, new.tokens)) * least(public.streak_days(new.user_id) * 0.01, 0.25), 4);
      if v_bonus > 0 then
        update public.profiles set balance = balance + v_bonus where id = new.user_id;
        insert into public.bonus_awards (user_id, amount, reason) values (new.user_id, v_bonus, 'streak bonus');
      end if;
    exception when others then null;
    end;
  end if;
  return new;
end $function$;

create or replace function public.my_streak()
returns table(streak integer, today_trades integer, bonus_pct numeric, goal integer)
language sql stable security definer set search_path to 'public' as $function$
  select public.streak_days(auth.uid()),
    (select count(*)::int from public.trade_log l where l.user_id = auth.uid() and l.kind in ('buy','sell')
        and (l.ts at time zone 'America/Los_Angeles')::date = (now() at time zone 'America/Los_Angeles')::date),
    least(public.streak_days(auth.uid()) * 1.0, 25.0)::numeric, 5
$function$;

alter table public.markets add column if not exists resolved_at timestamptz;

create table public.teams (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 2 and 24),
  owner uuid not null references public.profiles(id),
  pool numeric not null default 0 check (pool >= 0),
  description text check (description is null or char_length(description) <= 140),
  created_at timestamptz not null default now()
);
create unique index teams_name_uq on public.teams (lower(name));
create table public.team_members (
  team_id bigint not null references public.teams(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('owner','member')),
  contributed numeric not null default 0,
  joined_at timestamptz not null default now(),
  primary key (team_id, user_id),
  unique (user_id)
);
create table public.team_invites (
  id bigint generated always as identity primary key,
  team_id bigint not null references public.teams(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  invited_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (team_id, user_id)
);
create table public.team_positions (
  team_id bigint not null references public.teams(id) on delete cascade,
  market_id bigint not null references public.markets(id),
  side text not null check (side in ('yes','no')),
  shares numeric not null, invested numeric not null,
  primary key (team_id, market_id, side)
);
create table public.team_tx (
  id bigint generated always as identity primary key,
  team_id bigint not null references public.teams(id) on delete cascade,
  user_id uuid references public.profiles(id) on delete set null,
  kind text not null, amount numeric not null default 0, market_id bigint, note text,
  created_at timestamptz not null default now()
);
create index team_tx_idx on public.team_tx (team_id, id desc);
create table public.team_cooldowns (team_id bigint not null references public.teams(id) on delete cascade, market_id bigint not null, last_trade_at timestamptz not null, primary key (team_id, market_id));
create table public.team_achievements (team_id bigint not null references public.teams(id) on delete cascade, ach_id text not null, earned_at timestamptz not null default now(), primary key (team_id, ach_id));
alter table public.teams enable row level security; alter table public.team_members enable row level security; alter table public.team_invites enable row level security;
alter table public.team_positions enable row level security; alter table public.team_tx enable row level security; alter table public.team_cooldowns enable row level security; alter table public.team_achievements enable row level security;

create table public.feed_events (
  id bigint generated always as identity primary key,
  kind text not null, actor uuid references public.profiles(id) on delete set null,
  text text not null, big boolean not null default false, meta jsonb not null default '{}',
  created_at timestamptz not null default now());
create index feed_events_idx on public.feed_events (id desc);
create table public.feed_reactions (event_id bigint not null references public.feed_events(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null check (emoji in ('fire','clap','wow','laugh','skull')), primary key (event_id, user_id, emoji));
create table public.feed_comments (id bigint generated always as identity primary key, event_id bigint not null references public.feed_events(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade, body text not null check (char_length(body) between 1 and 300), created_at timestamptz not null default now());
create index feed_comments_idx on public.feed_comments (event_id, id);
alter table public.feed_events enable row level security; alter table public.feed_reactions enable row level security; alter table public.feed_comments enable row level security;
create or replace function public._feed(p_kind text, p_actor uuid, p_text text, p_big boolean default false, p_meta jsonb default '{}') returns void
language sql security definer set search_path = public as $$ insert into public.feed_events (kind, actor, text, big, meta) values (p_kind, p_actor, p_text, p_big, p_meta) $$;

create or replace function public._team_of(p_uid uuid) returns bigint language sql stable security definer set search_path = public as $$
  select team_id from public.team_members where user_id = p_uid $$;
create or replace function public._team_blocks(p_uid uuid, p_market bigint) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.team_positions tp join public.team_members tm on tm.team_id = tp.team_id
                  where tm.user_id = p_uid and tp.market_id = p_market and tp.shares > 0) $$;
create or replace function public._personal_w(p_uid uuid) returns numeric language sql stable security definer set search_path = public as $$
  select p.balance + coalesce((select sum(x.invested) from public.positions x join public.markets m on m.id = x.market_id where x.user_id = p.id and m.status = 'open'), 0)
    from public.profiles p where p.id = p_uid $$;
create or replace function public._team_total(p_team bigint) returns numeric language sql stable security definer set search_path = public as $$
  select t.pool
       + coalesce((select sum(tp.invested) from public.team_positions tp join public.markets m on m.id = tp.market_id where tp.team_id = t.id and m.status = 'open'), 0)
       + coalesce((select sum(public._personal_w(tm.user_id)) from public.team_members tm where tm.team_id = t.id), 0)
    from public.teams t where t.id = p_team $$;
create or replace function public._team_avg(p_team bigint) returns numeric language sql stable security definer set search_path = public as $$
  select public._team_total(p_team) / greatest((select count(*) from public.team_members where team_id = p_team), 1) $$;

create or replace function public.team_create(p_name text, p_pct numeric) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_id bigint; v_bal numeric; v_amt numeric;
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  if public._team_of(v_me) is not null then raise exception 'You are already on a team. Leave it first.'; end if;
  if p_pct is null or p_pct < 0 or p_pct > 100 then raise exception 'Share between 0 and 100 percent of your balance.'; end if;
  select balance into v_bal from public.profiles where id = v_me for update;
  v_amt := floor(v_bal * p_pct / 100);
  insert into public.teams (name, owner, pool) values (btrim(p_name), v_me, v_amt) returning id into v_id;
  insert into public.team_members (team_id, user_id, role, contributed) values (v_id, v_me, 'owner', v_amt);
  update public.profiles set balance = balance - v_amt where id = v_me;
  insert into public.team_tx (team_id, user_id, kind, amount, note) values (v_id, v_me, 'contribute', v_amt, 'Founded the team');
  perform public._feed('team', v_me, 'founded the team ' || btrim(p_name), false, jsonb_build_object('team', v_id));
  return v_id;
exception when unique_violation then raise exception 'That team name is taken.';
end $$;

create or replace function public.team_invite(p_username text) returns void
language plpgsql security definer set search_path = public as $$
declare v_t bigint := public._team_of(auth.uid()); v_to uuid;
begin
  if v_t is null then raise exception 'You are not on a team.'; end if;
  select id into v_to from public.profiles where lower(username) = lower(btrim(p_username));
  if v_to is null then raise exception 'No player with that username.'; end if;
  if public._team_of(v_to) is not null then raise exception 'That player is already on a team.'; end if;
  insert into public.team_invites (team_id, user_id, invited_by) values (v_t, v_to, auth.uid()) on conflict do nothing;
end $$;

create or replace function public.team_invite_respond(p_id bigint, p_accept boolean, p_pct numeric default 0) returns void
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); i public.team_invites%rowtype; v_bal numeric; v_amt numeric; v_name text;
begin
  select * into i from public.team_invites where id = p_id and user_id = v_me;
  if not found then raise exception 'Invite not found.'; end if;
  delete from public.team_invites where id = p_id;
  if not p_accept then return; end if;
  if public._team_of(v_me) is not null then raise exception 'You are already on a team.'; end if;
  if p_pct is null or p_pct < 0 or p_pct > 100 then raise exception 'Share between 0 and 100 percent of your balance.'; end if;
  select balance into v_bal from public.profiles where id = v_me for update;
  v_amt := floor(v_bal * p_pct / 100);
  insert into public.team_members (team_id, user_id, contributed) values (i.team_id, v_me, v_amt);
  update public.profiles set balance = balance - v_amt where id = v_me;
  update public.teams set pool = pool + v_amt where id = i.team_id returning name into v_name;
  insert into public.team_tx (team_id, user_id, kind, amount, note) values (i.team_id, v_me, 'contribute', v_amt, 'Joined the team');
  delete from public.team_invites where user_id = v_me;
  perform public._feed('team', v_me, 'joined the team ' || v_name, false, jsonb_build_object('team', i.team_id));
end $$;

create or replace function public.team_contribute(p_amount numeric) returns void
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_t bigint := public._team_of(auth.uid()); v_bal numeric;
begin
  if v_t is null then raise exception 'You are not on a team.'; end if;
  if p_amount is null or p_amount < 1 or p_amount <> floor(p_amount) then raise exception 'Contribute a whole number of tokens.'; end if;
  select balance into v_bal from public.profiles where id = v_me for update;
  if v_bal < p_amount then raise exception 'You do not have enough tokens.'; end if;
  update public.profiles set balance = balance - p_amount where id = v_me;
  update public.teams set pool = pool + p_amount where id = v_t;
  update public.team_members set contributed = contributed + p_amount where team_id = v_t and user_id = v_me;
  insert into public.team_tx (team_id, user_id, kind, amount, note) values (v_t, v_me, 'contribute', p_amount, 'Added to the pool');
end $$;

create or replace function public._team_remove(p_team bigint, p_user uuid, p_reason text) returns void
language plpgsql security definer set search_path = public as $$
declare tt public.teams%rowtype; m public.team_members%rowtype; v_total numeric; v_pay numeric; v_n int; v_new uuid;
begin
  select * into tt from public.teams where id = p_team for update;
  select * into m from public.team_members where team_id = p_team and user_id = p_user;
  if not found then raise exception 'Not a member.'; end if;
  select count(*) into v_n from public.team_members where team_id = p_team;
  select coalesce(sum(contributed), 0) into v_total from public.team_members where team_id = p_team;
  if v_n = 1 then
    if exists (select 1 from public.team_positions where team_id = p_team) then raise exception 'Cash out the team''s open positions before the last member leaves.'; end if;
    update public.profiles set balance = balance + tt.pool where id = p_user;
    delete from public.team_members where team_id = p_team and user_id = p_user;
    delete from public.teams where id = p_team;
    return;
  end if;
  v_pay := case when v_total > 0 then floor(tt.pool * m.contributed / v_total) else 0 end;
  update public.profiles set balance = balance + v_pay where id = p_user;
  update public.teams set pool = pool - v_pay where id = p_team;
  delete from public.team_members where team_id = p_team and user_id = p_user;
  insert into public.team_tx (team_id, user_id, kind, amount, note) values (p_team, p_user, 'withdraw', v_pay, p_reason);
  if tt.owner = p_user then
    select user_id into v_new from public.team_members where team_id = p_team order by joined_at limit 1;
    update public.teams set owner = v_new where id = p_team;
    update public.team_members set role = 'owner' where team_id = p_team and user_id = v_new;
  end if;
end $$;

create or replace function public.team_leave() returns void language plpgsql security definer set search_path = public as $$
declare v_t bigint := public._team_of(auth.uid());
begin
  if v_t is null then raise exception 'You are not on a team.'; end if;
  perform public._team_remove(v_t, auth.uid(), 'Left the team');
end $$;

create or replace function public.team_kick(p_username text) returns void language plpgsql security definer set search_path = public as $$
declare v_t bigint := public._team_of(auth.uid()); v_u uuid;
begin
  if v_t is null or not exists (select 1 from public.teams where id = v_t and owner = auth.uid()) then raise exception 'Only the team owner can remove members.'; end if;
  select id into v_u from public.profiles where lower(username) = lower(btrim(p_username));
  if v_u is null or v_u = auth.uid() or public._team_of(v_u) is distinct from v_t then raise exception 'That player is not a removable member of your team.'; end if;
  perform public._team_remove(v_t, v_u, 'Removed by the owner');
end $$;

create or replace function public.team_trade(p_market bigint, p_side text, p_tokens numeric, p_action text) returns void
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_t bigint := public._team_of(auth.uid()); tt public.teams%rowtype; m public.markets%rowtype;
  v_yes numeric; v_no numeric; v_p numeric; v_shares numeric; v_inv numeric; v_base numeric; v_pay numeric; v_last timestamptz; v_ffa boolean := public._ffa_active();
begin
  if v_uid is null or v_t is null then raise exception 'You are not on a team.'; end if;
  if p_side not in ('yes','no') or p_action not in ('buy','sell') then raise exception 'Bad request.'; end if;
  if now() >= public.season_end() then raise exception 'The season has ended. Trading is closed.'; end if;
  select * into m from public.markets where id = p_market for update;
  if not found or m.status <> 'open' or (m.closes_at is not null and m.closes_at <= now()) then raise exception 'This market is not open for trading.'; end if;
  select * into tt from public.teams where id = v_t for update;
  if p_action = 'buy' and exists (select 1 from public.positions x join public.team_members tm on tm.user_id = x.user_id where tm.team_id = v_t and x.market_id = p_market and x.shares > 0) then
    raise exception 'A team member already holds a personal position in this market.';
  end if;
  if not v_ffa and coalesce(m.cooldown_seconds, 0) > 0 then
    select last_trade_at into v_last from public.team_cooldowns where team_id = v_t and market_id = p_market;
    if v_last is not null and v_last + m.cooldown_seconds * interval '1 second' > clock_timestamp() then raise exception 'The team is on cooldown for this market.'; end if;
  end if;
  v_yes := m.money_yes; v_no := m.money_no;
  if not exists (select 1 from public.trade_log where market_id = p_market) then
    insert into public.trade_log (market_id, kind, price_yes) values (p_market, 'open', v_yes / (v_yes + v_no));
  end if;
  if p_action = 'buy' then
    if p_tokens is null or p_tokens < 10 then raise exception 'Minimum bet is 10 tokens.'; end if;
    if p_tokens > tt.pool then raise exception 'The team pool does not have enough tokens.'; end if;
    if not v_ffa and exists (select 1 from public.team_positions where team_id = v_t and market_id = p_market and shares > 0) then raise exception 'The team already has a position in this market. Cash out first.'; end if;
    if p_side = 'yes' then v_yes := v_yes + p_tokens; v_p := v_yes / (v_yes + v_no); else v_no := v_no + p_tokens; v_p := v_no / (v_yes + v_no); end if;
    v_shares := p_tokens / v_p; v_pay := p_tokens;
    update public.teams set pool = pool - p_tokens where id = v_t;
    update public.team_positions set shares = shares + v_shares, invested = invested + p_tokens where team_id = v_t and market_id = p_market and side = p_side;
    if not found then insert into public.team_positions (team_id, market_id, side, shares, invested) values (v_t, p_market, p_side, v_shares, p_tokens); end if;
  else
    select shares, invested into v_shares, v_inv from public.team_positions where team_id = v_t and market_id = p_market and side = p_side for update;
    if not found then raise exception 'The team has no position to cash out.'; end if;
    v_p := (case when p_side = 'yes' then v_yes else v_no end) / (v_yes + v_no);
    v_base := v_shares * v_p;
    v_pay := case when m.is_motw and v_base > v_inv then v_inv + 2 * (v_base - v_inv) else v_base end;
    update public.teams set pool = pool + v_pay where id = v_t;
    if p_side = 'yes' then v_yes := greatest(1, v_yes - v_base); else v_no := greatest(1, v_no - v_base); end if;
    delete from public.team_positions where team_id = v_t and market_id = p_market and side = p_side;
  end if;
  update public.markets set money_yes = v_yes, money_no = v_no where id = p_market;
  insert into public.trade_log (market_id, user_id, kind, side, tokens, price_yes) values (p_market, null, p_action, p_side, v_pay, v_yes / (v_yes + v_no));
  insert into public.team_tx (team_id, user_id, kind, amount, market_id, note) values (v_t, v_uid, p_action, v_pay, p_market, upper(p_side));
  if p_action = 'buy' and not v_ffa then
    insert into public.team_cooldowns (team_id, market_id, last_trade_at) values (v_t, p_market, now())
      on conflict (team_id, market_id) do update set last_trade_at = excluded.last_trade_at;
  end if;
end $$;

create or replace function public._team_settle(p_market bigint, p_outcome text, p_motw boolean) returns void
language plpgsql security definer set search_path = public as $$
declare r public.team_positions%rowtype; v_pay numeric;
begin
  for r in select * from public.team_positions where market_id = p_market loop
    if p_outcome = 'void' then v_pay := r.invested;
    elsif r.side = p_outcome then v_pay := case when p_motw then 2 * r.shares - r.invested else r.shares end;
    else v_pay := 0; end if;
    if v_pay > 0 then update public.teams set pool = pool + v_pay where id = r.team_id; end if;
    insert into public.team_tx (team_id, kind, amount, market_id, note)
      values (r.team_id, case when p_outcome = 'void' then 'refund' when v_pay > 0 then 'win' else 'loss' end, v_pay, p_market, upper(r.side));
  end loop;
  delete from public.team_positions where market_id = p_market;
end $$;

create or replace function public.my_team() returns json language plpgsql stable security definer set search_path = public as $$
declare v_t bigint := public._team_of(auth.uid()); tt public.teams%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if v_t is null then
    return json_build_object('team', null, 'invites', coalesce((select json_agg(json_build_object('id', i.id, 'team', t.name, 'team_id', t.id, 'members', (select count(*) from public.team_members where team_id = t.id), 'by', (select username::text from public.profiles where id = i.invited_by)) order by i.id desc)
        from public.team_invites i join public.teams t on t.id = i.team_id where i.user_id = auth.uid()), '[]'::json));
  end if;
  select * into tt from public.teams where id = v_t;
  return json_build_object(
    'team', json_build_object('id', tt.id, 'name', tt.name, 'description', tt.description, 'pool', tt.pool, 'is_owner', tt.owner = auth.uid(),
        'total', public._team_total(v_t), 'avg', public._team_avg(v_t),
        'invested', coalesce((select sum(tp.invested) from public.team_positions tp where tp.team_id = v_t), 0)),
    'members', coalesce((select json_agg(json_build_object('username', p.username::text, 'role', tm.role, 'contributed', tm.contributed, 'worth', public._personal_w(tm.user_id)) order by tm.joined_at)
        from public.team_members tm join public.profiles p on p.id = tm.user_id where tm.team_id = v_t), '[]'::json),
    'positions', coalesce((select json_agg(json_build_object('market_id', tp.market_id, 'side', tp.side, 'shares', tp.shares, 'invested', tp.invested))
        from public.team_positions tp join public.markets m on m.id = tp.market_id where tp.team_id = v_t and m.status = 'open'), '[]'::json),
    'tx', coalesce((select json_agg(json_build_object('ts', x.created_at, 'kind', x.kind, 'amount', x.amount, 'market_id', x.market_id, 'note', x.note, 'username', (select username::text from public.profiles where id = x.user_id)) order by x.id desc)
        from (select * from public.team_tx where team_id = v_t order by id desc limit 60) x), '[]'::json),
    'achievements', coalesce((select json_agg(ta.ach_id) from public.team_achievements ta where ta.team_id = v_t), '[]'::json),
    'invited', coalesce((select json_agg((select username::text from public.profiles where id = i.user_id)) from public.team_invites i where i.team_id = v_t), '[]'::json));
end $$;

create or replace function public.team_board() returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.avg desc), '[]'::json) from (
    select t.id, t.name, (select count(*) from public.team_members where team_id = t.id)::int as members, public._team_total(t.id) as total, public._team_avg(t.id) as avg,
           (select coalesce(json_agg(p.username::text order by p.username::text), '[]'::json) from public.profiles p join public.team_members tm on tm.user_id = p.id where tm.team_id = t.id) as names,
           (select count(*) from public.team_achievements where team_id = t.id)::int as achievements
      from public.teams t) x $$;

create or replace function public.leaderboard() returns table(username text, score numeric)
language sql security definer set search_path to 'public' as $function$
  select p.username, coalesce(case when tm.team_id is not null then public._team_avg(tm.team_id) end, public._personal_w(p.id)) as score
  from profiles p join auth.users u on u.id = p.id left join public.team_members tm on tm.user_id = p.id
  where u.email_confirmed_at is not null order by score desc $function$;

create or replace function public.leaderboard_plus() returns table(username text, score numeric, trades integer, profit numeric)
language sql stable security definer set search_path to 'public' as $function$
  with s as (
    select p.id, p.username, coalesce(case when tm.team_id is not null then public._team_avg(tm.team_id) end, public._personal_w(p.id)) as w
    from profiles p join auth.users u on u.id = p.id left join public.team_members tm on tm.user_id = p.id
    where u.email_confirmed_at is not null)
  select s.username, s.w,
         (select count(*)::int from trade_log t where t.user_id = s.id and t.kind in ('buy','sell')),
         s.w - 1000 - coalesce((select sum(b.amount) from bonus_awards b where b.user_id = s.id and b.reason not like 'streak%'), 0)
  from s $function$;

revoke all on function public._feed(text, uuid, text, boolean, jsonb), public._team_of(uuid), public._team_blocks(uuid, bigint), public._personal_w(uuid), public._team_total(bigint), public._team_avg(bigint), public._team_remove(bigint, uuid, text), public._team_settle(bigint, text, boolean) from public, anon, authenticated;
revoke all on function public.team_create(text, numeric), public.team_invite(text), public.team_invite_respond(bigint, boolean, numeric), public.team_contribute(numeric), public.team_leave(), public.team_kick(text), public.team_trade(bigint, text, numeric, text), public.my_team(), public.team_board() from public, anon;
grant execute on function public.team_create(text, numeric), public.team_invite(text), public.team_invite_respond(bigint, boolean, numeric), public.team_contribute(numeric), public.team_leave(), public.team_kick(text), public.team_trade(bigint, text, numeric, text), public.my_team(), public.team_board() to authenticated;
;

-- ===== tournaments_v2 =====

drop function if exists public.tournament_create(text, timestamptz, int, int, text, int);
drop function if exists public.tournament_create_sitewide(text, timestamptz, int, int, text, numeric, text);
drop function if exists public.tournament_join(text); drop function if exists public.tournament_leave(bigint); drop function if exists public.tournament_cancel(bigint);
drop function if exists public.tournament_overview(); drop function if exists public.tournament_detail(bigint); drop function if exists public.my_tournament_state();
drop function if exists public.t_tick(); drop function if exists public._t_make_round(bigint, int); drop function if exists public._t_finish_match(bigint); drop function if exists public._t_live_match(uuid);
drop table public.tournament_market_use, public.tournament_matches, public.tournament_players, public.tournaments cascade;

insert into public.shop_items (id, kind, name, price, art, sort, listed) values
  ('bn_champion', 'banner', 'Tournament Champion', 99999999, 'background:linear-gradient(90deg,#92400e,#f59e0b,#fff4c2,#f59e0b,#92400e);color:#2b1200;box-shadow:0 0 18px #fbbf24cc', 95, false),
  ('ic_champion', 'icon', 'Champion Crown', 99999999, '👑', 96, false)
on conflict (id) do nothing;

create table public.site_announcements (
  id bigint generated always as identity primary key, kind text not null default 'champion', name text not null, title text not null,
  tournament_id bigint, created_at timestamptz not null default now(), expires_at timestamptz not null default now() + interval '48 hours');
alter table public.site_announcements enable row level security;

create table public.tournaments (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 3 and 60),
  code text not null unique,
  kind text not null default 'private' check (kind in ('private','sitewide')),
  host uuid not null references public.profiles(id) on delete cascade,
  entrants text not null default 'solo' check (entrants in ('solo','team','group','draft')),
  format text not null default 'bracket' check (format in ('bracket','ffa')),
  money text not null default 'real' check (money in ('real','sandbox')),
  bankroll numeric not null default 1000 check (bankroll between 100 and 100000),
  preset text not null default 'custom',
  start_at timestamptz not null,
  duration_minutes int not null check (duration_minutes between 1 and 20),
  round_gap_minutes int not null default 1440 check (round_gap_minutes between 5 and 10080),
  prize_text text check (prize_text is null or char_length(prize_text) <= 120),
  prize_tokens numeric not null default 0 check (prize_tokens >= 0),
  prize_item text references public.shop_items(id) on delete set null,
  champion_prize boolean not null default false,
  invite_only boolean not null default false,
  seeding text not null default 'random' check (seeding in ('random','balance')),
  max_bet_pct numeric check (max_bet_pct is null or (max_bet_pct > 0 and max_bet_pct <= 100)),
  markets_only jsonb,
  max_players int not null default 32 check (max_players between 2 and 256),
  status text not null default 'open' check (status in ('open','drafting','running','done','cancelled')),
  current_round int not null default 0, round_count int,
  winner_entry bigint, note text,
  pick_seconds int not null default 90 check (pick_seconds between 15 and 600),
  draft_turn int not null default 0, draft_deadline timestamptz, draft_order jsonb,
  created_at timestamptz not null default now(),
  check (money = 'sandbox' or entrants = 'solo')
);
create table public.t_players (tournament_id bigint not null references public.tournaments(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade, joined_at timestamptz not null default now(), primary key (tournament_id, user_id));
create table public.t_user_invites (id bigint generated always as identity primary key, tournament_id bigint not null references public.tournaments(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade, invited_by uuid references public.profiles(id) on delete set null, created_at timestamptz not null default now(), unique (tournament_id, user_id));
create table public.t_entries (
  id bigint generated always as identity primary key,
  tournament_id bigint not null references public.tournaments(id) on delete cascade,
  kind text not null check (kind in ('user','team','group')),
  user_id uuid references public.profiles(id) on delete cascade, team_id bigint references public.teams(id) on delete cascade,
  label text not null, eliminated_round int, captain uuid references public.profiles(id) on delete set null
);
create index t_entries_t_idx on public.t_entries (tournament_id);
create table public.t_entry_members (entry_id bigint not null references public.t_entries(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade, primary key (entry_id, user_id));
create index t_entry_members_u_idx on public.t_entry_members (user_id);
create table public.t_invites (id bigint generated always as identity primary key, tournament_id bigint not null references public.tournaments(id) on delete cascade, team_id bigint not null references public.teams(id) on delete cascade, created_at timestamptz not null default now(), unique (tournament_id, team_id));
create table public.t_matches (
  id bigint generated always as identity primary key,
  tournament_id bigint not null references public.tournaments(id) on delete cascade,
  round int not null, slot int not null,
  window_start timestamptz not null, window_end timestamptz not null,
  status text not null default 'scheduled' check (status in ('scheduled','live','done')),
  bye boolean not null default false, winner_entry bigint, decided_by text
);
create index t_matches_idx on public.t_matches (tournament_id, round);
create index t_matches_live_idx on public.t_matches (status, window_start, window_end);
create table public.t_match_entries (
  match_id bigint not null references public.t_matches(id) on delete cascade,
  entry_id bigint not null references public.t_entries(id) on delete cascade,
  start_val numeric, end_val numeric, trades int not null default 0, cash numeric, place int,
  primary key (match_id, entry_id)
);
create table public.t_positions (
  match_id bigint not null references public.t_matches(id) on delete cascade, entry_id bigint not null, market_id bigint not null references public.markets(id),
  side text not null check (side in ('yes','no')), shares numeric not null, invested numeric not null,
  primary key (match_id, entry_id, market_id, side)
);
create table public.t_picks (id bigint generated always as identity primary key, tournament_id bigint not null references public.tournaments(id) on delete cascade, pick_no int not null, entry_id bigint not null, user_id uuid not null, picked_at timestamptz not null default now());
alter table public.tournaments enable row level security; alter table public.t_players enable row level security; alter table public.t_user_invites enable row level security; alter table public.t_entries enable row level security; alter table public.t_entry_members enable row level security;
alter table public.t_invites enable row level security; alter table public.t_matches enable row level security; alter table public.t_match_entries enable row level security; alter table public.t_positions enable row level security; alter table public.t_picks enable row level security;

create or replace function public._t_entry_val(p_match bigint, p_entry bigint) returns numeric
language sql stable security definer set search_path = public as $$
  select case when t.money = 'real' then public._nw((select user_id from public.t_entries where id = p_entry))
    else coalesce(me.cash, 0) + coalesce((select sum(case when m.status = 'open' then tp.shares * (case when tp.side = 'yes' then m.money_yes else m.money_no end) / nullif(m.money_yes + m.money_no, 0)
                                                           when m.status = 'resolved' and m.outcome = tp.side then tp.shares
                                                           when m.status = 'void' then tp.invested else 0 end)
         from public.t_positions tp join public.markets m on m.id = tp.market_id where tp.match_id = p_match and tp.entry_id = p_entry), 0) end
  from public.t_match_entries me join public.t_matches mm on mm.id = me.match_id join public.tournaments t on t.id = mm.tournament_id
 where me.match_id = p_match and me.entry_id = p_entry $$;

create or replace function public._t_entry_weight(p_entry bigint) returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(sum(public._personal_w(em.user_id)), 0) from public.t_entry_members em where em.entry_id = p_entry $$;

create or replace function public._t_live_match(p_uid uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select m.id from public.t_matches m join public.tournaments t on t.id = m.tournament_id
    join public.t_match_entries me on me.match_id = m.id join public.t_entry_members em on em.entry_id = me.entry_id
   where m.status = 'live' and m.window_end > now() and t.status = 'running' and t.money = 'real' and em.user_id = p_uid
   order by m.window_end limit 1 $$;

create or replace function public._t_pool(p_t bigint) returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(tp.user_id order by random()), '{}') from public.t_players tp
   where tp.tournament_id = p_t and not exists (select 1 from public.t_entry_members em join public.t_entries e on e.id = em.entry_id where e.tournament_id = p_t and em.user_id = tp.user_id) $$;

create or replace function public._t_make_round(p_t bigint, p_round int) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; ids bigint[]; nw bigint[]; n int; i int; v_start timestamptz; v_end timestamptz; v_bye bigint; v_slot int := 0; v_prior bigint[]; v_m bigint;
begin
  select * into t from public.tournaments where id = p_t;
  if p_round = 1 then
    if t.seeding = 'balance' then
      select array_agg(id order by public._t_entry_weight(id) desc) into ids from public.t_entries where tournament_id = p_t;
      n := cardinality(ids); nw := '{}';
      for i in 1..n / 2 loop nw := nw || ids[i] || ids[n + 1 - i]; end loop;
      if n % 2 = 1 then nw := nw || ids[(n + 1) / 2]; end if;
      ids := nw;
    else
      select array_agg(id order by random()) into ids from public.t_entries where tournament_id = p_t;
    end if;
    v_start := t.start_at;
  else
    select array_agg(winner_entry order by random()) into ids from public.t_matches where tournament_id = p_t and round = p_round - 1;
    v_start := greatest(t.start_at + (p_round - 1) * t.round_gap_minutes * interval '1 minute', now() + interval '20 seconds');
  end if;
  v_end := v_start + t.duration_minutes * interval '1 minute';
  n := cardinality(ids);
  if t.format = 'ffa' then
    insert into public.t_matches (tournament_id, round, slot, window_start, window_end) values (p_t, 1, 1, v_start, v_end) returning id into v_m;
    insert into public.t_match_entries (match_id, entry_id) select v_m, unnest(ids);
  else
    if n % 2 = 1 then
      select array_agg(me.entry_id) into v_prior from public.t_matches mm join public.t_match_entries me on me.match_id = mm.id where mm.tournament_id = p_t and mm.bye;
      v_bye := coalesce((select x from unnest(ids) x where x <> all (coalesce(v_prior, '{}'::bigint[])) limit 1), ids[1]);
      ids := array_remove(ids, v_bye); v_slot := v_slot + 1;
      insert into public.t_matches (tournament_id, round, slot, window_start, window_end, status, bye, winner_entry, decided_by) values (p_t, p_round, v_slot, v_start, v_end, 'done', true, v_bye, 'bye') returning id into v_m;
      insert into public.t_match_entries (match_id, entry_id) values (v_m, v_bye);
    end if;
    i := 1;
    while i < cardinality(ids) loop
      v_slot := v_slot + 1;
      insert into public.t_matches (tournament_id, round, slot, window_start, window_end) values (p_t, p_round, v_slot, v_start, v_end) returning id into v_m;
      insert into public.t_match_entries (match_id, entry_id) values (v_m, ids[i]), (v_m, ids[i + 1]);
      i := i + 2;
    end loop;
  end if;
  update public.tournaments set current_round = p_round where id = p_t;
end $$;

create or replace function public._t_begin(p_t bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; n int; rc int := 0; x int := 1;
begin
  select * into t from public.tournaments where id = p_t;
  select count(*) into n from public.t_entries where tournament_id = p_t;
  if t.format = 'bracket' then while x < n loop x := x * 2; rc := rc + 1; end loop; else rc := 1; end if;
  update public.tournaments set status = 'running', round_count = rc where id = p_t;
  perform public._t_make_round(p_t, 1);
  if t.kind = 'sitewide' then perform public._feed('tournament', null, 'The tournament "' || t.name || '" has started with ' || n || ' ' || case when t.entrants = 'solo' then 'players' else 'teams' end || '!', true, jsonb_build_object('tournament', p_t)); end if;
end $$;

create or replace function public._t_pick(p_t bigint, p_user uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; v_teams int; v_k int; v_idx int; v_entry bigint;
begin
  select * into t from public.tournaments where id = p_t for update;
  v_teams := jsonb_array_length(t.draft_order);
  v_k := t.draft_turn;
  v_idx := case when (v_k / v_teams) % 2 = 0 then v_k % v_teams else v_teams - 1 - (v_k % v_teams) end;
  v_entry := (t.draft_order ->> v_idx)::bigint;
  insert into public.t_entry_members (entry_id, user_id) values (v_entry, p_user);
  insert into public.t_picks (tournament_id, pick_no, entry_id, user_id) values (p_t, v_k + 1, v_entry, p_user);
  update public.tournaments set draft_turn = v_k + 1, draft_deadline = now() + pick_seconds * interval '1 second' where id = p_t;
  if cardinality(public._t_pool(p_t)) = 0 then
    update public.tournaments set start_at = now() + interval '45 seconds' where id = p_t;
    perform public._t_begin(p_t);
  end if;
end $$;

create or replace function public._t_finish_match(p_match bigint) returns void
language plpgsql security definer set search_path = public as $$
declare mt public.t_matches%rowtype; t public.tournaments%rowtype; r record; v_w bigint; v_by text; v_best numeric; v_cands int; v_place int := 0;
begin
  select * into mt from public.t_matches where id = p_match for update;
  select * into t from public.tournaments where id = mt.tournament_id;
  for r in select me.entry_id, e.user_id from public.t_match_entries me join public.t_entries e on e.id = me.entry_id where me.match_id = p_match loop
    update public.t_match_entries set end_val = public._t_entry_val(p_match, r.entry_id),
           trades = case when t.money = 'real' then (select count(*)::int from public.trade_log l where l.user_id = r.user_id and l.kind in ('buy','sell') and l.ts >= mt.window_start and l.ts < mt.window_end) else trades end
     where match_id = p_match and entry_id = r.entry_id;
  end loop;
  select count(*) into v_cands from public.t_match_entries where match_id = p_match and trades > 0;
  if v_cands = 0 then
    select entry_id into v_w from public.t_match_entries where match_id = p_match order by random() limit 1; v_by := 'nobody traded (coin flip)';
  elsif v_cands = 1 then
    select entry_id into v_w from public.t_match_entries where match_id = p_match and trades > 0; v_by := 'opponent did not show up';
  else
    select max((end_val - start_val) / nullif(start_val, 0)) into v_best from public.t_match_entries where match_id = p_match and trades > 0;
    select entry_id into v_w from public.t_match_entries where match_id = p_match and trades > 0 and coalesce((end_val - start_val) / nullif(start_val, 0), 0) = coalesce(v_best, 0) order by random() limit 1;
    v_by := 'highest % return';
  end if;
  update public.t_match_entries set place = 1 where match_id = p_match and entry_id = v_w;
  v_place := 1;
  for r in select entry_id from public.t_match_entries where match_id = p_match and entry_id <> v_w order by (trades > 0) desc, coalesce((end_val - start_val) / nullif(start_val, 0), 0) desc loop
    v_place := v_place + 1;
    update public.t_match_entries set place = v_place where match_id = p_match and entry_id = r.entry_id;
  end loop;
  update public.t_matches set status = 'done', winner_entry = v_w, decided_by = v_by where id = p_match;
  update public.t_entries set eliminated_round = mt.round where tournament_id = mt.tournament_id and id <> v_w and id in (select entry_id from public.t_match_entries where match_id = p_match);
end $$;

create or replace function public._t_champion(p_t bigint, p_entry bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; e public.t_entries%rowtype; v_n int; v_each numeric; v_first uuid; v_name text;
begin
  select * into t from public.tournaments where id = p_t; select * into e from public.t_entries where id = p_entry;
  update public.tournaments set status = 'done', winner_entry = p_entry where id = p_t;
  select count(*) into v_n from public.t_entry_members where entry_id = p_entry;
  select user_id into v_first from public.t_entry_members where entry_id = p_entry limit 1;
  if t.prize_tokens > 0 and v_n > 0 then
    v_each := floor(t.prize_tokens / v_n);
    update public.profiles set balance = balance + v_each where id in (select user_id from public.t_entry_members where entry_id = p_entry);
    insert into public.bonus_awards (user_id, amount, reason) select user_id, v_each, 'tournament prize: ' || t.name from public.t_entry_members where entry_id = p_entry;
  end if;
  if t.prize_item is not null then
    insert into public.user_items (user_id, item_id) select user_id, t.prize_item from public.t_entry_members where entry_id = p_entry on conflict do nothing;
  end if;
  if t.champion_prize then
    insert into public.user_items (user_id, item_id) select em.user_id, i.id from public.t_entry_members em, (values ('bn_champion'), ('ic_champion')) i(id) where em.entry_id = p_entry on conflict do nothing;
    update public.profiles set banner = 'bn_champion', icon = 'ic_champion' where id in (select user_id from public.t_entry_members where entry_id = p_entry);
    v_name := case when e.kind = 'user' then (select username::text from public.profiles where id = e.user_id) else e.label end;
    insert into public.site_announcements (kind, name, title, tournament_id) values ('champion', v_name, t.name, p_t);
  end if;
  perform public._feed('tournament', case when e.kind = 'user' then e.user_id else v_first end,
     case when e.kind = 'user' then 'won the tournament "' || t.name || '"' else e.label || ' won the tournament "' || t.name || '"' end
     || case when t.prize_text is not null then ' (' || t.prize_text || ')' else '' end, true, jsonb_build_object('tournament', p_t));
end $$;

create or replace function public.t_tick() returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; mt public.t_matches%rowtype; n int; ids bigint[]; v_pool uuid[];
begin
  if not pg_try_advisory_xact_lock(884422) then return; end if;
  for t in select * from public.tournaments where status = 'open' and start_at <= now() for update loop
    if t.entrants = 'solo' then
      insert into public.t_entries (tournament_id, kind, user_id, label) select t.id, 'user', tp.user_id, p.username from public.t_players tp join public.profiles p on p.id = tp.user_id where tp.tournament_id = t.id;
      insert into public.t_entry_members (entry_id, user_id) select e.id, e.user_id from public.t_entries e where e.tournament_id = t.id and e.kind = 'user';
    elsif t.entrants = 'team' then
      delete from public.t_entry_members where entry_id in (select id from public.t_entries where tournament_id = t.id);
      insert into public.t_entry_members (entry_id, user_id) select e.id, tm.user_id from public.t_entries e join public.team_members tm on tm.team_id = e.team_id where e.tournament_id = t.id;
    end if;
    select count(*) into n from public.t_entries where tournament_id = t.id;
    if n < 2 then
      update public.tournaments set status = 'cancelled', note = 'Not enough ' || case when t.entrants = 'solo' then 'players' else 'teams' end || ' joined (at least 2 needed).' where id = t.id;
    elsif t.entrants = 'draft' then
      v_pool := public._t_pool(t.id);
      update public.tournaments set status = 'drafting', draft_turn = 0, draft_deadline = now() + pick_seconds * interval '1 second',
             draft_order = (select jsonb_agg(id order by random()) from public.t_entries where tournament_id = t.id) where id = t.id;
      if cardinality(v_pool) = 0 then update public.tournaments set start_at = now() + interval '45 seconds' where id = t.id; perform public._t_begin(t.id); end if;
    else
      perform public._t_begin(t.id);
    end if;
  end loop;

  for t in select * from public.tournaments where status = 'drafting' and draft_deadline <= now() for update loop
    v_pool := public._t_pool(t.id);
    if cardinality(v_pool) > 0 then perform public._t_pick(t.id, v_pool[1]); end if;
  end loop;

  for mt in select m.* from public.t_matches m join public.tournaments tt on tt.id = m.tournament_id where m.status = 'scheduled' and m.window_start <= now() and tt.status = 'running' for update of m loop
    update public.t_match_entries me
       set start_val = case when t2.money = 'real' then public._nw((select user_id from public.t_entries where id = me.entry_id)) else t2.bankroll end,
           cash = case when t2.money = 'sandbox' then t2.bankroll end
      from public.tournaments t2 where me.match_id = mt.id and t2.id = mt.tournament_id;
    update public.t_matches set status = 'live' where id = mt.id;
  end loop;

  for mt in select m.* from public.t_matches m join public.tournaments tt on tt.id = m.tournament_id where m.status = 'live' and m.window_end <= now() and tt.status = 'running' for update of m loop
    perform public._t_finish_match(mt.id);
  end loop;

  for t in select * from public.tournaments where status = 'running' loop
    if exists (select 1 from public.t_matches where tournament_id = t.id and round = t.current_round)
       and not exists (select 1 from public.t_matches where tournament_id = t.id and round = t.current_round and status <> 'done') then
      select array_agg(winner_entry) into ids from public.t_matches where tournament_id = t.id and round = t.current_round;
      if cardinality(ids) = 1 then perform public._t_champion(t.id, ids[1]);
      else perform public._t_make_round(t.id, t.current_round + 1); end if;
    end if;
  end loop;
end $$;

create or replace function public._t_create(p_kind text, o jsonb) returns json
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_id bigint; v_code text; v_start timestamptz := (o ->> 'start')::timestamptz; v_min int := (o ->> 'minutes')::int; v_gap int := coalesce((o ->> 'gap')::int, 1440);
  v_ent text := coalesce(o ->> 'entrants', 'solo'); v_fmt text := coalesce(o ->> 'format', 'bracket'); v_money text := coalesce(o ->> 'money', 'real'); v_bank numeric := coalesce((o ->> 'bankroll')::numeric, 1000);
  v_preset text := coalesce(o ->> 'preset', 'custom'); v_ptok numeric := coalesce((o ->> 'prize_tokens')::numeric, 0); v_item text := nullif(o ->> 'prize_item', '');
  v_champ boolean := coalesce((o ->> 'champion')::boolean, false); v_inv boolean := coalesce((o ->> 'invite_only')::boolean, false); v_seed text := coalesce(o ->> 'seeding', 'random');
  v_mbp numeric := nullif(o ->> 'max_bet_pct', '')::numeric; v_mo jsonb := case when jsonb_typeof(o -> 'markets_only') = 'array' and jsonb_array_length(o -> 'markets_only') > 0 then o -> 'markets_only' end;
  g jsonb; v_eid bigint; v_u text; v_uid uuid; v_seen uuid[] := '{}'; v_cap text; v_ncap int := 0; v_max int := least(greatest(coalesce((o ->> 'max')::int, 32), 2), case when p_kind = 'sitewide' then 256 else 64 end);
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  if p_kind = 'sitewide' then perform public.require_owner(); end if;
  if v_preset = 'last_stander' then v_ent := 'solo'; v_fmt := 'bracket'; v_money := 'sandbox'; end if;
  if v_ent in ('team','group','draft') then v_money := 'sandbox'; end if;
  if v_min is null or v_min < 1 or v_min > 20 then raise exception 'Trading time must be between 1 and 20 minutes.'; end if;
  if v_fmt = 'bracket' and v_gap < v_min + 2 then raise exception 'Rounds must start at least % minutes apart.', v_min + 2; end if;
  if v_start is null or v_start < now() + interval '1 minute' then raise exception 'Pick a start time at least 1 minute from now.'; end if;
  if v_start > now() + interval '60 days' then raise exception 'Start time is too far away (60 days max).'; end if;
  if v_ent not in ('solo','team','group','draft') or v_fmt not in ('bracket','ffa') or v_money not in ('real','sandbox') or v_seed not in ('random','balance') then raise exception 'Bad tournament options.'; end if;
  if p_kind = 'private' and (v_ptok > 0 or v_item is not null or v_champ) then raise exception 'Only the site owner can add token prizes, banner prizes or the champion banner.'; end if;
  if v_item is not null and not exists (select 1 from public.shop_items where id = v_item) then raise exception 'That prize banner or icon does not exist.'; end if;
  if p_kind = 'private' and (select count(*) from public.tournaments where host = v_me and status in ('open','drafting','running')) >= 3 then raise exception 'You already host 3 active tournaments.'; end if;
  v_code := public._t_code();
  insert into public.tournaments (name, code, kind, host, entrants, format, money, bankroll, preset, start_at, duration_minutes, round_gap_minutes, prize_text, prize_tokens, prize_item, champion_prize, invite_only, seeding, max_bet_pct, markets_only, max_players, pick_seconds)
    values (btrim(o ->> 'name'), v_code, p_kind, v_me, v_ent, v_fmt, v_money, greatest(least(v_bank, 100000), 100), v_preset, v_start, v_min, greatest(v_gap, 5), nullif(btrim(coalesce(o ->> 'prize', '')), ''), v_ptok, v_item, v_champ, v_inv, v_seed, v_mbp, v_mo, v_max, least(greatest(coalesce((o ->> 'pick_seconds')::int, 90), 15), 600))
    returning id into v_id;
  if v_ent = 'group' then
    if jsonb_array_length(coalesce(o -> 'groups', '[]')) < 2 then raise exception 'Add at least 2 groups.'; end if;
    for g in select value from jsonb_array_elements(o -> 'groups') loop
      insert into public.t_entries (tournament_id, kind, label) values (v_id, 'group', left(btrim(g ->> 'name'), 30)) returning id into v_eid;
      for v_u in select jsonb_array_elements_text(g -> 'members') loop
        select id into v_uid from public.profiles where lower(username) = lower(btrim(v_u));
        if v_uid is null then raise exception 'No player named "%".', btrim(v_u); end if;
        if v_uid = any (v_seen) then raise exception '% is in two groups.', btrim(v_u); end if;
        v_seen := v_seen || v_uid; insert into public.t_entry_members (entry_id, user_id) values (v_eid, v_uid);
      end loop;
    end loop;
  elsif v_ent = 'draft' then
    for v_cap in select jsonb_array_elements_text(coalesce(o -> 'captains', '[]')) loop
      select id into v_uid from public.profiles where lower(username) = lower(btrim(v_cap));
      if v_uid is null then raise exception 'No player named "%".', btrim(v_cap); end if;
      if v_uid = any (v_seen) then raise exception 'Duplicate captain.'; end if;
      v_seen := v_seen || v_uid; v_ncap := v_ncap + 1;
      insert into public.t_entries (tournament_id, kind, label, captain) values (v_id, 'group', 'Team ' || btrim(v_cap), v_uid) returning id into v_eid;
      insert into public.t_entry_members (entry_id, user_id) values (v_eid, v_uid);
    end loop;
    if v_ncap < 2 or v_ncap > 8 then raise exception 'A draft needs 2 to 8 captains.'; end if;
  elsif v_ent = 'solo' and p_kind = 'private' then
    insert into public.t_players (tournament_id, user_id) values (v_id, v_me);
  end if;
  if jsonb_typeof(o -> 'invite_users') = 'array' then
    for v_u in select jsonb_array_elements_text(o -> 'invite_users') loop
      select id into v_uid from public.profiles where lower(username) = lower(btrim(v_u));
      if v_uid is not null and v_uid <> v_me then insert into public.t_user_invites (tournament_id, user_id, invited_by) values (v_id, v_uid, v_me) on conflict do nothing; end if;
    end loop;
  end if;
  return json_build_object('id', v_id, 'code', v_code);
end $$;

create or replace function public.tournament_create(p_opts jsonb) returns json language sql security definer set search_path = public as $$ select public._t_create('private', p_opts) $$;
create or replace function public.tournament_create_sitewide(p_opts jsonb) returns json language sql security definer set search_path = public as $$ select public._t_create('sitewide', p_opts) $$;

create or replace function public._t_add_player(p_t bigint, p_uid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  select * into t from public.tournaments where id = p_t for update;
  if t.status <> 'open' or t.start_at <= now() then raise exception 'Sign-ups for that tournament are closed.'; end if;
  if t.entrants in ('team', 'group') then raise exception 'This tournament is for teams. A team owner signs the team up.'; end if;
  if t.host = p_uid and t.kind = 'sitewide' then raise exception 'The host of a site-wide tournament cannot play in it.'; end if;
  if exists (select 1 from public.t_players where tournament_id = t.id and user_id = p_uid) or exists (select 1 from public.t_entry_members em join public.t_entries e on e.id = em.entry_id where e.tournament_id = t.id and em.user_id = p_uid) then raise exception 'You already joined this tournament.'; end if;
  if (select count(*) from public.t_players where tournament_id = t.id) >= t.max_players then raise exception 'That tournament is full.'; end if;
  insert into public.t_players (tournament_id, user_id) values (t.id, p_uid);
  delete from public.t_user_invites where tournament_id = t.id and user_id = p_uid;
end $$;

create or replace function public.tournament_join(p_code text) returns bigint
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select * into t from public.tournaments where code = upper(btrim(p_code));
  if not found then raise exception 'No tournament has that code.'; end if;
  if t.invite_only and t.host <> auth.uid() and not exists (select 1 from public.t_user_invites where tournament_id = t.id and user_id = auth.uid()) then raise exception 'This tournament is invite-only.'; end if;
  perform public._t_add_player(t.id, auth.uid());
  return t.id;
end $$;

create or replace function public.tournament_invite_user(p_id bigint, p_username text) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; v_uid uuid; v_team bigint;
begin
  select * into t from public.tournaments where id = p_id;
  if not found or (t.host <> auth.uid() and not public.is_owner()) then raise exception 'Only the host can invite players.'; end if;
  if t.status <> 'open' then raise exception 'Invites only work before the tournament starts.'; end if;
  select id into v_uid from public.profiles where lower(username) = lower(btrim(p_username));
  if v_uid is null then raise exception 'No player with that username.'; end if;
  if t.entrants = 'team' then
    select team_id into v_team from public.team_members where user_id = v_uid;
    if v_team is null then raise exception 'That player is not on a team.'; end if;
    insert into public.t_invites (tournament_id, team_id) values (p_id, v_team) on conflict do nothing;
  elsif t.entrants in ('solo', 'draft') then
    insert into public.t_user_invites (tournament_id, user_id, invited_by) values (p_id, v_uid, auth.uid()) on conflict do nothing;
  else raise exception 'Groups are fixed when the tournament is created.'; end if;
end $$;

create or replace function public.tournament_user_invite_respond(p_id bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.t_user_invites where tournament_id = p_id and user_id = auth.uid()) then raise exception 'Invite not found.'; end if;
  if p_accept then perform public._t_add_player(p_id, auth.uid()); else delete from public.t_user_invites where tournament_id = p_id and user_id = auth.uid(); end if;
end $$;

create or replace function public._t_join_team(p_t bigint, p_team bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; tt public.teams%rowtype;
begin
  select * into t from public.tournaments where id = p_t for update; select * into tt from public.teams where id = p_team;
  if t.entrants <> 'team' then raise exception 'This is not a team tournament.'; end if;
  if t.status <> 'open' or t.start_at <= now() then raise exception 'Sign-ups for that tournament are closed.'; end if;
  if exists (select 1 from public.t_entries where tournament_id = p_t and team_id = p_team) then raise exception 'Your team already joined.'; end if;
  if (select count(*) from public.t_entries where tournament_id = p_t) >= t.max_players then raise exception 'That tournament is full.'; end if;
  insert into public.t_entries (tournament_id, kind, team_id, label) values (p_t, 'team', p_team, tt.name);
  delete from public.t_invites where tournament_id = p_t and team_id = p_team;
end $$;

create or replace function public.tournament_join_team(p_code text) returns bigint
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; v_team bigint;
begin
  select * into t from public.tournaments where code = upper(btrim(p_code));
  if not found then raise exception 'No tournament has that code.'; end if;
  select id into v_team from public.teams where owner = auth.uid();
  if v_team is null then raise exception 'Only a team owner can sign a team up.'; end if;
  if t.invite_only and t.host <> auth.uid() and not exists (select 1 from public.t_invites where tournament_id = t.id and team_id = v_team) then raise exception 'This tournament is invite-only.'; end if;
  perform public._t_join_team(t.id, v_team);
  return t.id;
end $$;

create or replace function public.tournament_invite_team(p_id bigint, p_team text) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; v_team bigint;
begin
  select * into t from public.tournaments where id = p_id;
  if not found or (t.host <> auth.uid() and not public.is_owner()) then raise exception 'Only the host can invite teams.'; end if;
  if t.entrants <> 'team' or t.status <> 'open' then raise exception 'Team invites only work for open team tournaments.'; end if;
  select id into v_team from public.teams where lower(name) = lower(btrim(p_team));
  if v_team is null then raise exception 'No team has that name.'; end if;
  insert into public.t_invites (tournament_id, team_id) values (p_id, v_team) on conflict do nothing;
end $$;

create or replace function public.tournament_invite_respond(p_id bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
declare i public.t_invites%rowtype;
begin
  select i2.* into i from public.t_invites i2 join public.teams tm on tm.id = i2.team_id where i2.id = p_id and tm.owner = auth.uid();
  if not found then raise exception 'Invite not found.'; end if;
  if p_accept then perform public._t_join_team(i.tournament_id, i.team_id); else delete from public.t_invites where id = p_id; end if;
end $$;

create or replace function public.tournament_leave(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  select * into t from public.tournaments where id = p_id;
  if not found or t.status <> 'open' or t.start_at <= now() then raise exception 'You can only leave before the tournament starts.'; end if;
  if t.host = auth.uid() and t.kind = 'private' then raise exception 'The host cannot leave. Cancel the tournament instead.'; end if;
  delete from public.t_players where tournament_id = p_id and user_id = auth.uid();
  delete from public.t_entries where tournament_id = p_id and kind = 'team' and team_id in (select id from public.teams where owner = auth.uid());
end $$;

create or replace function public.tournament_cancel(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  select * into t from public.tournaments where id = p_id for update;
  if not found or (t.host <> auth.uid() and not public.is_owner()) then raise exception 'Not allowed.'; end if;
  if t.status in ('done','cancelled') then raise exception 'That tournament is already over.'; end if;
  update public.tournaments set status = 'cancelled', note = 'Cancelled by the host.' where id = p_id;
end $$;

create or replace function public.tournament_draft_pick(p_id bigint, p_username text) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tournaments%rowtype; v_teams int; v_idx int; v_entry bigint; v_cap uuid; v_u uuid;
begin
  select * into t from public.tournaments where id = p_id for update;
  if not found or t.status <> 'drafting' then raise exception 'The draft is not running.'; end if;
  v_teams := jsonb_array_length(t.draft_order);
  v_idx := case when (t.draft_turn / v_teams) % 2 = 0 then t.draft_turn % v_teams else v_teams - 1 - (t.draft_turn % v_teams) end;
  v_entry := (t.draft_order ->> v_idx)::bigint;
  select captain into v_cap from public.t_entries where id = v_entry;
  if v_cap is distinct from auth.uid() and t.host <> auth.uid() then raise exception 'It is not your turn to pick.'; end if;
  select id into v_u from public.profiles where lower(username) = lower(btrim(p_username));
  if v_u is null or not (v_u = any (public._t_pool(p_id))) then raise exception 'That player is not available in the draft pool.'; end if;
  perform public._t_pick(p_id, v_u);
end $$;

create or replace function public.t_trade(p_match bigint, p_market bigint, p_side text, p_tokens numeric, p_action text) returns void
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); mt public.t_matches%rowtype; t public.tournaments%rowtype; v_entry bigint; me public.t_match_entries%rowtype; m public.markets%rowtype; v_p numeric; v_sh numeric; v_inv numeric;
begin
  if v_uid is null then raise exception 'Please log in.'; end if;
  if p_side not in ('yes','no') or p_action not in ('buy','sell') then raise exception 'Bad request.'; end if;
  select * into mt from public.t_matches where id = p_match;
  select * into t from public.tournaments where id = mt.tournament_id;
  if not found or mt.status <> 'live' or mt.window_end <= now() or t.status <> 'running' or t.money <> 'sandbox' then raise exception 'That match is not live.'; end if;
  select me2.entry_id into v_entry from public.t_match_entries me2 join public.t_entry_members em on em.entry_id = me2.entry_id where me2.match_id = p_match and em.user_id = v_uid;
  if v_entry is null then raise exception 'You are not in this match.'; end if;
  select * into m from public.markets where id = p_market;
  if not found or m.status <> 'open' or (m.closes_at is not null and m.closes_at <= now()) then raise exception 'That market is not open.'; end if;
  if t.markets_only is not null and not (t.markets_only @> to_jsonb(p_market)) then raise exception 'This tournament only allows certain markets.'; end if;
  v_p := (case when p_side = 'yes' then m.money_yes else m.money_no end) / (m.money_yes + m.money_no);
  select * into me from public.t_match_entries where match_id = p_match and entry_id = v_entry for update;
  if p_action = 'buy' then
    if p_tokens is null or p_tokens < 1 then raise exception 'Bet at least 1 token.'; end if;
    if t.max_bet_pct is not null and p_tokens > t.bankroll * t.max_bet_pct / 100 then raise exception 'This tournament caps a single bet at % percent of the starting bankroll.', t.max_bet_pct; end if;
    if p_tokens > me.cash then raise exception 'Not enough tournament cash.'; end if;
    update public.t_match_entries set cash = cash - p_tokens, trades = trades + 1 where match_id = p_match and entry_id = v_entry;
    insert into public.t_positions (match_id, entry_id, market_id, side, shares, invested) values (p_match, v_entry, p_market, p_side, p_tokens / v_p, p_tokens)
      on conflict (match_id, entry_id, market_id, side) do update set shares = public.t_positions.shares + excluded.shares, invested = public.t_positions.invested + excluded.invested;
  else
    select shares, invested into v_sh, v_inv from public.t_positions where match_id = p_match and entry_id = v_entry and market_id = p_market and side = p_side;
    if not found then raise exception 'No position to cash out.'; end if;
    update public.t_match_entries set cash = cash + v_sh * v_p, trades = trades + 1 where match_id = p_match and entry_id = v_entry;
    delete from public.t_positions where match_id = p_match and entry_id = v_entry and market_id = p_market and side = p_side;
  end if;
end $$;

create or replace function public.tournament_overview() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.start_at desc), '[]'::json) from (
    select t.id, t.name, t.code, t.kind, ph.username::text as host_name, t.host = auth.uid() as is_host, t.start_at, t.duration_minutes, t.round_gap_minutes,
           t.entrants, t.format, t.money, t.bankroll, t.preset, t.seeding, t.max_bet_pct, t.invite_only, t.champion_prize, t.markets_only, t.prize_text, t.prize_tokens, t.prize_item, si.name as prize_item_name, t.max_players, t.status, t.current_round, t.round_count, t.note,
           case when t.entrants in ('solo','draft') and t.status = 'open' then (select count(*) from public.t_players tp where tp.tournament_id = t.id)
                else (select count(*) from public.t_entries e where e.tournament_id = t.id) end::int as players,
           (exists (select 1 from public.t_players tp where tp.tournament_id = t.id and tp.user_id = auth.uid())
            or exists (select 1 from public.t_entries e join public.t_entry_members em on em.entry_id = e.id where e.tournament_id = t.id and em.user_id = auth.uid())
            or exists (select 1 from public.t_entries e join public.teams tm on tm.id = e.team_id where e.tournament_id = t.id and tm.owner = auth.uid())) as joined,
           (exists (select 1 from public.t_user_invites ui where ui.tournament_id = t.id and ui.user_id = auth.uid())
            or exists (select 1 from public.t_invites i join public.teams tm on tm.id = i.team_id where i.tournament_id = t.id and tm.owner = auth.uid())) as invited,
           (select e.label from public.t_entries e where e.id = t.winner_entry) as winner_name
      from public.tournaments t join public.profiles ph on ph.id = t.host left join public.shop_items si on si.id = t.prize_item
     where auth.uid() is not null
       and (t.kind = 'sitewide' or t.host = auth.uid()
            or exists (select 1 from public.t_players tp where tp.tournament_id = t.id and tp.user_id = auth.uid())
            or exists (select 1 from public.t_entries e join public.t_entry_members em on em.entry_id = e.id where e.tournament_id = t.id and em.user_id = auth.uid())
            or exists (select 1 from public.t_entries e join public.teams tm on tm.id = e.team_id where e.tournament_id = t.id and tm.owner = auth.uid())
            or exists (select 1 from public.t_user_invites ui where ui.tournament_id = t.id and ui.user_id = auth.uid())
            or exists (select 1 from public.t_invites i join public.teams tm on tm.id = i.team_id where i.tournament_id = t.id and tm.owner = auth.uid()))
       and (t.status in ('open','drafting','running') or t.created_at > now() - interval '14 days')
  ) x $$;

create or replace function public.tournament_detail(p_id bigint) returns json
language plpgsql stable security definer set search_path = public as $$
declare t public.tournaments%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select * into t from public.tournaments where id = p_id;
  if not found then return null; end if;
  return json_build_object(
    'players', coalesce((select json_agg(p.username::text order by p.username::text) from public.t_players tp join public.profiles p on p.id = tp.user_id where tp.tournament_id = p_id), '[]'::json),
    'pool', coalesce((select json_agg(p.username::text order by p.username::text) from public.profiles p where p.id = any (public._t_pool(p_id))), '[]'::json),
    'entries', coalesce((select json_agg(json_build_object('id', e.id, 'label', e.label, 'kind', e.kind, 'eliminated_round', e.eliminated_round, 'captain', (select username::text from public.profiles where id = e.captain),
        'members', coalesce((select json_agg(p.username::text order by p.username::text) from public.t_entry_members em join public.profiles p on p.id = em.user_id where em.entry_id = e.id), '[]'::json)) order by e.id)
        from public.t_entries e where e.tournament_id = p_id), '[]'::json),
    'matches', coalesce((select json_agg(json_build_object('id', m.id, 'round', m.round, 'slot', m.slot, 'status', m.status, 'bye', m.bye, 'window_start', m.window_start, 'window_end', m.window_end,
        'winner', (select label from public.t_entries where id = m.winner_entry), 'decided_by', m.decided_by,
        'entries', (select json_agg(json_build_object('label', e.label, 'trades', me.trades, 'pct',
            case when m.status = 'done' then (me.end_val - me.start_val) / nullif(me.start_val, 0) when m.status = 'live' then (public._t_entry_val(m.id, me.entry_id) - me.start_val) / nullif(me.start_val, 0) end) order by e.id)
            from public.t_match_entries me join public.t_entries e on e.id = me.entry_id where me.match_id = m.id)) order by m.round, m.slot)
        from public.t_matches m where m.tournament_id = p_id), '[]'::json),
    'draft', case when t.status = 'drafting' then json_build_object('deadline', t.draft_deadline, 'turn_entry', (t.draft_order ->> (case when (t.draft_turn / jsonb_array_length(t.draft_order)) % 2 = 0 then t.draft_turn % jsonb_array_length(t.draft_order) else jsonb_array_length(t.draft_order) - 1 - (t.draft_turn % jsonb_array_length(t.draft_order)) end))::bigint) end,
    'invites', coalesce((select json_agg(tm.name) from public.t_invites i join public.teams tm on tm.id = i.team_id where i.tournament_id = p_id), '[]'::json),
    'invited_users', coalesce((select json_agg(p.username::text) from public.t_user_invites ui join public.profiles p on p.id = ui.user_id where ui.tournament_id = p_id), '[]'::json));
end $$;

create or replace function public.my_tournament_state() returns json
language plpgsql stable security definer set search_path = public as $$
declare v_me uuid := auth.uid(); mt public.t_matches%rowtype; t public.tournaments%rowtype; v_entry bigint; v_live json; v_next json; v_my numeric; v_start numeric; v_cash numeric;
begin
  if v_me is null then return null; end if;
  select m.* into mt from public.t_matches m join public.tournaments tt on tt.id = m.tournament_id
   where m.status = 'live' and m.window_end > now() and tt.status = 'running'
     and exists (select 1 from public.t_match_entries me join public.t_entry_members em on em.entry_id = me.entry_id where me.match_id = m.id and em.user_id = v_me)
   order by m.window_end limit 1;
  if found then
    select me.entry_id into v_entry from public.t_match_entries me join public.t_entry_members em on em.entry_id = me.entry_id where me.match_id = mt.id and em.user_id = v_me limit 1;
    select * into t from public.tournaments where id = mt.tournament_id;
    select start_val, cash into v_start, v_cash from public.t_match_entries where match_id = mt.id and entry_id = v_entry;
    v_my := (public._t_entry_val(mt.id, v_entry) - v_start) / nullif(v_start, 0);
    v_live := json_build_object('match_id', mt.id, 'tournament_id', t.id, 'name', t.name, 'round', mt.round, 'money', t.money, 'window_end', mt.window_end, 'my_pct', v_my, 'cash', v_cash, 'format', t.format,
       'max_bet', case when t.max_bet_pct is not null then t.bankroll * t.max_bet_pct / 100 end, 'markets_only', t.markets_only,
       'opponents', (select string_agg(e.label, ', ') from public.t_match_entries me join public.t_entries e on e.id = me.entry_id where me.match_id = mt.id and me.entry_id <> v_entry),
       'best_other_pct', (select max((public._t_entry_val(mt.id, me.entry_id) - me.start_val) / nullif(me.start_val, 0)) from public.t_match_entries me where me.match_id = mt.id and me.entry_id <> v_entry),
       'positions', coalesce((select json_agg(json_build_object('market_id', tp.market_id, 'side', tp.side, 'shares', tp.shares, 'invested', tp.invested, 'value', tp.shares * (case when tp.side = 'yes' then mk.money_yes else mk.money_no end) / (mk.money_yes + mk.money_no)))
            from public.t_positions tp join public.markets mk on mk.id = tp.market_id where tp.match_id = mt.id and tp.entry_id = v_entry and mk.status = 'open'), '[]'::json));
  end if;
  select json_build_object('tournament_id', x.tid, 'name', x.name, 'at', x.at, 'kind', x.k) into v_next from (
    select t2.id tid, t2.name, t2.start_at at, 'signup' k from public.tournaments t2
      where t2.status = 'open' and t2.start_at > now() and (exists (select 1 from public.t_players tp where tp.tournament_id = t2.id and tp.user_id = v_me)
         or exists (select 1 from public.t_entries e join public.t_entry_members em on em.entry_id = e.id where e.tournament_id = t2.id and em.user_id = v_me))
    union all
    select t3.id, t3.name, m.window_start, 'match' from public.t_matches m join public.tournaments t3 on t3.id = m.tournament_id
     where m.status = 'scheduled' and m.window_start > now() and t3.status = 'running'
       and exists (select 1 from public.t_match_entries me join public.t_entry_members em on em.entry_id = me.entry_id where me.match_id = m.id and em.user_id = v_me)
    union all
    select t4.id, t4.name, t4.draft_deadline, 'draft' from public.tournaments t4 where t4.status = 'drafting' and exists (select 1 from public.t_players tp where tp.tournament_id = t4.id and tp.user_id = v_me)
    order by 3 limit 1) x;
  return json_build_object('live', v_live, 'next', v_next,
    'ffa', (select json_build_object('name', e.name, 'ends_at', e.ends_at) from public.site_events e where e.kind = 'free_for_all' and not e.cancelled and e.starts_at <= now() and e.ends_at > now() order by e.ends_at limit 1),
    'champion', (select json_build_object('id', a.id, 'name', a.name, 'tournament', a.title, 'until', a.expires_at) from public.site_announcements a where a.kind = 'champion' and a.expires_at > now() order by a.id desc limit 1));
end $$;

revoke all on function public._t_entry_val(bigint, bigint), public._t_entry_weight(bigint), public._t_live_match(uuid), public._t_pool(bigint), public._t_make_round(bigint, int), public._t_begin(bigint), public._t_pick(bigint, uuid), public._t_finish_match(bigint), public._t_champion(bigint, bigint), public.t_tick(), public._t_create(text, jsonb), public._t_join_team(bigint, bigint), public._t_add_player(bigint, uuid) from public, anon, authenticated;
revoke all on function public.tournament_create(jsonb), public.tournament_create_sitewide(jsonb), public.tournament_join(text), public.tournament_invite_user(bigint, text), public.tournament_user_invite_respond(bigint, boolean), public.tournament_join_team(text), public.tournament_invite_team(bigint, text), public.tournament_invite_respond(bigint, boolean), public.tournament_leave(bigint), public.tournament_cancel(bigint), public.tournament_draft_pick(bigint, text), public.t_trade(bigint, bigint, text, numeric, text), public.tournament_overview(), public.tournament_detail(bigint), public.my_tournament_state() from public, anon;
grant execute on function public.tournament_create(jsonb), public.tournament_create_sitewide(jsonb), public.tournament_join(text), public.tournament_invite_user(bigint, text), public.tournament_user_invite_respond(bigint, boolean), public.tournament_join_team(text), public.tournament_invite_team(bigint, text), public.tournament_invite_respond(bigint, boolean), public.tournament_leave(bigint), public.tournament_cancel(bigint), public.tournament_draft_pick(bigint, text), public.t_trade(bigint, bigint, text, numeric, text), public.tournament_overview(), public.tournament_detail(bigint), public.my_tournament_state() to authenticated;
;

-- ===== season_survivor_polls =====

-- ---------- season state ----------
create table public.season_state (
  id int primary key default 1 check (id = 1), number int not null default 1,
  ends_at timestamptz not null default timestamptz '2027-01-01 00:00:00 America/Los_Angeles',
  reset_at timestamptz not null default 'epoch'
);
insert into public.season_state default values;
alter table public.season_state enable row level security;
create table public.bonus_awards_archive (like public.bonus_awards, archived_at timestamptz not null default now(), season int);
alter table public.bonus_awards_archive enable row level security;

create or replace function public.season_end() returns timestamptz language sql stable security definer set search_path = public as $$
  select ends_at from public.season_state where id = 1 $$;

create or replace function public.streak_days(p_uid uuid) returns integer
language sql stable security definer set search_path to 'public' as $function$
  with t as (select (now() at time zone 'America/Los_Angeles')::date as today),
  d as (
    select (l.ts at time zone 'America/Los_Angeles')::date as day
    from public.trade_log l
    where l.user_id = p_uid and l.kind in ('buy', 'sell') and l.ts >= (select reset_at from public.season_state where id = 1)
    group by 1 having count(*) >= 5),
  a as (select case when exists (select 1 from d, t where d.day = t.today) then t.today
                    when exists (select 1 from d, t where d.day = t.today - 1) then t.today - 1 end as anchor from t)
  select coalesce((select count(*) from (select d.day, d.day + (row_number() over (order by d.day desc))::int as grp from d, a where a.anchor is not null and d.day <= a.anchor) x, a where x.grp = a.anchor + 1), 0)::int
$function$;

create or replace function public.set_season_end(p_end timestamptz) returns void language plpgsql security definer set search_path = public as $$
begin perform public.require_owner(); if p_end <= now() then raise exception 'The season end must be in the future.'; end if; update public.season_state set ends_at = p_end where id = 1; end $$;

-- ---------- survivor ----------
create table public.survivor_games (
  id bigint generated always as identity primary key,
  name text not null check (char_length(name) between 3 and 60), code text not null unique,
  kind text not null default 'private' check (kind in ('private','sitewide')), host uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'open' check (status in ('open','running','done','cancelled')),
  start_at timestamptz not null, pick_hours int not null default 24 check (pick_hours between 1 and 168),
  day int not null default 0, day_deadline timestamptz,
  prize_text text, prize_tokens numeric not null default 0 check (prize_tokens >= 0), prize_item text references public.shop_items(id) on delete set null, champion_prize boolean not null default false,
  invite_only boolean not null default false, max_players int not null default 64 check (max_players between 2 and 500), note text, created_at timestamptz not null default now());
create table public.survivor_players (game_id bigint not null references public.survivor_games(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade, alive boolean not null default true, eliminated_day int, primary key (game_id, user_id));
create table public.survivor_picks (id bigint generated always as identity primary key, game_id bigint not null references public.survivor_games(id) on delete cascade, day int not null, user_id uuid not null references public.profiles(id) on delete cascade, market_id bigint not null references public.markets(id), side text not null check (side in ('yes','no')), correct boolean, unique (game_id, day, user_id));
create table public.survivor_invites (id bigint generated always as identity primary key, game_id bigint not null references public.survivor_games(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade, unique (game_id, user_id));
alter table public.survivor_games enable row level security; alter table public.survivor_players enable row level security; alter table public.survivor_picks enable row level security; alter table public.survivor_invites enable row level security;

create or replace function public.survivor_create(o jsonb, p_kind text default 'private') returns json
language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_id bigint; v_code text; v_start timestamptz := (o ->> 'start')::timestamptz; v_h int := coalesce((o ->> 'pick_hours')::int, 24); v_ptok numeric := coalesce((o ->> 'prize_tokens')::numeric, 0); v_item text := nullif(o ->> 'prize_item', ''); v_champ boolean := coalesce((o ->> 'champion')::boolean, false); v_u text; v_uid uuid;
begin
  if v_me is null then raise exception 'Please log in.'; end if;
  if p_kind = 'sitewide' then perform public.require_owner(); end if;
  if p_kind = 'private' and (v_ptok > 0 or v_item is not null or v_champ) then raise exception 'Only the site owner can add token or banner prizes.'; end if;
  if v_start is null or v_start < now() + interval '1 minute' then raise exception 'Pick a start time at least 1 minute from now.'; end if;
  if v_h < 1 or v_h > 168 then raise exception 'Hours per day must be between 1 and 168.'; end if;
  if v_item is not null and not exists (select 1 from public.shop_items where id = v_item) then raise exception 'That prize does not exist.'; end if;
  if p_kind = 'private' and (select count(*) from public.survivor_games where host = v_me and status in ('open','running')) >= 3 then raise exception 'You already host 3 active Survivor games.'; end if;
  loop v_code := upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6)); exit when not exists (select 1 from public.survivor_games where code = v_code) and not exists (select 1 from public.tournaments where code = v_code); end loop;
  insert into public.survivor_games (name, code, kind, host, start_at, pick_hours, prize_text, prize_tokens, prize_item, champion_prize, invite_only, max_players)
    values (btrim(o ->> 'name'), v_code, p_kind, v_me, v_start, v_h, nullif(btrim(coalesce(o ->> 'prize', '')), ''), v_ptok, v_item, v_champ, coalesce((o ->> 'invite_only')::boolean, false), least(greatest(coalesce((o ->> 'max')::int, 64), 2), 500)) returning id into v_id;
  if p_kind = 'private' then insert into public.survivor_players (game_id, user_id) values (v_id, v_me); end if;
  if jsonb_typeof(o -> 'invite_users') = 'array' then
    for v_u in select jsonb_array_elements_text(o -> 'invite_users') loop
      select id into v_uid from public.profiles where lower(username) = lower(btrim(v_u));
      if v_uid is not null and v_uid <> v_me then insert into public.survivor_invites (game_id, user_id) values (v_id, v_uid) on conflict do nothing; end if;
    end loop;
  end if;
  return json_build_object('id', v_id, 'code', v_code);
end $$;
create or replace function public.survivor_create_sitewide(o jsonb) returns json language sql security definer set search_path = public as $$ select public.survivor_create(o, 'sitewide') $$;

create or replace function public._survivor_add(p_g bigint, p_uid uuid) returns void
language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype;
begin
  select * into g from public.survivor_games where id = p_g for update;
  if g.status <> 'open' or g.start_at <= now() then raise exception 'Sign-ups are closed.'; end if;
  if g.host = p_uid and g.kind = 'sitewide' then raise exception 'The host of a site-wide game cannot play.'; end if;
  if exists (select 1 from public.survivor_players where game_id = p_g and user_id = p_uid) then raise exception 'You already joined.'; end if;
  if (select count(*) from public.survivor_players where game_id = p_g) >= g.max_players then raise exception 'That game is full.'; end if;
  insert into public.survivor_players (game_id, user_id) values (p_g, p_uid);
  delete from public.survivor_invites where game_id = p_g and user_id = p_uid;
end $$;

create or replace function public.survivor_join(p_code text) returns bigint
language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select * into g from public.survivor_games where code = upper(btrim(p_code));
  if not found then raise exception 'No Survivor game has that code.'; end if;
  if g.invite_only and g.host <> auth.uid() and not exists (select 1 from public.survivor_invites where game_id = g.id and user_id = auth.uid()) then raise exception 'This game is invite-only.'; end if;
  perform public._survivor_add(g.id, auth.uid());
  return g.id;
end $$;

create or replace function public.survivor_invite_user(p_id bigint, p_username text) returns void
language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype; v_uid uuid;
begin
  select * into g from public.survivor_games where id = p_id;
  if not found or (g.host <> auth.uid() and not public.is_owner()) then raise exception 'Only the host can invite players.'; end if;
  select id into v_uid from public.profiles where lower(username) = lower(btrim(p_username));
  if v_uid is null then raise exception 'No player with that username.'; end if;
  insert into public.survivor_invites (game_id, user_id) values (p_id, v_uid) on conflict do nothing;
end $$;

create or replace function public.survivor_invite_respond(p_id bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.survivor_invites where game_id = p_id and user_id = auth.uid()) then raise exception 'Invite not found.'; end if;
  if p_accept then perform public._survivor_add(p_id, auth.uid()); else delete from public.survivor_invites where game_id = p_id and user_id = auth.uid(); end if;
end $$;

create or replace function public.survivor_leave(p_id bigint) returns void language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype;
begin
  select * into g from public.survivor_games where id = p_id;
  if not found or g.status <> 'open' then raise exception 'You can only leave before the game starts.'; end if;
  delete from public.survivor_players where game_id = p_id and user_id = auth.uid();
end $$;

create or replace function public.survivor_cancel(p_id bigint) returns void language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype;
begin
  select * into g from public.survivor_games where id = p_id for update;
  if not found or (g.host <> auth.uid() and not public.is_owner()) then raise exception 'Not allowed.'; end if;
  if g.status in ('done','cancelled') then raise exception 'That game is already over.'; end if;
  update public.survivor_games set status = 'cancelled', note = 'Cancelled by the host.' where id = p_id;
end $$;

create or replace function public.survivor_pick(p_id bigint, p_market bigint, p_side text) returns void
language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype; m public.markets%rowtype;
begin
  select * into g from public.survivor_games where id = p_id;
  if not found or g.status <> 'running' or now() >= g.day_deadline then raise exception 'Picks are closed right now.'; end if;
  if not exists (select 1 from public.survivor_players where game_id = p_id and user_id = auth.uid() and alive) then raise exception 'You are not alive in this game.'; end if;
  if p_side not in ('yes','no') then raise exception 'Pick YES or NO.'; end if;
  select * into m from public.markets where id = p_market;
  if not found or m.status <> 'open' then raise exception 'That market is not open.'; end if;
  if exists (select 1 from public.survivor_picks where game_id = p_id and user_id = auth.uid() and market_id = p_market) then raise exception 'You already used that market.'; end if;
  insert into public.survivor_picks (game_id, day, user_id, market_id, side) values (p_id, g.day, auth.uid(), p_market, p_side)
    on conflict (game_id, day, user_id) do update set market_id = excluded.market_id, side = excluded.side, correct = null;
end $$;

create or replace function public._survivor_finish(p_g bigint) returns void
language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype; v_n int; v_each numeric; v_names text;
begin
  select * into g from public.survivor_games where id = p_g;
  select count(*), string_agg(p.username::text, ', ') into v_n, v_names from public.survivor_players sp join public.profiles p on p.id = sp.user_id where sp.game_id = p_g and sp.alive;
  update public.survivor_games set status = 'done' where id = p_g;
  if v_n = 0 then return; end if;
  if g.prize_tokens > 0 then
    v_each := floor(g.prize_tokens / v_n);
    update public.profiles set balance = balance + v_each where id in (select user_id from public.survivor_players where game_id = p_g and alive);
    insert into public.bonus_awards (user_id, amount, reason) select user_id, v_each, 'survivor prize: ' || g.name from public.survivor_players where game_id = p_g and alive;
  end if;
  if g.prize_item is not null then insert into public.user_items (user_id, item_id) select user_id, g.prize_item from public.survivor_players where game_id = p_g and alive on conflict do nothing; end if;
  if g.champion_prize then
    insert into public.user_items (user_id, item_id) select sp.user_id, i.id from public.survivor_players sp, (values ('bn_champion'), ('ic_champion')) i(id) where sp.game_id = p_g and sp.alive on conflict do nothing;
    update public.profiles set banner = 'bn_champion', icon = 'ic_champion' where id in (select user_id from public.survivor_players where game_id = p_g and alive);
    insert into public.site_announcements (kind, name, title) values ('champion', v_names, g.name);
  end if;
  perform public._feed('survivor', (select user_id from public.survivor_players where game_id = p_g and alive limit 1), case when v_n = 1 then 'is the last survivor of "' || g.name || '"' else 'survived to the end of "' || g.name || '" (' || v_names || ')' end
     || case when g.prize_text is not null then ' (' || g.prize_text || ')' else '' end, true, jsonb_build_object('survivor', p_g));
end $$;

-- called when a market resolves
create or replace function public._survivor_on_resolve(p_market bigint, p_outcome text) returns void
language plpgsql security definer set search_path = public as $$
declare g record; v_alive int; v_wrong int;
begin
  update public.survivor_picks sp set correct = (p_outcome = 'void' or sp.side = p_outcome) where sp.market_id = p_market and sp.correct is null;
  for g in select distinct sg.id, sg.day, sg.name from public.survivor_games sg join public.survivor_picks sp on sp.game_id = sg.id where sp.market_id = p_market and sg.status = 'running' loop
    select count(*) into v_alive from public.survivor_players where game_id = g.id and alive;
    select count(*) into v_wrong from public.survivor_picks sp join public.survivor_players pl on pl.game_id = sp.game_id and pl.user_id = sp.user_id where sp.game_id = g.id and sp.day = g.day and sp.correct = false and pl.alive;
    if v_wrong > 0 and v_wrong < v_alive then
      update public.survivor_players pl set alive = false, eliminated_day = g.day from public.survivor_picks sp where sp.game_id = g.id and sp.day = g.day and sp.user_id = pl.user_id and pl.game_id = g.id and sp.correct = false and pl.alive;
    end if;
  end loop;
end $$;

create or replace function public.survivor_tick() returns void
language plpgsql security definer set search_path = public as $$
declare g public.survivor_games%rowtype; n int; v_alive int; v_nopick int; v_pending int;
begin
  if not pg_try_advisory_xact_lock(884423) then return; end if;
  for g in select * from public.survivor_games where status = 'open' and start_at <= now() for update loop
    select count(*) into n from public.survivor_players where game_id = g.id;
    if n < 2 then update public.survivor_games set status = 'cancelled', note = 'Not enough players joined (at least 2 needed).' where id = g.id;
    else update public.survivor_games set status = 'running', day = 1, day_deadline = now() + g.pick_hours * interval '1 hour' where id = g.id;
      if g.kind = 'sitewide' then perform public._feed('survivor', null, 'Survivor "' || g.name || '" has begun with ' || n || ' players. Pick a market to survive!', true, jsonb_build_object('survivor', g.id)); end if;
    end if;
  end loop;
  for g in select * from public.survivor_games where status = 'running' and day_deadline <= now() for update loop
    select count(*) into v_alive from public.survivor_players where game_id = g.id and alive;
    select count(*) into v_nopick from public.survivor_players pl where pl.game_id = g.id and pl.alive and not exists (select 1 from public.survivor_picks sp where sp.game_id = g.id and sp.day = g.day and sp.user_id = pl.user_id);
    if v_nopick > 0 and v_nopick < v_alive then
      update public.survivor_players pl set alive = false, eliminated_day = g.day where pl.game_id = g.id and pl.alive and not exists (select 1 from public.survivor_picks sp where sp.game_id = g.id and sp.day = g.day and sp.user_id = pl.user_id);
    elsif v_nopick = v_alive then
      perform public._survivor_finish(g.id); continue;
    end if;
    select count(*) into v_pending from public.survivor_picks sp join public.survivor_players pl on pl.game_id = sp.game_id and pl.user_id = sp.user_id where sp.game_id = g.id and sp.day = g.day and sp.correct is null and pl.alive;
    if v_pending = 0 then
      select count(*) into v_alive from public.survivor_players where game_id = g.id and alive;
      if v_alive <= 1 then perform public._survivor_finish(g.id);
      else update public.survivor_games set day = day + 1, day_deadline = now() + g.pick_hours * interval '1 hour' where id = g.id; end if;
    end if;
  end loop;
end $$;

create or replace function public.survivor_overview() returns json
language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(x order by x.start_at desc), '[]'::json) from (
    select g.id, g.name, g.code, g.kind, ph.username::text as host_name, g.host = auth.uid() as is_host, g.status, g.start_at, g.pick_hours, g.day, g.day_deadline, g.prize_text, g.prize_tokens, g.prize_item, si.name as prize_item_name, g.invite_only, g.champion_prize, g.note,
      (select count(*) from public.survivor_players where game_id = g.id)::int as players, (select count(*) from public.survivor_players where game_id = g.id and alive)::int as alive_count,
      exists (select 1 from public.survivor_players where game_id = g.id and user_id = auth.uid()) as joined,
      exists (select 1 from public.survivor_players where game_id = g.id and user_id = auth.uid() and alive) as me_alive,
      exists (select 1 from public.survivor_invites where game_id = g.id and user_id = auth.uid()) as invited,
      (select json_build_object('market_id', sp.market_id, 'side', sp.side, 'correct', sp.correct) from public.survivor_picks sp where sp.game_id = g.id and sp.day = g.day and sp.user_id = auth.uid()) as my_pick
    from public.survivor_games g join public.profiles ph on ph.id = g.host left join public.shop_items si on si.id = g.prize_item
    where auth.uid() is not null and (g.kind = 'sitewide' or g.host = auth.uid() or exists (select 1 from public.survivor_players where game_id = g.id and user_id = auth.uid()) or exists (select 1 from public.survivor_invites where game_id = g.id and user_id = auth.uid()))
      and (g.status in ('open','running') or g.created_at > now() - interval '14 days')) x $$;

create or replace function public.survivor_detail(p_id bigint) returns json
language plpgsql stable security definer set search_path = public as $$
declare g public.survivor_games%rowtype;
begin
  select * into g from public.survivor_games where id = p_id;
  if not found then return null; end if;
  return json_build_object(
    'players', coalesce((select json_agg(json_build_object('username', p.username::text, 'alive', sp.alive, 'eliminated_day', sp.eliminated_day) order by sp.alive desc, p.username::text) from public.survivor_players sp join public.profiles p on p.id = sp.user_id where sp.game_id = p_id), '[]'::json),
    'picks', coalesce((select json_agg(json_build_object('day', k.day, 'username', p.username::text, 'market_id', k.market_id, 'question', m.question, 'side', k.side, 'correct', k.correct) order by k.day desc, p.username::text)
        from public.survivor_picks k join public.profiles p on p.id = k.user_id join public.markets m on m.id = k.market_id
       where k.game_id = p_id and (k.day < g.day or g.status in ('done') or g.day_deadline <= now() or k.user_id = auth.uid())), '[]'::json),
    'picked_today', (select count(*) from public.survivor_picks where game_id = p_id and day = g.day),
    'invited_users', coalesce((select json_agg(p.username::text) from public.survivor_invites i join public.profiles p on p.id = i.user_id where i.game_id = p_id), '[]'::json));
end $$;

-- ---------- polls ----------
create table public.polls (
  id bigint generated always as identity primary key,
  question text not null check (char_length(question) between 5 and 160), options text[] not null check (cardinality(options) between 2 and 6),
  created_by uuid references public.profiles(id) on delete set null, suggested_by uuid references public.profiles(id) on delete set null,
  status text not null default 'open' check (status in ('pending','open','closed','rejected')),
  closes_at timestamptz, result int, pool numeric, created_at timestamptz not null default now(), closed_at timestamptz);
create table public.poll_votes (poll_id bigint not null references public.polls(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade, option int not null, primary key (poll_id, user_id));
create table public.poll_bets (poll_id bigint not null references public.polls(id) on delete cascade, user_id uuid not null references public.profiles(id) on delete cascade, option int not null, amount numeric not null check (amount >= 10), payout numeric, primary key (poll_id, user_id));
alter table public.polls enable row level security; alter table public.poll_votes enable row level security; alter table public.poll_bets enable row level security;

create or replace function public._poll_close(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare p public.polls%rowtype; v_top int; v_ties int; v_max int; v_pool numeric; v_win numeric;
begin
  select * into p from public.polls where id = p_id for update;
  if p.status <> 'open' then return; end if;
  select max(c) into v_max from (select count(*) c from public.poll_votes where poll_id = p_id group by option) x;
  select count(*) into v_ties from (select option from public.poll_votes where poll_id = p_id group by option having count(*) = v_max) x;
  select coalesce(sum(amount), 0) into v_pool from public.poll_bets where poll_id = p_id;
  if v_max is null or v_ties > 1 then
    update public.profiles set balance = balance + b.amount from public.poll_bets b where b.poll_id = p_id and public.profiles.id = b.user_id;
    update public.poll_bets set payout = amount where poll_id = p_id;
    update public.polls set status = 'closed', closed_at = now(), pool = v_pool where id = p_id;
    perform public._feed('poll', null, 'The poll "' || p.question || '" ended in a tie. All bets were refunded.', false, jsonb_build_object('poll', p_id));
    return;
  end if;
  select option into v_top from public.poll_votes where poll_id = p_id group by option having count(*) = v_max limit 1;
  select coalesce(sum(amount), 0) into v_win from public.poll_bets where poll_id = p_id and option = v_top;
  if v_win = 0 then
    update public.profiles set balance = balance + b.amount from public.poll_bets b where b.poll_id = p_id and public.profiles.id = b.user_id;
    update public.poll_bets set payout = amount where poll_id = p_id;
  else
    update public.profiles set balance = balance + round(b.amount * v_pool / v_win, 2) from public.poll_bets b where b.poll_id = p_id and b.option = v_top and public.profiles.id = b.user_id;
    update public.poll_bets set payout = case when option = v_top then round(amount * v_pool / v_win, 2) else 0 end where poll_id = p_id;
  end if;
  update public.polls set status = 'closed', result = v_top, closed_at = now(), pool = v_pool where id = p_id;
  perform public._feed('poll', null, 'The poll "' || p.question || '" ended: "' || p.options[v_top + 1] || '" won.', false, jsonb_build_object('poll', p_id));
end $$;

create or replace function public._poll_sweep() returns void language plpgsql security definer set search_path = public as $$
declare r record; begin for r in select id from public.polls where status = 'open' and closes_at <= now() loop perform public._poll_close(r.id); end loop; end $$;

create or replace function public.poll_create(p_question text, p_options text[], p_hours numeric) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  perform public.require_staff();
  if p_hours is null or p_hours <= 0 or p_hours > 720 then raise exception 'Poll length must be up to 720 hours.'; end if;
  insert into public.polls (question, options, created_by, closes_at) values (btrim(p_question), (select array_agg(btrim(x)) from unnest(p_options) x where btrim(x) <> ''), auth.uid(), now() + p_hours * interval '1 hour') returning id into v_id;
  perform public._feed('poll', auth.uid(), 'opened a new poll: "' || btrim(p_question) || '"', false, jsonb_build_object('poll', v_id));
  return v_id;
end $$;

create or replace function public.poll_suggest(p_question text, p_options text[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if (select count(*) from public.polls where suggested_by = auth.uid() and status = 'pending') >= 3 then raise exception 'You already have 3 suggestions waiting for review.'; end if;
  insert into public.polls (question, options, suggested_by, status) values (btrim(p_question), (select array_agg(btrim(x)) from unnest(p_options) x where btrim(x) <> ''), auth.uid(), 'pending');
end $$;

create or replace function public.poll_review(p_id bigint, p_approve boolean, p_hours numeric default 48) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public.require_staff();
  if p_approve then update public.polls set status = 'open', created_by = auth.uid(), closes_at = now() + coalesce(p_hours, 48) * interval '1 hour' where id = p_id and status = 'pending';
    perform public._feed('poll', (select suggested_by from public.polls where id = p_id), 'suggested a poll that is now open: "' || (select question from public.polls where id = p_id) || '"', false, jsonb_build_object('poll', p_id));
  else update public.polls set status = 'rejected' where id = p_id and status = 'pending'; end if;
end $$;

create or replace function public.poll_close(p_id bigint) returns void language plpgsql security definer set search_path = public as $$
begin perform public.require_staff(); perform public._poll_close(p_id); end $$;

create or replace function public.poll_vote(p_id bigint, p_option int) returns void
language plpgsql security definer set search_path = public as $$
declare p public.polls%rowtype;
begin
  select * into p from public.polls where id = p_id;
  if not found or p.status <> 'open' or p.closes_at <= now() then raise exception 'That poll is closed.'; end if;
  if p_option < 0 or p_option >= cardinality(p.options) then raise exception 'Bad option.'; end if;
  insert into public.poll_votes (poll_id, user_id, option) values (p_id, auth.uid(), p_option) on conflict (poll_id, user_id) do update set option = excluded.option;
end $$;

create or replace function public.poll_bet(p_id bigint, p_option int, p_amount numeric) returns void
language plpgsql security definer set search_path = public as $$
declare p public.polls%rowtype; v_bal numeric;
begin
  select * into p from public.polls where id = p_id;
  if not found or p.status <> 'open' or p.closes_at <= now() then raise exception 'That poll is closed.'; end if;
  if p_option < 0 or p_option >= cardinality(p.options) then raise exception 'Bad option.'; end if;
  if p_amount is null or p_amount < 10 or p_amount > 200 or p_amount <> floor(p_amount) then raise exception 'Bet between 10 and 200 tokens (whole numbers).'; end if;
  if exists (select 1 from public.poll_bets where poll_id = p_id and user_id = auth.uid()) then raise exception 'You already placed a bet on this poll.'; end if;
  select balance into v_bal from public.profiles where id = auth.uid() for update;
  if v_bal < p_amount then raise exception 'You do not have enough tokens.'; end if;
  update public.profiles set balance = balance - p_amount where id = auth.uid();
  insert into public.poll_bets (poll_id, user_id, option, amount) values (p_id, auth.uid(), p_option, p_amount);
end $$;

-- percentages stay hidden until the poll is over, or until you have placed your own bet
create or replace function public.polls_list() returns json
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  perform public._poll_sweep();
  return coalesce((select json_agg(x order by x.sort_key desc) from (
    select p.id as sort_key, p.id, p.question, p.options, p.status, p.closes_at, p.result, p.pool, p.created_at,
      (select username::text from public.profiles where id = coalesce(p.suggested_by, p.created_by)) as by_name, p.suggested_by is not null as suggested,
      (select v.option from public.poll_votes v where v.poll_id = p.id and v.user_id = auth.uid()) as my_vote,
      (select json_build_object('option', b.option, 'amount', b.amount, 'payout', b.payout) from public.poll_bets b where b.poll_id = p.id and b.user_id = auth.uid()) as my_bet,
      (select count(*) from public.poll_votes where poll_id = p.id)::int as votes,
      (select count(*) from public.poll_bets where poll_id = p.id)::int as bets,
      (select coalesce(sum(amount), 0) from public.poll_bets where poll_id = p.id) as bet_total,
      case when p.status = 'closed' or exists (select 1 from public.poll_bets b where b.poll_id = p.id and b.user_id = auth.uid()) or public.is_staff() then
        (select json_agg(json_build_object('votes', (select count(*) from public.poll_votes v where v.poll_id = p.id and v.option = i - 1), 'bets', (select coalesce(sum(b.amount), 0) from public.poll_bets b where b.poll_id = p.id and b.option = i - 1))) from generate_series(1, cardinality(p.options)) i) end as tally
    from public.polls p
    where (p.status in ('open', 'closed') and (p.status = 'open' or p.closed_at > now() - interval '14 days'))
       or (p.status = 'pending' and (p.suggested_by = auth.uid() or public.is_staff()))) x), '[]'::json);
end $$;

revoke all on function public._survivor_add(bigint, uuid), public._survivor_finish(bigint), public._survivor_on_resolve(bigint, text), public.survivor_tick(), public._poll_close(bigint), public._poll_sweep() from public, anon, authenticated;
revoke all on function public.survivor_create(jsonb, text), public.survivor_create_sitewide(jsonb), public.survivor_join(text), public.survivor_invite_user(bigint, text), public.survivor_invite_respond(bigint, boolean), public.survivor_leave(bigint), public.survivor_cancel(bigint), public.survivor_pick(bigint, bigint, text), public.survivor_overview(), public.survivor_detail(bigint),
  public.poll_create(text, text[], numeric), public.poll_suggest(text, text[]), public.poll_review(bigint, boolean, numeric), public.poll_close(bigint), public.poll_vote(bigint, int), public.poll_bet(bigint, int, numeric), public.polls_list(), public.set_season_end(timestamptz) from public, anon;
grant execute on function public.survivor_create(jsonb, text), public.survivor_create_sitewide(jsonb), public.survivor_join(text), public.survivor_invite_user(bigint, text), public.survivor_invite_respond(bigint, boolean), public.survivor_leave(bigint), public.survivor_cancel(bigint), public.survivor_pick(bigint, bigint, text), public.survivor_overview(), public.survivor_detail(bigint),
  public.poll_create(text, text[], numeric), public.poll_suggest(text, text[]), public.poll_review(bigint, boolean, numeric), public.poll_close(bigint), public.poll_vote(bigint, int), public.poll_bet(bigint, int, numeric), public.polls_list(), public.set_season_end(timestamptz) to authenticated;
;

-- ===== exchange =====

create table public.ex_offers (
  id bigint generated always as identity primary key, poster uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'open' check (status in ('open','filled','cancelled','expired')),
  give jsonb not null, want jsonb not null default '[]', note text check (note is null or char_length(note) <= 140),
  created_at timestamptz not null default now(), expires_at timestamptz not null default now() + interval '7 days', filled_by uuid references public.profiles(id) on delete set null, filled_at timestamptz);
create index ex_offers_idx on public.ex_offers (status, id desc);
create table public.ex_counters (
  id bigint generated always as identity primary key, offer_id bigint not null references public.ex_offers(id) on delete cascade, from_user uuid not null references public.profiles(id) on delete cascade,
  give jsonb not null, note text check (note is null or char_length(note) <= 140), status text not null default 'pending' check (status in ('pending','accepted','rejected','withdrawn')), created_at timestamptz not null default now());
create table public.ex_trades (id bigint generated always as identity primary key, ts timestamptz not null default now(), a uuid references public.profiles(id) on delete set null, b uuid references public.profiles(id) on delete set null, a_gave jsonb not null, b_gave jsonb not null, summary text);
create table public.ex_prices (id bigint generated always as identity primary key, ts timestamptz not null default now(), asset_key text not null, label text not null, price numeric not null, qty numeric);
create index ex_prices_idx on public.ex_prices (asset_key, ts desc);
create table public.ex_chat (id bigint generated always as identity primary key, user_id uuid not null references public.profiles(id) on delete cascade, body text not null check (char_length(body) between 1 and 300), created_at timestamptz not null default now());
alter table public.ex_offers enable row level security; alter table public.ex_counters enable row level security; alter table public.ex_trades enable row level security; alter table public.ex_prices enable row level security; alter table public.ex_chat enable row level security;

create or replace function public._ex_validate_give(p_uid uuid, p_items jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb; v_tok numeric := 0; v_bal numeric; v_keys text[] := '{}'; k text; v_sh numeric; m public.markets%rowtype;
begin
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) > 10 then raise exception 'A side can hold up to 10 things.'; end if;
  for it in select value from jsonb_array_elements(p_items) loop
    if it ->> 'kind' = 'tokens' then
      if coalesce((it ->> 'amount')::numeric, 0) < 1 or (it ->> 'amount')::numeric <> floor((it ->> 'amount')::numeric) then raise exception 'Token amounts must be whole numbers.'; end if;
      v_tok := v_tok + (it ->> 'amount')::numeric;
    elsif it ->> 'kind' = 'item' then
      k := 'i:' || (it ->> 'item_id');
      if k = any (v_keys) then raise exception 'Duplicate item.'; end if; v_keys := v_keys || k;
      if not exists (select 1 from public.shop_items where id = it ->> 'item_id') then raise exception 'Unknown banner or icon.'; end if;
      if not exists (select 1 from public.user_items where user_id = p_uid and item_id = it ->> 'item_id') then raise exception 'The giver does not own %.', (select name from public.shop_items where id = it ->> 'item_id'); end if;
    elsif it ->> 'kind' = 'position' then
      k := 'p:' || (it ->> 'market_id') || ':' || (it ->> 'side');
      if k = any (v_keys) then raise exception 'Duplicate position.'; end if; v_keys := v_keys || k;
      select x.shares into v_sh from public.positions x where x.user_id = p_uid and x.market_id = (it ->> 'market_id')::bigint and x.side = it ->> 'side';
      if v_sh is null or v_sh <= 0 then raise exception 'The giver no longer holds one of the positions.'; end if;
      select * into m from public.markets where id = (it ->> 'market_id')::bigint;
      if m.status <> 'open' or (m.closes_at is not null and m.closes_at <= now()) then raise exception 'One of the positions is in a closed market.'; end if;
      if public._h2h_locked(p_uid, m.id) then raise exception 'A Head-to-Head position cannot be traded.'; end if;
    else raise exception 'Bad item.'; end if;
  end loop;
  select balance into v_bal from public.profiles where id = p_uid;
  if v_tok > v_bal then raise exception 'Not enough tokens.'; end if;
end $$;

create or replace function public._ex_validate_receive(p_uid uuid, p_items jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb;
begin
  for it in select value from jsonb_array_elements(p_items) loop
    if it ->> 'kind' = 'item' and exists (select 1 from public.user_items where user_id = p_uid and item_id = it ->> 'item_id') then
      raise exception 'The receiver already owns %.', (select name from public.shop_items where id = it ->> 'item_id'); end if;
    if it ->> 'kind' = 'position' then
      if not public._ffa_active() and exists (select 1 from public.positions where user_id = p_uid and market_id = (it ->> 'market_id')::bigint and shares > 0) then raise exception 'The receiver already holds a position in one of those markets.'; end if;
      if public._team_blocks(p_uid, (it ->> 'market_id')::bigint) then raise exception 'The receiver''s team holds a position in one of those markets.'; end if;
    end if;
  end loop;
end $$;

create or replace function public._ex_move(p_from uuid, p_to uuid, p_items jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare it jsonb; v_sh numeric; v_val numeric; m public.markets%rowtype;
begin
  for it in select value from jsonb_array_elements(p_items) loop
    if it ->> 'kind' = 'tokens' then
      update public.profiles set balance = balance - (it ->> 'amount')::numeric where id = p_from;
      update public.profiles set balance = balance + (it ->> 'amount')::numeric where id = p_to;
    elsif it ->> 'kind' = 'item' then
      delete from public.user_items where user_id = p_from and item_id = it ->> 'item_id';
      update public.profiles set banner = null where id = p_from and banner = it ->> 'item_id';
      update public.profiles set icon = null where id = p_from and icon = it ->> 'item_id';
      insert into public.user_items (user_id, item_id) values (p_to, it ->> 'item_id') on conflict do nothing;
    else
      select * into m from public.markets where id = (it ->> 'market_id')::bigint;
      select shares into v_sh from public.positions where user_id = p_from and market_id = m.id and side = it ->> 'side';
      v_val := v_sh * (case when it ->> 'side' = 'yes' then m.money_yes else m.money_no end) / (m.money_yes + m.money_no);
      delete from public.positions where user_id = p_from and market_id = m.id and side = it ->> 'side';
      insert into public.positions (user_id, market_id, side, shares, invested) values (p_to, m.id, it ->> 'side', v_sh, v_val)
        on conflict (user_id, market_id, side) do update set shares = public.positions.shares + excluded.shares, invested = public.positions.invested + excluded.invested;
    end if;
  end loop;
end $$;

create or replace function public._ex_label(it jsonb) returns text language sql stable security definer set search_path = public as $$
  select case it ->> 'kind' when 'tokens' then (it ->> 'amount') || ' tokens'
    when 'item' then coalesce((select name from public.shop_items where id = it ->> 'item_id'), 'item')
    else upper(it ->> 'side') || ' in "' || coalesce((select left(question, 50) from public.markets where id = (it ->> 'market_id')::bigint), '?') || '"' end $$;

create or replace function public._ex_execute(p_a uuid, p_a_gives jsonb, p_b uuid, p_b_gives jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_has_pos boolean; v_tok numeric := 0; it jsonb; v_asset jsonb; v_key text; v_label text; v_qty numeric; v_sum text; v_big boolean;
begin
  if p_a = p_b then raise exception 'You cannot trade with yourself.'; end if;
  perform 1 from public.profiles where id in (p_a, p_b) order by id for update;
  perform public._ex_validate_give(p_a, p_a_gives); perform public._ex_validate_give(p_b, p_b_gives);
  perform public._ex_validate_receive(p_a, p_b_gives); perform public._ex_validate_receive(p_b, p_a_gives);
  perform public._ex_move(p_a, p_b, p_a_gives); perform public._ex_move(p_b, p_a, p_b_gives);
  select exists (select 1 from jsonb_array_elements(p_a_gives || p_b_gives) x where x ->> 'kind' = 'position') into v_has_pos;
  if not v_has_pos then
    for it in select value from jsonb_array_elements(p_a_gives) loop if it ->> 'kind' = 'tokens' then v_tok := v_tok + (it ->> 'amount')::numeric; end if; end loop;
    if v_tok > 0 then insert into public.bonus_awards (user_id, amount, reason) values (p_a, -v_tok, 'exchange'), (p_b, v_tok, 'exchange'); end if;
    v_tok := 0;
    for it in select value from jsonb_array_elements(p_b_gives) loop if it ->> 'kind' = 'tokens' then v_tok := v_tok + (it ->> 'amount')::numeric; end if; end loop;
    if v_tok > 0 then insert into public.bonus_awards (user_id, amount, reason) values (p_b, -v_tok, 'exchange'), (p_a, v_tok, 'exchange'); end if;
  end if;
  v_sum := (select string_agg(public._ex_label(x), ', ') from jsonb_array_elements(p_a_gives) x) || ' for ' || (select string_agg(public._ex_label(x), ', ') from jsonb_array_elements(p_b_gives) x);
  insert into public.ex_trades (a, b, a_gave, b_gave, summary) values (p_a, p_b, p_a_gives, p_b_gives, v_sum);
  -- price discovery: tokens for exactly one asset
  if jsonb_array_length(p_a_gives) = 1 and jsonb_array_length(p_b_gives) = 1 and ((p_a_gives -> 0 ->> 'kind' = 'tokens') <> (p_b_gives -> 0 ->> 'kind' = 'tokens')) then
    v_tok := coalesce((case when p_a_gives -> 0 ->> 'kind' = 'tokens' then p_a_gives -> 0 ->> 'amount' else p_b_gives -> 0 ->> 'amount' end)::numeric, 0);
    v_asset := case when p_a_gives -> 0 ->> 'kind' = 'tokens' then p_b_gives -> 0 else p_a_gives -> 0 end;
    v_key := case when v_asset ->> 'kind' = 'item' then 'item:' || (v_asset ->> 'item_id') else 'pos:' || (v_asset ->> 'market_id') || ':' || (v_asset ->> 'side') end;
    v_label := public._ex_label(v_asset);
    v_qty := case when v_asset ->> 'kind' = 'position' then (select shares from public.positions where user_id in (p_a, p_b) and market_id = (v_asset ->> 'market_id')::bigint and side = v_asset ->> 'side' limit 1) end;
    insert into public.ex_prices (asset_key, label, price, qty) values (v_key, v_label, v_tok, v_qty);
  end if;
  v_big := v_tok >= 500;
  perform public._feed('exchange', p_b, 'traded on the Exchange: ' || v_sum, v_big, '{}');
end $$;

create or replace function public.ex_post(p_give jsonb, p_want jsonb, p_note text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare v_id bigint; it jsonb;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if jsonb_array_length(coalesce(p_give, '[]')) = 0 then raise exception 'Offer at least one thing.'; end if;
  perform public._ex_validate_give(auth.uid(), p_give);
  if jsonb_typeof(coalesce(p_want, '[]')) <> 'array' or jsonb_array_length(coalesce(p_want, '[]')) > 10 then raise exception 'You can ask for up to 10 things.'; end if;
  for it in select value from jsonb_array_elements(coalesce(p_want, '[]')) loop
    if it ->> 'kind' not in ('tokens','item','position') then raise exception 'Bad item in the ask.'; end if;
    if it ->> 'kind' = 'tokens' and coalesce((it ->> 'amount')::numeric, 0) < 1 then raise exception 'Token amounts must be at least 1.'; end if;
  end loop;
  if (select count(*) from public.ex_offers where poster = auth.uid() and status = 'open') >= 10 then raise exception 'You have 10 open offers already.'; end if;
  insert into public.ex_offers (poster, give, want, note) values (auth.uid(), p_give, coalesce(p_want, '[]'), nullif(btrim(coalesce(p_note, '')), '')) returning id into v_id;
  return v_id;
end $$;

create or replace function public.ex_cancel(p_id bigint) returns void language plpgsql security definer set search_path = public as $$
begin
  update public.ex_offers set status = 'cancelled' where id = p_id and poster = auth.uid() and status = 'open';
  if not found then raise exception 'Offer not found.'; end if;
  update public.ex_counters set status = 'rejected' where offer_id = p_id and status = 'pending';
end $$;

create or replace function public.ex_accept(p_id bigint) returns void
language plpgsql security definer set search_path = public as $$
declare o public.ex_offers%rowtype;
begin
  select * into o from public.ex_offers where id = p_id for update;
  if not found or o.status <> 'open' or o.expires_at <= now() then raise exception 'That offer is no longer open.'; end if;
  if o.poster = auth.uid() then raise exception 'That is your own offer.'; end if;
  if jsonb_array_length(o.want) = 0 then raise exception 'This offer is open to counter offers only. Make a counter offer.'; end if;
  perform public._ex_execute(o.poster, o.give, auth.uid(), o.want);
  update public.ex_offers set status = 'filled', filled_by = auth.uid(), filled_at = now() where id = p_id;
  update public.ex_counters set status = 'rejected' where offer_id = p_id and status = 'pending';
end $$;

create or replace function public.ex_counter(p_offer bigint, p_give jsonb, p_note text default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare o public.ex_offers%rowtype; v_id bigint;
begin
  select * into o from public.ex_offers where id = p_offer;
  if not found or o.status <> 'open' or o.expires_at <= now() then raise exception 'That offer is no longer open.'; end if;
  if o.poster = auth.uid() then raise exception 'You cannot counter your own offer.'; end if;
  if jsonb_array_length(coalesce(p_give, '[]')) = 0 then raise exception 'Counter with at least one thing.'; end if;
  perform public._ex_validate_give(auth.uid(), p_give);
  update public.ex_counters set status = 'withdrawn' where offer_id = p_offer and from_user = auth.uid() and status = 'pending';
  insert into public.ex_counters (offer_id, from_user, give, note) values (p_offer, auth.uid(), p_give, nullif(btrim(coalesce(p_note, '')), '')) returning id into v_id;
  return v_id;
end $$;

create or replace function public.ex_counter_respond(p_counter bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
declare c public.ex_counters%rowtype; o public.ex_offers%rowtype;
begin
  select * into c from public.ex_counters where id = p_counter for update;
  select * into o from public.ex_offers where id = c.offer_id for update;
  if not found or o.poster <> auth.uid() or c.status <> 'pending' or o.status <> 'open' then raise exception 'Counter offer not found.'; end if;
  if not p_accept then update public.ex_counters set status = 'rejected' where id = p_counter; return; end if;
  perform public._ex_execute(o.poster, o.give, c.from_user, c.give);
  update public.ex_offers set status = 'filled', filled_by = c.from_user, filled_at = now() where id = o.id;
  update public.ex_counters set status = case when id = p_counter then 'accepted' else 'rejected' end where offer_id = o.id and status = 'pending';
end $$;

create or replace function public.ex_counter_withdraw(p_counter bigint) returns void language plpgsql security definer set search_path = public as $$
begin update public.ex_counters set status = 'withdrawn' where id = p_counter and from_user = auth.uid() and status = 'pending'; end $$;

create or replace function public._ex_ok(p_uid uuid, p_items jsonb) returns boolean language plpgsql stable security definer set search_path = public as $$
begin perform public._ex_validate_give(p_uid, p_items); return true; exception when others then return false; end $$;

create or replace function public.ex_board() returns json
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  update public.ex_offers set status = 'expired' where status = 'open' and expires_at <= now();
  return json_build_object(
    'offers', coalesce((select json_agg(x order by x.id desc) from (
      select o.id, p.username::text as poster, o.poster = auth.uid() as mine, o.give, o.want, o.note, o.created_at, o.expires_at, public._ex_ok(o.poster, o.give) as live,
        (select json_build_object('id', c.id, 'status', c.status, 'give', c.give) from public.ex_counters c where c.offer_id = o.id and c.from_user = auth.uid() and c.status = 'pending' limit 1) as my_counter,
        case when o.poster = auth.uid() then (select coalesce(json_agg(json_build_object('id', c.id, 'from', (select username::text from public.profiles where id = c.from_user), 'give', c.give, 'note', c.note, 'created_at', c.created_at) order by c.id), '[]'::json) from public.ex_counters c where c.offer_id = o.id and c.status = 'pending') end as counters
      from public.ex_offers o join public.profiles p on p.id = o.poster where o.status = 'open' order by o.id desc limit 100) x), '[]'::json),
    'trades', coalesce((select json_agg(json_build_object('ts', t.ts, 'summary', t.summary, 'a', (select username::text from public.profiles where id = t.a), 'b', (select username::text from public.profiles where id = t.b)) order by t.id desc) from (select * from public.ex_trades order by id desc limit 30) t), '[]'::json),
    'prices', coalesce((select json_agg(json_build_object('key', s.asset_key, 'label', s.label, 'last', s.last, 'avg', s.avg, 'n', s.n, 'high', s.high, 'low', s.low) order by s.lastts desc) from (
        select asset_key, max(label) label, (array_agg(price order by ts desc))[1] as last, round(avg(price), 1) as avg, count(*) n, max(price) high, min(price) low, max(ts) lastts from public.ex_prices group by asset_key order by max(ts) desc limit 40) s), '[]'::json),
    'chat', coalesce((select json_agg(json_build_object('id', c.id, 'ts', c.created_at, 'username', (select username::text from public.profiles where id = c.user_id), 'body', c.body) order by c.id) from (select * from public.ex_chat order by id desc limit 60) c), '[]'::json));
end $$;

create or replace function public.ex_price_history(p_key text) returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('ts', ts, 'price', price, 'qty', qty) order by ts), '[]'::json) from (select * from public.ex_prices where asset_key = p_key order by ts desc limit 100) x $$;

create or replace function public.ex_chat_send(p_body text) returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if (select count(*) from public.ex_chat where user_id = auth.uid() and created_at > now() - interval '1 minute') >= 8 then raise exception 'Slow down a little.'; end if;
  insert into public.ex_chat (user_id, body) values (auth.uid(), btrim(p_body));
end $$;

revoke all on function public._ex_validate_give(uuid, jsonb), public._ex_validate_receive(uuid, jsonb), public._ex_move(uuid, uuid, jsonb), public._ex_label(jsonb), public._ex_execute(uuid, jsonb, uuid, jsonb), public._ex_ok(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.ex_post(jsonb, jsonb, text), public.ex_cancel(bigint), public.ex_accept(bigint), public.ex_counter(bigint, jsonb, text), public.ex_counter_respond(bigint, boolean), public.ex_counter_withdraw(bigint), public.ex_board(), public.ex_price_history(text), public.ex_chat_send(text) from public, anon;
grant execute on function public.ex_post(jsonb, jsonb, text), public.ex_cancel(bigint), public.ex_accept(bigint), public.ex_counter(bigint, jsonb, text), public.ex_counter_respond(bigint, boolean), public.ex_counter_withdraw(bigint), public.ex_board(), public.ex_price_history(text), public.ex_chat_send(text) to authenticated;
;

-- ===== exchange_market_impact_and_charts =====

-- an Exchange trade of an open position nudges the real market's odds toward the price people actually paid
create or replace function public._ex_market_impact(p_market bigint, p_side text, p_tokens numeric, p_shares numeric) returns void
language plpgsql security definer set search_path = public as $$
declare m public.markets%rowtype; tot numeric; p numeric; q numeric; w numeric; np numeric; v_yes numeric;
begin
  if p_shares is null or p_shares <= 0 or p_tokens is null or p_tokens <= 0 then return; end if;
  select * into m from public.markets where id = p_market for update;
  if m.status <> 'open' then return; end if;
  tot := m.money_yes + m.money_no;
  p := (case when p_side = 'yes' then m.money_yes else m.money_no end) / tot;
  q := least(greatest(p_tokens / p_shares, 0.02), 0.98);
  w := least(p_tokens / tot, 0.5);
  np := p + (q - p) * w;
  v_yes := case when p_side = 'yes' then np else 1 - np end;
  update public.markets set money_yes = greatest(1, v_yes * tot), money_no = greatest(1, (1 - v_yes) * tot) where id = p_market;
  select * into m from public.markets where id = p_market;
  insert into public.trade_log (market_id, user_id, kind, side, tokens, price_yes) values (p_market, null, 'sell', p_side, p_tokens, m.money_yes / (m.money_yes + m.money_no));
end $$;

create or replace function public._ex_execute(p_a uuid, p_a_gives jsonb, p_b uuid, p_b_gives jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare v_has_pos boolean; v_tok numeric := 0; it jsonb; v_asset jsonb; v_key text; v_label text; v_qty numeric; v_sum text; v_big boolean;
  v_posset jsonb; v_toks numeric := 0; v_tot numeric := 0; v_ids bigint[] := '{}'; v_sides text[] := '{}'; v_shs numeric[] := '{}'; v_vals numeric[] := '{}'; v_giver uuid; mk public.markets%rowtype; v_sh numeric; i int;
begin
  if p_a = p_b then raise exception 'You cannot trade with yourself.'; end if;
  perform 1 from public.profiles where id in (p_a, p_b) order by id for update;
  perform public._ex_validate_give(p_a, p_a_gives); perform public._ex_validate_give(p_b, p_b_gives);
  perform public._ex_validate_receive(p_a, p_b_gives); perform public._ex_validate_receive(p_b, p_a_gives);

  -- which side holds the positions, and how many tokens were paid for them
  if exists (select 1 from jsonb_array_elements(p_a_gives) x where x ->> 'kind' = 'position') and not exists (select 1 from jsonb_array_elements(p_b_gives) x where x ->> 'kind' = 'position') then
    v_posset := p_a_gives; v_giver := p_a; select coalesce(sum((x ->> 'amount')::numeric), 0) into v_toks from jsonb_array_elements(p_b_gives) x where x ->> 'kind' = 'tokens';
  elsif exists (select 1 from jsonb_array_elements(p_b_gives) x where x ->> 'kind' = 'position') and not exists (select 1 from jsonb_array_elements(p_a_gives) x where x ->> 'kind' = 'position') then
    v_posset := p_b_gives; v_giver := p_b; select coalesce(sum((x ->> 'amount')::numeric), 0) into v_toks from jsonb_array_elements(p_a_gives) x where x ->> 'kind' = 'tokens';
  end if;
  if v_posset is not null and v_toks > 0 and not exists (select 1 from jsonb_array_elements(v_posset) x where x ->> 'kind' = 'tokens') then
    for it in select value from jsonb_array_elements(v_posset) where value ->> 'kind' = 'position' loop
      select * into mk from public.markets where id = (it ->> 'market_id')::bigint;
      select shares into v_sh from public.positions where user_id = v_giver and market_id = mk.id and side = it ->> 'side';
      v_ids := v_ids || mk.id; v_sides := v_sides || (it ->> 'side'); v_shs := v_shs || v_sh;
      v_vals := v_vals || (v_sh * (case when it ->> 'side' = 'yes' then mk.money_yes else mk.money_no end) / (mk.money_yes + mk.money_no));
      v_tot := v_tot + v_vals[array_length(v_vals, 1)];
    end loop;
  end if;

  perform public._ex_move(p_a, p_b, p_a_gives); perform public._ex_move(p_b, p_a, p_b_gives);

  if v_tot > 0 then
    for i in 1..coalesce(array_length(v_ids, 1), 0) loop
      perform public._ex_market_impact(v_ids[i], v_sides[i], v_toks * v_vals[i] / v_tot, v_shs[i]);
    end loop;
  end if;

  select exists (select 1 from jsonb_array_elements(p_a_gives || p_b_gives) x where x ->> 'kind' = 'position') into v_has_pos;
  if not v_has_pos then
    for it in select value from jsonb_array_elements(p_a_gives) loop if it ->> 'kind' = 'tokens' then v_tok := v_tok + (it ->> 'amount')::numeric; end if; end loop;
    if v_tok > 0 then insert into public.bonus_awards (user_id, amount, reason) values (p_a, -v_tok, 'exchange'), (p_b, v_tok, 'exchange'); end if;
    v_tok := 0;
    for it in select value from jsonb_array_elements(p_b_gives) loop if it ->> 'kind' = 'tokens' then v_tok := v_tok + (it ->> 'amount')::numeric; end if; end loop;
    if v_tok > 0 then insert into public.bonus_awards (user_id, amount, reason) values (p_b, -v_tok, 'exchange'), (p_a, v_tok, 'exchange'); end if;
  end if;
  v_tok := 0;
  v_sum := (select string_agg(public._ex_label(x), ', ') from jsonb_array_elements(p_a_gives) x) || ' for ' || (select string_agg(public._ex_label(x), ', ') from jsonb_array_elements(p_b_gives) x);
  insert into public.ex_trades (a, b, a_gave, b_gave, summary) values (p_a, p_b, p_a_gives, p_b_gives, v_sum);
  if jsonb_array_length(p_a_gives) = 1 and jsonb_array_length(p_b_gives) = 1 and ((p_a_gives -> 0 ->> 'kind' = 'tokens') <> (p_b_gives -> 0 ->> 'kind' = 'tokens')) then
    v_tok := coalesce((case when p_a_gives -> 0 ->> 'kind' = 'tokens' then p_a_gives -> 0 ->> 'amount' else p_b_gives -> 0 ->> 'amount' end)::numeric, 0);
    v_asset := case when p_a_gives -> 0 ->> 'kind' = 'tokens' then p_b_gives -> 0 else p_a_gives -> 0 end;
    v_key := case when v_asset ->> 'kind' = 'item' then 'item:' || (v_asset ->> 'item_id') else 'pos:' || (v_asset ->> 'market_id') || ':' || (v_asset ->> 'side') end;
    v_label := public._ex_label(v_asset);
    v_qty := case when v_asset ->> 'kind' = 'position' then (select shares from public.positions where user_id in (p_a, p_b) and market_id = (v_asset ->> 'market_id')::bigint and side = v_asset ->> 'side' limit 1) end;
    insert into public.ex_prices (asset_key, label, price, qty) values (v_key, v_label, v_tok, v_qty);
  end if;
  v_big := v_tok >= 500;
  perform public._feed('exchange', p_b, 'traded on the Exchange: ' || v_sum, v_big, '{}');
end $$;

-- live chart data for any market or any banner/icon
create or replace function public.ex_chart(p_kind text, p_id text) returns json
language plpgsql stable security definer set search_path = public as $$
declare m public.markets%rowtype; s public.shop_items%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if p_kind = 'market' then
    select * into m from public.markets where id = p_id::bigint;
    if not found then return null; end if;
    return json_build_object('kind', 'market', 'title', m.question, 'status', m.status, 'current', m.money_yes / nullif(m.money_yes + m.money_no, 0),
      'points', coalesce((select json_agg(json_build_object('ts', x.ts, 'yes', x.price_yes) order by x.ts) from (select ts, price_yes from public.trade_log where market_id = m.id and price_yes is not null order by id desc limit 400) x), '[]'::json),
      'ex', coalesce((select json_agg(json_build_object('ts', e.ts, 'key', e.asset_key, 'price', e.price, 'qty', e.qty) order by e.ts) from public.ex_prices e where e.asset_key like 'pos:' || m.id || ':%'), '[]'::json));
  end if;
  select * into s from public.shop_items where id = p_id;
  if not found then return null; end if;
  return json_build_object('kind', 'item', 'title', s.name, 'base', case when s.price < 99999999 then s.price end, 'item_kind', s.kind,
    'last', (select price from public.ex_prices where asset_key = 'item:' || s.id order by ts desc limit 1),
    'points', coalesce((select json_agg(json_build_object('ts', e.ts, 'price', e.price) order by e.ts) from (select ts, price from public.ex_prices where asset_key = 'item:' || s.id order by ts desc limit 200) e), '[]'::json));
end $$;

revoke all on function public._ex_market_impact(bigint, text, numeric, numeric), public._ex_execute(uuid, jsonb, uuid, jsonb) from public, anon, authenticated;
revoke all on function public.ex_chart(text, text) from public, anon;
grant execute on function public.ex_chart(text, text) to authenticated;
;

-- ===== achievements_titles_feed_profiles =====

alter table public.profiles add column if not exists badges text[] not null default '{}';

create table public.achievements (
  id text primary key, name text not null, descr text not null, tier int not null check (tier between 1 and 5), glyph text not null, color text not null,
  stat text not null, threshold numeric not null, reward numeric not null default 0, scope text not null default 'user' check (scope in ('user','team')), sort int not null default 0);
create table public.user_achievements (user_id uuid not null references public.profiles(id) on delete cascade, ach_id text not null references public.achievements(id) on delete cascade, earned_at timestamptz not null default now(), primary key (user_id, ach_id));
create table public.nw_snapshots (user_id uuid not null references public.profiles(id) on delete cascade, day date not null, nw numeric not null, primary key (user_id, day));
create table public.weekly_titles (week_start date not null, title text not null, user_id uuid not null references public.profiles(id) on delete cascade, value numeric, consecutive int not null default 1, bonus numeric not null default 0, primary key (week_start, title));
alter table public.achievements enable row level security; alter table public.user_achievements enable row level security; alter table public.nw_snapshots enable row level security; alter table public.weekly_titles enable row level security;
alter table public.team_achievements add constraint team_ach_fk foreign key (ach_id) references public.achievements(id) on delete cascade;

insert into public.achievements (id, name, descr, tier, glyph, color, stat, threshold, scope, sort) values
('t1','First Steps','Make your first trade',1,'chart','#38bdf8','trades',1,'user',1),
('t10','Warming Up','Make 10 trades',1,'chart','#38bdf8','trades',10,'user',2),
('t50','Regular','Make 50 trades',2,'chart','#38bdf8','trades',50,'user',3),
('t100','Centurion','Make 100 trades',2,'shield','#38bdf8','trades',100,'user',4),
('t250','Market Maker','Make 250 trades',3,'bull','#38bdf8','trades',250,'user',5),
('t500','Machine','Make 500 trades',4,'bolt','#38bdf8','trades',500,'user',6),
('t1000','Floor Legend','Make 1,000 trades',5,'crown','#38bdf8','trades',1000,'user',7),
('mk5','Explorer','Trade 5 different markets',1,'flag','#34d399','markets_traded',5,'user',10),
('mk10','Wanderer','Trade 10 different markets',2,'flag','#34d399','markets_traded',10,'user',11),
('mk25','Globetrotter','Trade 25 different markets',3,'mountain','#34d399','markets_traded',25,'user',12),
('mk50','Omnivore','Trade 50 different markets',4,'mountain','#34d399','markets_traded',50,'user',13),
('bt100','Big Spender','Place a single 100-token bet',1,'coin','#fbbf24','big_trade',100,'user',20),
('bt250','High Roller','Place a single 250-token bet',2,'coin','#fbbf24','big_trade',250,'user',21),
('bt500','Whale','Place a single 500-token bet',3,'diamond','#fbbf24','big_trade',500,'user',22),
('bt1000','Leviathan','Place a single 1,000-token bet',4,'diamond','#fbbf24','big_trade',1000,'user',23),
('w1','Called It','Be right on a resolved market',1,'target','#f87171','wins',1,'user',30),
('w5','On a Roll','Be right on 5 resolved markets',1,'target','#f87171','wins',5,'user',31),
('w15','Sharp','Be right on 15 resolved markets',2,'target','#f87171','wins',15,'user',32),
('w30','Oracle','Be right on 30 resolved markets',3,'eye','#f87171','wins',30,'user',33),
('w75','Prophet','Be right on 75 resolved markets',4,'eye','#f87171','wins',75,'user',34),
('w150','Seer of Seers','Be right on 150 resolved markets',5,'eye','#f87171','wins',150,'user',35),
('wr60','Accurate','60% win rate over 10+ resolved bets',2,'medal','#f87171','win_rate',60,'user',40),
('wr70','Sharpshooter','70% win rate over 10+ resolved bets',3,'medal','#f87171','win_rate',70,'user',41),
('wr80','Sniper','80% win rate over 10+ resolved bets',4,'medal','#f87171','win_rate',80,'user',42),
('wr90','Untouchable','90% win rate over 10+ resolved bets',5,'medal','#f87171','win_rate',90,'user',43),
('bw100','Nice Pick','Win 100+ tokens of profit on one bet',1,'star','#fbbf24','best_win',100,'user',50),
('bw500','Jackpot','Win 500+ tokens of profit on one bet',3,'star','#fbbf24','best_win',500,'user',51),
('bw2000','Mega Win','Win 2,000+ tokens of profit on one bet',4,'star','#fbbf24','best_win',2000,'user',52),
('bw10000','Once in a Lifetime','Win 10,000+ tokens of profit on one bet',5,'star','#fbbf24','best_win',10000,'user',53),
('ls1','Against the Odds','Win a bet you bought below 20%',2,'rocket','#a78bfa','longshot_wins',1,'user',60),
('ls5','Longshot Legend','Win 5 bets you bought below 20%',4,'rocket','#a78bfa','longshot_wins',5,'user',61),
('nw1250','In the Green','Reach 1,250 tokens',1,'coin','#4ade80','net_worth',1250,'user',70),
('nw2000','Doubled Up','Reach 2,000 tokens',2,'coin','#4ade80','net_worth',2000,'user',71),
('nw5000','Big Fish','Reach 5,000 tokens',3,'diamond','#4ade80','net_worth',5000,'user',72),
('nw10000','Ten Grand','Reach 10,000 tokens',4,'diamond','#4ade80','net_worth',10000,'user',73),
('nw100000','Six Figures','Reach 100,000 tokens',5,'crown','#4ade80','net_worth',100000,'user',74),
('nw1000000','Millionaire','Reach 1,000,000 tokens',5,'sun','#4ade80','net_worth',1000000,'user',75),
('st3','Three-Peat','Keep a 3-day streak',1,'flame','#fb923c','streak',3,'user',80),
('st7','Week Warrior','Keep a 7-day streak',2,'flame','#fb923c','streak',7,'user',81),
('st14','Fortnight','Keep a 14-day streak',3,'flame','#fb923c','streak',14,'user',82),
('st30','Unbreakable','Keep a 30-day streak',4,'flame','#fb923c','streak',30,'user',83),
('st60','Eternal Flame','Keep a 60-day streak',5,'flame','#fb923c','streak',60,'user',84),
('hs3','Hot Hand','Net worth up 3 days in a row',2,'flame','#f43f5e','hot_streak',3,'user',90),
('hs7','Hot Streak','Profitable 7 days in a row',3,'flame','#f43f5e','hot_streak',7,'user',91),
('hs14','Inferno','Profitable 14 days in a row',5,'flame','#f43f5e','hot_streak',14,'user',92),
('p7_10','Strong Week','Grow your net worth 10% in 7 days',3,'chart','#f43f5e','profit_7d',10,'user',93),
('p7_50','Monster Week','Grow your net worth 50% in 7 days',5,'rocket','#f43f5e','profit_7d',50,'user',94),
('cb25','Bounce Back','Recover 25% from a low point',2,'mountain','#f43f5e','comeback',25,'user',95),
('cb100','Phoenix','Recover 100% from a low point',4,'flame','#f43f5e','comeback',100,'user',96),
('fr1','Hello, Friend','Make your first friend',1,'users','#ec4899','friends',1,'user',100),
('fr5','Five Friends','Have 5 friends',2,'users','#ec4899','friends',5,'user',101),
('fr10','Popular','Have 10 friends',3,'users','#ec4899','friends',10,'user',102),
('fr25','Social Butterfly','Have 25 friends',4,'users','#ec4899','friends',25,'user',103),
('g1','Generous','Send a gift',1,'gift','#ec4899','gifts_sent',1,'user',104),
('g10','Santa','Send 10 gifts',3,'gift','#ec4899','gifts_sent',10,'user',105),
('gt1000','Philanthropist','Gift 1,000 tokens in total',4,'heart','#ec4899','gift_tokens',1000,'user',106),
('cm1','Chatty','Post a comment on the activity feed',1,'chat','#ec4899','comments',1,'user',107),
('cm25','Commentator','Post 25 comments',2,'chat','#ec4899','comments',25,'user',108),
('rx25','Cheerleader','React to 25 feed posts',2,'heart','#ec4899','reactions',25,'user',109),
('h1','Duelist','Play a Head-to-Head',1,'swords','#f97316','h2h_played',1,'user',110),
('hw1','First Blood','Win a Head-to-Head',2,'swords','#f97316','h2h_wins',1,'user',111),
('hw5','Gladiator','Win 5 Head-to-Heads',3,'swords','#f97316','h2h_wins',5,'user',112),
('hw15','Arena Champion','Win 15 Head-to-Heads',4,'swords','#f97316','h2h_wins',15,'user',113),
('tp1','Contender','Play in a tournament',1,'trophy','#facc15','tourney_played',1,'user',120),
('tp5','Tournament Regular','Play in 5 tournaments',2,'trophy','#facc15','tourney_played',5,'user',121),
('tw1','Champion','Win a tournament',3,'trophy','#facc15','tourney_wins',1,'user',122),
('tw3','Dynasty','Win 3 tournaments',4,'crown','#facc15','tourney_wins',3,'user',123),
('tw10','Hall of Fame','Win 10 tournaments',5,'crown','#facc15','tourney_wins',10,'user',124),
('sv3','Still Standing','Survive 3 days in Survivor',2,'leaf','#22c55e','survivor_days',3,'user',130),
('sv7','Survivalist','Survive 7 days in Survivor',3,'leaf','#22c55e','survivor_days',7,'user',131),
('svw','Last One Standing','Win a Survivor game',4,'leaf','#22c55e','survivor_wins',1,'user',132),
('pv1','Voter','Vote in a poll',1,'poll','#60a5fa','polls_voted',1,'user',140),
('pv10','Pollster','Vote in 10 polls',2,'poll','#60a5fa','polls_voted',10,'user',141),
('pw1','Oddsmaker','Win a poll bet',2,'poll','#60a5fa','poll_wins',1,'user',142),
('pw5','Crowd Reader','Win 5 poll bets',3,'poll','#60a5fa','poll_wins',5,'user',143),
('ct1','Contrarian','Be right against the crowd',2,'bolt','#f472b6','contrarian',1,'user',150),
('ct5','Against the Crowd','Be right against the crowd 5 times',3,'bolt','#f472b6','contrarian',5,'user',151),
('ct25','Lone Wolf','Be right against the crowd 25 times',4,'bolt','#f472b6','contrarian',25,'user',152),
('tm1','Team Player','Join a team',1,'users','#2dd4bf','on_team',1,'user',160),
('tm5','Squad','Be on a team with 5+ members',2,'users','#2dd4bf','team_size',5,'user',161),
('tm10','Army','Be on a team with 10+ members',3,'shield','#2dd4bf','team_size',10,'user',162),
('ex1','Dealmaker','Make an Exchange trade',1,'exchange','#c084fc','exchange_trades',1,'user',170),
('ex10','Broker','Make 10 Exchange trades',3,'exchange','#c084fc','exchange_trades',10,'user',171),
('ex50','Tycoon','Make 50 Exchange trades',4,'exchange','#c084fc','exchange_trades',50,'user',172),
('it3','Collector','Own 3 banners or icons',1,'gift','#e879f9','items_owned',3,'user',180),
('it10','Hoarder','Own 10 banners or icons',3,'gift','#e879f9','items_owned',10,'user',181),
('it25','Curator','Own 25 banners or icons',4,'diamond','#e879f9','items_owned',25,'user',182),
('ti1','Title Holder','Hold a weekly title',3,'medal','#fde047','title_weeks',1,'user',190),
('ti3','Dynasty of the Week','Hold the same weekly title 3 weeks running',4,'crown','#fde047','title_streak',3,'user',191),
('ti8','Eternal Champion','Hold the same weekly title 8 weeks running',5,'crown','#fde047','title_streak',8,'user',192),
('tma3','Trio','Team with 3 members',1,'users','#2dd4bf','team_members',3,'team',300),
('tma5','Squad Goals','Team with 5 members',2,'users','#2dd4bf','team_members',5,'team',301),
('tma10','Battalion','Team with 10 members',3,'shield','#2dd4bf','team_members',10,'team',302),
('tma25','Legion','Team with 25 members',4,'shield','#2dd4bf','team_members',25,'team',303),
('tmw10','Team Sharp','10 winning team bets',2,'target','#2dd4bf','team_wins',10,'team',310),
('tmw50','Hive Mind','50 winning team bets',4,'eye','#2dd4bf','team_wins',50,'team',311),
('tmv5000','Deep Pockets','Team worth 5,000 tokens',3,'coin','#2dd4bf','team_total',5000,'team',320),
('tmv25000','Treasury','Team worth 25,000 tokens',4,'diamond','#2dd4bf','team_total',25000,'team',321),
('tmt1','Team Champions','Win a team tournament',4,'trophy','#2dd4bf','team_tourney_wins',1,'team',330);
update public.achievements set reward = case tier when 1 then 10 when 2 then 25 when 3 then 75 when 4 then 200 else 500 end;

create or replace function public._user_stats(p_uid uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_w int; v_l int; arr numeric[]; ser numeric[]; i int; v_hot int := 0; v_p7 numeric := 0; v_cb numeric := 0; v_min numeric; v_cur numeric := public._personal_w(p_uid); v_snap7 numeric;
begin
  select count(*) filter (where m.outcome = x.side), count(*) filter (where m.outcome in ('yes','no') and m.outcome <> x.side) into v_w, v_l
    from public.positions x join public.markets m on m.id = x.market_id where x.user_id = p_uid and m.status = 'resolved';
  select coalesce(array_agg(q.nw order by q.day desc), '{}') into arr from (select nw, day from public.nw_snapshots where user_id = p_uid order by day desc limit 40) q;
  ser := array[v_cur] || arr;
  i := 1; while i < array_length(ser, 1) and ser[i] > ser[i + 1] loop v_hot := v_hot + 1; i := i + 1; end loop;
  select nw into v_snap7 from public.nw_snapshots where user_id = p_uid and day <= (now() at time zone 'America/Los_Angeles')::date - 7 order by day desc limit 1;
  if v_snap7 is not null and v_snap7 > 0 then v_p7 := (v_cur - v_snap7) / v_snap7 * 100; end if;
  for i in reverse array_length(ser, 1)..1 loop
    if v_min is null or ser[i] < v_min then v_min := ser[i]; end if;
    if v_min > 0 then v_cb := greatest(v_cb, (ser[i] - v_min) / v_min * 100); end if;
  end loop;
  return jsonb_build_object(
    'trades', (select count(*) from public.trade_log where user_id = p_uid and kind in ('buy','sell')),
    'markets_traded', (select count(distinct market_id) from public.trade_log where user_id = p_uid and kind in ('buy','sell')),
    'big_trade', coalesce((select max(tokens) from public.trade_log where user_id = p_uid and kind = 'buy'), 0),
    'friends', (select count(*) from public.friendships f where f.status = 'accepted' and p_uid in (f.requester, f.addressee)),
    'net_worth', v_cur, 'wins', v_w, 'losses', v_l, 'win_rate', case when v_w + v_l >= 10 then 100.0 * v_w / (v_w + v_l) else 0 end,
    'best_win', coalesce((select max(x.shares - x.invested) from public.positions x join public.markets m on m.id = x.market_id where x.user_id = p_uid and m.status = 'resolved' and m.outcome = x.side), 0),
    'longshot_wins', (select count(*) from public.positions x join public.markets m on m.id = x.market_id where x.user_id = p_uid and m.status = 'resolved' and m.outcome = x.side and x.shares > 0 and x.invested / x.shares < 0.2),
    'streak', public.streak_days(p_uid), 'hot_streak', v_hot, 'profit_7d', v_p7, 'comeback', v_cb,
    'gifts_sent', (select count(*) from public.gifts where from_id = p_uid), 'gift_tokens', coalesce((select sum(amount) from public.gifts where from_id = p_uid and kind = 'tokens'), 0),
    'comments', (select count(*) from public.feed_comments where user_id = p_uid), 'reactions', (select count(*) from public.feed_reactions where user_id = p_uid),
    'h2h_played', (select count(*) from public.h2h where status = 'resolved' and p_uid in (challenger, opponent)), 'h2h_wins', (select count(*) from public.h2h where winner = p_uid),
    'tourney_played', (select count(distinct e.tournament_id) from public.t_entry_members em join public.t_entries e on e.id = em.entry_id join public.tournaments t on t.id = e.tournament_id where em.user_id = p_uid and t.status in ('running','done')),
    'tourney_wins', (select count(*) from public.tournaments t join public.t_entry_members em on em.entry_id = t.winner_entry where em.user_id = p_uid),
    'survivor_wins', (select count(*) from public.survivor_players sp join public.survivor_games g on g.id = sp.game_id where sp.user_id = p_uid and g.status = 'done' and sp.alive),
    'survivor_days', coalesce((select max(case when sp.alive then g.day - (case when g.status = 'done' then 0 else 1 end) else sp.eliminated_day - 1 end) from public.survivor_players sp join public.survivor_games g on g.id = sp.game_id where sp.user_id = p_uid and g.status in ('running','done')), 0),
    'polls_voted', (select count(*) from public.poll_votes where user_id = p_uid), 'poll_wins', (select count(*) from public.poll_bets where user_id = p_uid and payout > amount),
    'contrarian', (select count(*) from public.bonus_awards where user_id = p_uid and reason = 'contrarian bonus'),
    'on_team', (select count(*) from public.team_members where user_id = p_uid),
    'team_size', coalesce((select count(*) from public.team_members where team_id = public._team_of(p_uid)), 0),
    'exchange_trades', (select count(*) from public.ex_trades where p_uid in (a, b)),
    'items_owned', (select count(*) from public.user_items where user_id = p_uid),
    'title_weeks', (select count(*) from public.weekly_titles where user_id = p_uid), 'title_streak', coalesce((select max(consecutive) from public.weekly_titles where user_id = p_uid), 0));
end $$;

create or replace function public._team_stats(p_team bigint) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('team_members', (select count(*) from public.team_members where team_id = p_team),
    'team_wins', (select count(*) from public.team_tx where team_id = p_team and kind = 'win'),
    'team_total', public._team_total(p_team),
    'team_tourney_wins', (select count(*) from public.tournaments t join public.t_entries e on e.id = t.winner_entry where e.team_id = p_team)) $$;

create or replace function public._check_ach(p_uid uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s jsonb := public._user_stats(p_uid); a record; v_new jsonb := '[]'; v_team bigint := public._team_of(p_uid); ts jsonb;
begin
  for a in select * from public.achievements x where x.scope = 'user' and not exists (select 1 from public.user_achievements u where u.user_id = p_uid and u.ach_id = x.id) and coalesce((s ->> x.stat)::numeric, 0) >= x.threshold order by x.sort loop
    insert into public.user_achievements (user_id, ach_id) values (p_uid, a.id) on conflict do nothing;
    update public.profiles set balance = balance + a.reward where id = p_uid;
    insert into public.bonus_awards (user_id, amount, reason) values (p_uid, a.reward, 'achievement: ' || a.id);
    v_new := v_new || jsonb_build_array(jsonb_build_object('id', a.id, 'name', a.name, 'tier', a.tier, 'reward', a.reward));
    perform public._feed('achievement', p_uid, 'earned the achievement "' || a.name || '"', a.tier >= 4, jsonb_build_object('ach', a.id));
  end loop;
  if v_team is not null then
    ts := public._team_stats(v_team);
    for a in select * from public.achievements x where x.scope = 'team' and not exists (select 1 from public.team_achievements u where u.team_id = v_team and u.ach_id = x.id) and coalesce((ts ->> x.stat)::numeric, 0) >= x.threshold order by x.sort loop
      insert into public.team_achievements (team_id, ach_id) values (v_team, a.id) on conflict do nothing;
      update public.teams set pool = pool + a.reward where id = v_team;
      insert into public.team_tx (team_id, kind, amount, note) values (v_team, 'achievement', a.reward, a.name);
      perform public._feed('achievement', p_uid, 'and their team ' || (select name from public.teams where id = v_team) || ' unlocked "' || a.name || '"', a.tier >= 4, jsonb_build_object('ach', a.id));
    end loop;
  end if;
  return v_new;
end $$;

create or replace function public.check_achievements() returns json language plpgsql security definer set search_path = public as $$
begin if auth.uid() is null then return '[]'::json; end if; return public._check_ach(auth.uid())::json; end $$;

create or replace function public.check_all_achievements() returns void language plpgsql security definer set search_path = public as $$
declare r record; begin for r in select id from public.profiles loop perform public._check_ach(r.id); end loop; end $$;

create or replace function public.achievements_list() returns json
language plpgsql stable security definer set search_path = public as $$
declare s jsonb; ts jsonb := '{}'; v_team bigint := public._team_of(auth.uid());
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  s := public._user_stats(auth.uid());
  if v_team is not null then ts := public._team_stats(v_team); end if;
  return json_build_object(
    'catalog', coalesce((select json_agg(json_build_object('id', a.id, 'name', a.name, 'descr', a.descr, 'tier', a.tier, 'glyph', a.glyph, 'color', a.color, 'threshold', a.threshold, 'reward', a.reward, 'scope', a.scope,
        'progress', coalesce((case when a.scope = 'user' then s else ts end ->> a.stat)::numeric, 0),
        'earned_at', case when a.scope = 'user' then (select earned_at from public.user_achievements u where u.user_id = auth.uid() and u.ach_id = a.id) else (select earned_at from public.team_achievements u where u.team_id = v_team and u.ach_id = a.id) end) order by a.scope, a.sort) from public.achievements a), '[]'::json),
    'equipped', (select badges from public.profiles where id = auth.uid()));
end $$;

create or replace function public.equip_badges(p_ids text[]) returns void language plpgsql security definer set search_path = public as $$
declare v_clean text[];
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select coalesce(array_agg(distinct_id order by ord), '{}') into v_clean from (select x as distinct_id, min(o) as ord from unnest(p_ids) with ordinality t(x, o) group by x) q where exists (select 1 from public.user_achievements u where u.user_id = auth.uid() and u.ach_id = q.distinct_id);
  if cardinality(v_clean) > 3 then raise exception 'You can show up to 3 badges.'; end if;
  update public.profiles set badges = v_clean where id = auth.uid();
end $$;

drop function if exists public.cosmetics();
create or replace function public.cosmetics()
returns table(username text, avatar text, icon text, banner text, avatar_path text, badges text[], titles text[], team text)
language sql stable security definer set search_path = public as $$
  select p.username, p.avatar, p.icon, p.banner, p.avatar_path, p.badges,
         coalesce((select array_agg(wt.title || ':' || wt.consecutive) from public.weekly_titles wt where wt.user_id = p.id and wt.week_start = (select max(week_start) from public.weekly_titles)), '{}'),
         (select t.name from public.team_members tm join public.teams t on t.id = tm.team_id where tm.user_id = p.id)
    from public.profiles p $$;

create or replace function public._snapshot_nw() returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.nw_snapshots (user_id, day, nw) select p.id, (now() at time zone 'America/Los_Angeles')::date, public._personal_w(p.id) from public.profiles p on conflict do nothing;
end $$;

create or replace function public.award_weekly_titles() returns void
language plpgsql security definer set search_path = public as $$
declare ws date := date_trunc('week', now() at time zone 'America/Los_Angeles')::date - 7; we date; t text; v_user uuid; v_val numeric; v_prev int; v_cons int; v_bonus numeric;
begin
  we := ws + 7;
  if exists (select 1 from public.weekly_titles where week_start = ws) then return; end if;
  foreach t in array array['trader','winner','sharp','contrarian','gifter'] loop
    v_user := null; v_val := null;
    if t = 'trader' then
      select user_id, count(*) into v_user, v_val from public.trade_log where user_id is not null and kind in ('buy','sell') and (ts at time zone 'America/Los_Angeles')::date >= ws and (ts at time zone 'America/Los_Angeles')::date < we group by user_id having count(*) >= 5 order by count(*) desc, user_id limit 1;
    elsif t = 'winner' then
      select b.user_id, (b.nw - a.nw) / nullif(a.nw, 0) * 100 into v_user, v_val from public.nw_snapshots a join public.nw_snapshots b on b.user_id = a.user_id and b.day = we where a.day = ws and b.nw > a.nw order by (b.nw - a.nw) / nullif(a.nw, 0) desc, b.user_id limit 1;
    elsif t = 'sharp' then
      select x.user_id, count(*) into v_user, v_val from public.positions x join public.markets m on m.id = x.market_id where m.status = 'resolved' and m.outcome = x.side and (m.resolved_at at time zone 'America/Los_Angeles')::date >= ws and (m.resolved_at at time zone 'America/Los_Angeles')::date < we group by x.user_id having count(*) >= 2 order by count(*) desc, x.user_id limit 1;
    elsif t = 'contrarian' then
      select user_id, count(*) into v_user, v_val from public.bonus_awards where reason = 'contrarian bonus' and (created_at at time zone 'America/Los_Angeles')::date >= ws and (created_at at time zone 'America/Los_Angeles')::date < we group by user_id order by count(*) desc, user_id limit 1;
    else
      select from_id, sum(amount) into v_user, v_val from public.gifts where kind = 'tokens' and (created_at at time zone 'America/Los_Angeles')::date >= ws and (created_at at time zone 'America/Los_Angeles')::date < we group by from_id having sum(amount) >= 50 order by sum(amount) desc, from_id limit 1;
    end if;
    if v_user is not null then
      select consecutive into v_prev from public.weekly_titles where week_start = ws - 7 and title = t and user_id = v_user;
      v_cons := coalesce(v_prev, 0) + 1; v_bonus := 50 * least(v_cons, 10);
      insert into public.weekly_titles (week_start, title, user_id, value, consecutive, bonus) values (ws, t, v_user, v_val, v_cons, v_bonus);
      update public.profiles set balance = balance + v_bonus where id = v_user;
      insert into public.bonus_awards (user_id, amount, reason) values (v_user, v_bonus, 'weekly title: ' || t);
      perform public._feed('title', v_user, 'is now ' || case t when 'trader' then 'Trader of the Week' when 'winner' then 'Weekly Winner' when 'sharp' then 'Sharpshooter of the Week' when 'contrarian' then 'Contrarian of the Week' else 'Gifter of the Week' end
        || case when v_cons > 1 then ' for the ' || v_cons || 'th week in a row (+' || v_bonus || ' tokens)' else ' (+' || v_bonus || ' tokens)' end, true, jsonb_build_object('title', t));
    end if;
  end loop;
end $$;

create or replace function public.profile_stats(p_username text) returns json
language plpgsql stable security definer set search_path = public as $$
declare v_id uuid; v_show boolean; s jsonb; v_profit numeric; v_best record; v_team text;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  select id, show_activity into v_id, v_show from public.profiles where lower(username) = lower(p_username);
  if v_id is null then return null; end if;
  if v_id <> auth.uid() and not v_show and not public._are_friends(auth.uid(), v_id) then return json_build_object('hidden', true); end if;
  s := public._user_stats(v_id);
  v_profit := (s ->> 'net_worth')::numeric - 1000 - coalesce((select sum(amount) from public.bonus_awards where user_id = v_id and reason not like 'streak%'), 0);
  select m.question, x.shares - x.invested as profit into v_best from public.positions x join public.markets m on m.id = x.market_id where x.user_id = v_id and m.status = 'resolved' and m.outcome = x.side order by x.shares - x.invested desc limit 1;
  select t.name into v_team from public.team_members tm join public.teams t on t.id = tm.team_id where tm.user_id = v_id;
  return json_build_object('hidden', false, 'stats', s, 'career_profit', v_profit, 'career_return_pct', v_profit / 10.0, 'team', v_team,
    'biggest_win', case when v_best.profit is not null then json_build_object('question', v_best.question, 'profit', v_best.profit) end,
    'h2h_losses', (select count(*) from public.h2h where status = 'resolved' and p_username is not null and v_id in (challenger, opponent) and winner is distinct from v_id),
    'achievements', coalesce((select json_agg(ach_id order by earned_at) from public.user_achievements where user_id = v_id), '[]'::json),
    'badges', (select badges from public.profiles where id = v_id),
    'titles', coalesce((select json_agg(json_build_object('title', title, 'weeks', consecutive, 'week_start', week_start) order by week_start desc) from public.weekly_titles where user_id = v_id), '[]'::json));
end $$;

create or replace function public.feed_list(p_limit int default 60) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  return coalesce((select json_agg(x order by x.id desc) from (
    select e.id, e.kind, e.text, e.big, e.meta, e.created_at, (select username::text from public.profiles where id = e.actor) as actor,
      (select coalesce(json_object_agg(r.emoji, r.n), '{}'::json) from (select emoji, count(*) n from public.feed_reactions where event_id = e.id group by emoji) r) as reactions,
      (select coalesce(json_agg(emoji), '[]'::json) from public.feed_reactions where event_id = e.id and user_id = auth.uid()) as mine,
      (select count(*) from public.feed_comments where event_id = e.id)::int as comments
    from public.feed_events e order by e.id desc limit least(p_limit, 150)) x), '[]'::json);
end $$;

create or replace function public.feed_react(p_event bigint, p_emoji text) returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if exists (select 1 from public.feed_reactions where event_id = p_event and user_id = auth.uid() and emoji = p_emoji) then delete from public.feed_reactions where event_id = p_event and user_id = auth.uid() and emoji = p_emoji;
  else insert into public.feed_reactions (event_id, user_id, emoji) values (p_event, auth.uid(), p_emoji); end if;
end $$;

create or replace function public.feed_comments_list(p_event bigint) returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', c.id, 'username', p.username::text, 'body', c.body, 'ts', c.created_at) order by c.id), '[]'::json) from public.feed_comments c join public.profiles p on p.id = c.user_id where c.event_id = p_event $$;

create or replace function public.feed_comment(p_event bigint, p_body text) returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if (select count(*) from public.feed_comments where user_id = auth.uid() and created_at > now() - interval '1 minute') >= 6 then raise exception 'Slow down a little.'; end if;
  insert into public.feed_comments (event_id, user_id, body) values (p_event, auth.uid(), btrim(p_body));
end $$;

revoke all on function public._user_stats(uuid), public._team_stats(bigint), public._check_ach(uuid), public.check_all_achievements(), public._snapshot_nw(), public.award_weekly_titles() from public, anon, authenticated;
revoke all on function public.check_achievements(), public.achievements_list(), public.equip_badges(text[]), public.cosmetics(), public.profile_stats(text), public.feed_list(int), public.feed_react(bigint, text), public.feed_comments_list(bigint), public.feed_comment(bigint, text) from public, anon;
grant execute on function public.check_achievements(), public.achievements_list(), public.equip_badges(text[]), public.cosmetics(), public.profile_stats(text), public.feed_list(int), public.feed_react(bigint, text), public.feed_comments_list(bigint), public.feed_comment(bigint, text) to authenticated;
;

-- ===== hooks_trade_resolve_season_cron =====

create or replace function public.resolve_market(p_market bigint, p_outcome text)
returns void language plpgsql security definer set search_path to 'public' as $function$
declare m markets%rowtype; r text; v_win int; v_lose int; v_loser text; v_right int;
begin
  perform public.require_staff();
  if p_outcome not in ('yes','no','void') then raise exception 'Bad outcome'; end if;
  select * into m from markets where id = p_market for update;
  select role into r from profiles where id = auth.uid();
  if r is null or m.id is null or m.status <> 'open' or r not in ('owner','admin') then
    raise exception 'Not allowed'; end if;
  if p_outcome = 'void' then
    update profiles p set balance = p.balance + x.s
    from (select user_id, sum(invested) s from positions where market_id = p_market group by user_id) x
    where x.user_id = p.id;
  elsif m.is_motw then
    update profiles p set balance = p.balance + (2 * x.shares - x.invested)
    from positions x where x.user_id = p.id and x.market_id = p_market and x.side = p_outcome;
  else
    update profiles p set balance = p.balance + x.shares
    from positions x where x.user_id = p.id and x.market_id = p_market and x.side = p_outcome;
  end if;

  perform public._h2h_settle(p_market, p_outcome, m.is_motw);
  perform public._team_settle(p_market, p_outcome, m.is_motw);

  if p_outcome <> 'void' then
    v_loser := case when p_outcome = 'yes' then 'no' else 'yes' end;
    select count(distinct user_id) into v_win from trade_log where market_id = p_market and kind = 'buy' and side = p_outcome and user_id is not null;
    select count(distinct user_id) into v_lose from trade_log where market_id = p_market and kind = 'buy' and side = v_loser and user_id is not null;
    if v_lose > v_win then
      with w as (
        select x.user_id, round(0.25 * greatest((case when m.is_motw then 2 * x.shares - x.invested else x.shares end) - x.invested, 0), 2) b
          from positions x where x.market_id = p_market and x.side = p_outcome),
      paid as (update profiles p set balance = p.balance + w.b from w where p.id = w.user_id and w.b > 0 returning p.id, w.b)
      insert into bonus_awards (user_id, amount, reason) select id, b, 'contrarian bonus' from paid;
    end if;
  end if;

  update markets set status = 'resolved', outcome = p_outcome, is_motw = false, resolved_at = now() where id = p_market;
  perform public._survivor_on_resolve(p_market, p_outcome);

  select count(*) into v_right from positions where market_id = p_market and side = p_outcome;
  perform public._feed('market', null, case when p_outcome = 'void' then 'The market "' || m.question || '" was voided. Everyone was refunded.'
      else 'RESOLVED: "' || m.question || '" is ' || upper(p_outcome) || '. ' || v_right || ' player' || case when v_right = 1 then '' else 's' end || ' called it right.' end,
      true, jsonb_build_object('market', p_market, 'outcome', p_outcome));
end $function$;

create or replace function public.trade(p_market bigint, p_side text, p_tokens numeric, p_action text)
returns void language plpgsql security definer set search_path to 'public' as $function$
declare
  v_uid uuid := auth.uid();
  v_m public.markets%rowtype;
  v_bal numeric; v_last timestamptz; v_yes numeric; v_no numeric; v_side_money numeric; v_p numeric; v_shares numeric;
  v_pos_shares numeric; v_inv numeric; v_base numeric; v_pay numeric; v_tm bigint; v_ffa boolean;
begin
  if v_uid is null then raise exception 'Please log in.'; end if;
  if p_side not in ('yes','no') then raise exception 'Side must be yes or no.'; end if;
  if p_action not in ('buy','sell') then raise exception 'Action must be buy or sell.'; end if;
  if now() >= public.season_end() then raise exception 'The season has ended. Trading is closed.'; end if;

  select * into v_m from public.markets where id = p_market for update;
  if not found then raise exception 'Market not found.'; end if;
  if v_m.status <> 'open' then raise exception 'This market is not open.'; end if;
  if v_m.closes_at is not null and v_m.closes_at <= now() then raise exception 'Trading is closed on this market.'; end if;

  select balance into v_bal from public.profiles where id = v_uid for update;
  if not found then raise exception 'Profile not found.'; end if;

  v_tm := public._t_live_match(v_uid);
  v_ffa := public._ffa_active();

  if v_tm is null and not v_ffa and coalesce(v_m.cooldown_seconds, 0) > 0 then
    select last_trade_at into v_last from public.cooldowns where market_id = p_market and user_id = v_uid;
    if v_last is not null and v_last + v_m.cooldown_seconds * interval '1 second' > clock_timestamp() then
      raise exception 'You are on cooldown for this market.';
    end if;
  end if;

  v_yes := v_m.money_yes; v_no := v_m.money_no;
  if not exists (select 1 from public.trade_log where market_id = p_market) then
    insert into public.trade_log (market_id, kind, price_yes) values (p_market, 'open', v_yes / (v_yes + v_no));
  end if;

  if p_action = 'buy' then
    if p_tokens is null or p_tokens < 10 then raise exception 'Minimum bet is 10 tokens.'; end if;
    if p_tokens > v_bal then raise exception 'You do not have enough tokens.'; end if;
    if public._team_blocks(v_uid, p_market) then raise exception 'Your team already holds a position in this market.'; end if;
    if not v_ffa and exists (select 1 from public.positions where market_id = p_market and user_id = v_uid and shares > 0) then
      raise exception 'You already have a position in this market. Cash out first.';
    end if;
    if p_side = 'yes' then v_yes := v_yes + p_tokens; v_p := v_yes / (v_yes + v_no);
    else v_no := v_no + p_tokens; v_p := v_no / (v_yes + v_no); end if;
    v_shares := p_tokens / v_p; v_pay := p_tokens;
    update public.profiles set balance = balance - p_tokens where id = v_uid;
    update public.positions set shares = shares + v_shares, invested = invested + p_tokens where market_id = p_market and user_id = v_uid and side = p_side;
    if not found then insert into public.positions (user_id, market_id, side, shares, invested) values (v_uid, p_market, p_side, v_shares, p_tokens); end if;
  else
    if public._h2h_locked(v_uid, p_market) then raise exception 'This position is locked in a Head-to-Head until the market resolves.'; end if;
    select shares, invested into v_pos_shares, v_inv from public.positions where market_id = p_market and user_id = v_uid and side = p_side for update;
    if not found or v_pos_shares <= 0 then raise exception 'You have no position to cash out.'; end if;
    v_side_money := case when p_side = 'yes' then v_yes else v_no end;
    v_p := v_side_money / (v_yes + v_no);
    v_base := v_pos_shares * v_p;
    if v_m.is_motw and v_base > v_inv then v_pay := v_inv + 2 * (v_base - v_inv); else v_pay := v_base; end if;
    update public.profiles set balance = balance + v_pay where id = v_uid;
    if p_side = 'yes' then v_yes := greatest(1, v_yes - v_base); else v_no := greatest(1, v_no - v_base); end if;
    delete from public.positions where market_id = p_market and user_id = v_uid and side = p_side;
  end if;

  update public.markets set money_yes = v_yes, money_no = v_no where id = p_market;
  insert into public.trade_log (market_id, user_id, kind, side, tokens, price_yes) values (p_market, v_uid, p_action, p_side, v_pay, v_yes / (v_yes + v_no));

  if p_action = 'buy' and v_pay >= 250 and coalesce((select show_activity from public.profiles where id = v_uid), false) then
    perform public._feed('trade', v_uid, 'placed a big ' || upper(p_side) || ' bet of ' || round(v_pay) || ' tokens on "' || v_m.question || '"', false, jsonb_build_object('market', p_market));
  end if;

  if p_action = 'buy' and v_tm is null and not v_ffa then
    update public.cooldowns set last_trade_at = now() where market_id = p_market and user_id = v_uid;
    if not found then insert into public.cooldowns (market_id, user_id, last_trade_at) values (p_market, v_uid, now()); end if;
  end if;
end;
$function$;

-- ---------- season reset ----------
create or replace function public._season_reset_do() returns void
language plpgsql security definer set search_path = public as $$
declare v_num int;
begin
  if not exists (select 1 from public.season_final) then
    insert into public.season_final (place, username, score) select (row_number() over (order by l.score desc))::int, l.username, l.score from public.leaderboard() l;
  end if;
  update public.h2h set status = 'cancelled', note = 'Season reset' where status = 'pending';
  update public.h2h set status = 'void', note = 'Season reset' where status = 'active';
  update public.ex_offers set status = 'cancelled' where status = 'open';
  update public.ex_counters set status = 'rejected' where status = 'pending';
  delete from public.positions x using public.markets m where m.id = x.market_id and m.status = 'open';
  delete from public.team_positions;
  insert into public.team_tx (team_id, kind, amount, note) select t.id, 'reset', t.pool, 'Season reset' from public.teams t;
  update public.teams set pool = 0;
  update public.team_members set contributed = 0;
  insert into public.bonus_awards_archive select b.*, now(), (select number from public.season_state where id = 1) from public.bonus_awards b;
  delete from public.bonus_awards;
  update public.profiles set balance = 1000;
  delete from public.cooldowns; delete from public.team_cooldowns;
  delete from public.nw_snapshots;
  update public.season_state set number = number + 1, reset_at = now(), ends_at = greatest(now(), ends_at) + interval '90 days' where id = 1 returning number into v_num;
  perform public._feed('season', null, 'The season is over! Everyone is back to 1,000 tokens, streaks are reset and open positions were cleared. Season ' || v_num || ' starts now. Open markets carry over.', true, jsonb_build_object('season', v_num));
end $$;

create or replace function public.season_reset() returns void
language plpgsql security definer set search_path = public as $$
begin
  if not pg_try_advisory_xact_lock(884424) then return; end if;
  if now() >= (select ends_at from public.season_state where id = 1) then perform public._season_reset_do(); end if;
end $$;

create or replace function public._daily_job() returns void language plpgsql security definer set search_path = public as $$
begin perform public._snapshot_nw(); perform public.award_weekly_titles(); perform public.check_all_achievements(); end $$;

create or replace function public.site_season() returns json language sql stable security definer set search_path = public as $$
  select json_build_object('number', number, 'ends_at', ends_at) from public.season_state where id = 1 $$;

revoke all on function public._season_reset_do(), public.season_reset(), public._daily_job() from public, anon, authenticated;
revoke all on function public.site_season() from public, anon;
grant execute on function public.site_season() to authenticated;

select cron.unschedule(jobid) from cron.job where jobname in ('survivor_tick','season_reset','daily_job');
select cron.schedule('survivor_tick', '30 seconds', 'select public.survivor_tick()');
select cron.schedule('season_reset', '* * * * *', 'select public.season_reset()');
select cron.schedule('daily_job', '10 8 * * *', 'select public._daily_job()');
;

-- ===== catalog_and_team_invite_helpers =====

create or replace function public.achievements_catalog() returns json language sql stable security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('id', a.id, 'name', a.name, 'descr', a.descr, 'tier', a.tier, 'glyph', a.glyph, 'color', a.color, 'reward', a.reward, 'scope', a.scope) order by a.sort), '[]'::json) from public.achievements a $$;

create or replace function public.tournament_team_invite_respond(p_tournament bigint, p_accept boolean) returns void
language plpgsql security definer set search_path = public as $$
declare v_team bigint; v_inv bigint;
begin
  select id into v_team from public.teams where owner = auth.uid();
  if v_team is null then raise exception 'Only a team owner can answer team invites.'; end if;
  select id into v_inv from public.t_invites where tournament_id = p_tournament and team_id = v_team;
  if v_inv is null then raise exception 'Invite not found.'; end if;
  if p_accept then perform public._t_join_team(p_tournament, v_team); else delete from public.t_invites where id = v_inv; end if;
end $$;

revoke all on function public.achievements_catalog(), public.tournament_team_invite_respond(bigint, boolean) from public, anon;
grant execute on function public.achievements_catalog(), public.tournament_team_invite_respond(bigint, boolean) to authenticated;
;

-- Atelier database setup
-- Paste this whole file into Supabase > SQL Editor > New query, then press Run.
-- It is safe to run more than once.

create extension if not exists pgcrypto;

-- ---------- Tables ----------

create table if not exists public.admins (
  email text primary key
);

create table if not exists public.artworks (
  id          uuid primary key default gen_random_uuid(),
  slug        text unique not null,
  title       text not null,
  category    text not null default 'painting' check (category in ('painting','sculpture','print')),
  medium      text,
  width_cm    int,
  height_cm   int,
  price       int not null check (price >= 0),
  status      text not null default 'available' check (status in ('available','sold')),
  story       text,
  image_url   text,
  bg_color    text default '#cccccc',
  sort_order  int not null default 0,
  published   boolean not null default true,
  created_at  timestamptz not null default now()
);

create table if not exists public.orders (
  id                  uuid primary key default gen_random_uuid(),
  code                text unique not null default ('ORD-' || upper(substr(md5(random()::text), 1, 6))),
  customer_name       text not null,
  email               text,
  phone               text,
  address             text,
  items               jsonb not null default '[]'::jsonb,
  amount              int not null,
  status              text not null default 'pending'
                      check (status in ('pending','paid','packed','shipped','delivered','cancelled')),
  razorpay_order_id   text,
  razorpay_payment_id text,
  created_at          timestamptz not null default now()
);

create table if not exists public.commissions (
  id              uuid primary key default gen_random_uuid(),
  code            text unique not null default ('ATL-' || upper(substr(md5(random()::text), 1, 5))),
  type            text not null,
  style_slug      text,
  size            text,
  idea            text,
  budget          int,
  needed_by       date,
  est_low         int,
  est_high        int,
  name            text not null,
  email           text,
  phone           text,
  reference_paths text[] not null default '{}',
  stage           int not null default 0 check (stage between 0 and 5),
  artist_note     text,
  created_at      timestamptz not null default now()
);

create table if not exists public.messages (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  email      text not null,
  message    text not null check (char_length(message) <= 5000),
  read       boolean not null default false,
  created_at timestamptz not null default now()
);

-- ---------- Who is an admin ----------

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')));
$$;

-- ---------- Security rules (Row Level Security) ----------

alter table public.admins      enable row level security;
alter table public.artworks    enable row level security;
alter table public.orders      enable row level security;
alter table public.commissions enable row level security;
alter table public.messages    enable row level security;

drop policy if exists "admins read self"      on public.admins;
drop policy if exists "public reads artworks" on public.artworks;
drop policy if exists "admin manages artworks" on public.artworks;
drop policy if exists "admin manages orders"  on public.orders;
drop policy if exists "admin manages commissions" on public.commissions;
drop policy if exists "anyone sends message"  on public.messages;
drop policy if exists "admin manages messages" on public.messages;

create policy "admins read self" on public.admins
  for select to authenticated using (lower(email) = lower(auth.jwt() ->> 'email'));

create policy "public reads artworks" on public.artworks
  for select using (published or public.is_admin());
create policy "admin manages artworks" on public.artworks
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

create policy "admin manages orders" on public.orders
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

create policy "admin manages commissions" on public.commissions
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

create policy "anyone sends message" on public.messages
  for insert to anon, authenticated with check (true);
create policy "admin manages messages" on public.messages
  for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- ---------- Functions the website calls ----------

-- Saves a commission request and returns its tracking code.
create or replace function public.submit_commission(
  p_type text, p_style text, p_size text, p_idea text, p_budget int, p_needed_by date,
  p_est_low int, p_est_high int, p_name text, p_email text, p_phone text, p_refs text[]
) returns text
language plpgsql security definer set search_path = public as $$
declare v_code text;
begin
  if coalesce(trim(p_name), '') = '' then raise exception 'Name is required'; end if;
  insert into public.commissions (type, style_slug, size, idea, budget, needed_by, est_low, est_high, name, email, phone, reference_paths)
  values (left(p_type, 40), left(p_style, 80), left(p_size, 10), left(p_idea, 4000), p_budget, p_needed_by,
          p_est_low, p_est_high, left(p_name, 120), left(p_email, 200), left(p_phone, 20), coalesce(p_refs, '{}'))
  returning code into v_code;
  return v_code;
end;
$$;

revoke all on function public.submit_commission(text, text, text, text, int, date, int, int, text, text, text, text[]) from public;
grant execute on function public.submit_commission(text, text, text, text, int, date, int, int, text, text, text, text[]) to anon, authenticated;
grant execute on function public.is_admin() to anon, authenticated;

-- ---------- Image storage ----------

insert into storage.buckets (id, name, public) values ('artworks', 'artworks', true)
  on conflict (id) do nothing;
insert into storage.buckets (id, name, public) values ('references', 'references', false)
  on conflict (id) do nothing;

drop policy if exists "public reads artwork images" on storage.objects;
drop policy if exists "admin uploads artwork images" on storage.objects;
drop policy if exists "admin updates artwork images" on storage.objects;
drop policy if exists "admin deletes artwork images" on storage.objects;
drop policy if exists "anyone uploads references" on storage.objects;
drop policy if exists "admin reads references" on storage.objects;

create policy "public reads artwork images" on storage.objects
  for select using (bucket_id = 'artworks');
create policy "admin uploads artwork images" on storage.objects
  for insert to authenticated with check (bucket_id = 'artworks' and public.is_admin());
create policy "admin updates artwork images" on storage.objects
  for update to authenticated using (bucket_id = 'artworks' and public.is_admin());
create policy "admin deletes artwork images" on storage.objects
  for delete to authenticated using (bucket_id = 'artworks' and public.is_admin());

create policy "anyone uploads references" on storage.objects
  for insert to anon, authenticated with check (bucket_id = 'references' and (storage.foldername(name))[1] = 'refs');
create policy "admin reads references" on storage.objects
  for select to authenticated using (bucket_id = 'references' and public.is_admin());

-- ---------- Starting artworks ----------
-- Images point at the /images folder of your website. Replace them from the admin page any time.

insert into public.artworks (slug, title, category, medium, width_cm, height_cm, price, status, story, image_url, bg_color, sort_order) values
('red-sky','Red sky','painting','Oil on canvas',60,35,68000,'available','The last minutes of a pre-monsoon sunset, the whole sky burning red and orange above a dark line of coconut palms.','/images/red-sky.jpg','#7A1E22',1),
('meadow','Meadow','painting','Oil on canvas',40,50,18000,'available','Wildflowers at sunset, the last warm light settling over the hills.','/images/meadow.jpg','#C9B26A',2),
('peacock-courtyard','Peacock courtyard','painting','Oil on canvas',75,55,38000,'available','A peacock in full display beneath a carved archway, the old walls glowing in late afternoon light.','/images/peacock-courtyard.jpg','#7A4A2A',3),
('ganesha','Ganesha','sculpture','Hand-carved white marble',60,75,85000,'available','A serene Ganesha carved in white marble, made to bring calm and a quiet blessing to a living space.','/images/ganesha.jpg','#D9D3CA',4),
('sunlit-path','Sunlit path','painting','Oil on canvas',60,63,26000,'available','Morning sun breaking through the trees onto a forest path lined with wildflowers.','/images/sunlit-path.jpg','#C98A2A',5),
('quiet-room','Quiet room','painting','Oil on linen',80,97,56000,'available','A slow monsoon afternoon of reading in a room of books, soft grey light pouring through the tall window.','/images/quiet-room.jpg','#6A5A3A',6),
('great-wave','The Great Wave','print','Giclée print of Hokusai''s 1831 woodblock',42,30,4500,'available','A museum-quality print of Katsushika Hokusai''s famous woodblock, one of the most loved images in art history.','/images/great-wave.jpg','#2E4A7A',7),
('rooted','Rooted','sculpture','Charred teak wall sculpture',150,180,145000,'available','An upturned tree root, charred and polished, mounted to grow across the wall like a living drawing.','/images/rooted.jpg','#9A938A',8),
('monsoon','Monsoon evening','painting','Acrylic on canvas',50,60,29000,'available','Rain on a tree-lined street at dusk, the lamps just switching on and their light stretching across the wet road.','/images/monsoon-evening.jpg','#3E6E7A',9),
('coral-reef','Coral reef','painting','Acrylic impasto on canvas',50,70,32000,'available','Thick, textured paint builds a reef alive with coral, fish and light filtering down from the surface.','/images/coral-reef.jpg','#1D5FA8',10)
on conflict (slug) do nothing;

-- ---------- Make yourself the admin ----------
-- Change the email below to the one you will log in with, then run this line again:
-- insert into public.admins (email) values ('you@example.com') on conflict do nothing;

-- =====================================================================
-- Stock, stock log, order history and reviews
-- =====================================================================

alter table public.artworks add column if not exists stock int not null default 25;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'artworks_stock_nonneg') then
    alter table public.artworks add constraint artworks_stock_nonneg check (stock >= 0);
  end if;
end $$;
alter table public.orders add column if not exists status_history jsonb not null default '[]'::jsonb;
alter table public.orders add column if not exists shipping int not null default 0;

-- Every change to stock is written here, by the database functions below, never by the browser.
create table if not exists public.stock_movements (
  id          bigserial primary key,
  artwork_id  uuid not null references public.artworks(id) on delete cascade,
  change      int not null,
  stock_after int not null,
  reason      text not null check (reason in ('init','sale','restock','adjust','cancel','damaged','returned')),
  reference   text,
  note        text,
  created_by  text not null default 'system',
  created_at  timestamptz not null default now()
);
create index if not exists stock_movements_artwork_idx on public.stock_movements (artwork_id, created_at desc);

create table if not exists public.reviews (
  id         uuid primary key default gen_random_uuid(),
  artwork_id uuid not null references public.artworks(id) on delete cascade,
  order_id   uuid not null references public.orders(id) on delete cascade,
  name       text not null,
  rating     int not null check (rating between 1 and 5),
  body       text not null check (char_length(body) between 10 and 600),
  hidden     boolean not null default false,
  created_at timestamptz not null default now(),
  unique (artwork_id, order_id)
);

alter table public.stock_movements enable row level security;
alter table public.reviews enable row level security;
drop policy if exists "admin reads stock log" on public.stock_movements;
drop policy if exists "public reads visible reviews" on public.reviews;
drop policy if exists "admin manages reviews" on public.reviews;
create policy "admin reads stock log" on public.stock_movements
  for select to authenticated using (public.is_admin());
create policy "public reads visible reviews" on public.reviews
  for select using (not hidden or public.is_admin());
create policy "admin manages reviews" on public.reviews
  for update to authenticated using (public.is_admin()) with check (public.is_admin());

-- Opening stock is logged once for each artwork that has no history yet.
insert into public.stock_movements (artwork_id, change, stock_after, reason, note)
select a.id, a.stock, a.stock, 'init', 'Opening stock'
  from public.artworks a
 where not exists (select 1 from public.stock_movements m where m.artwork_id = a.id);

-- Creates an order and takes the stock in one step. Rows are locked, so two buyers
-- can never both get the last piece. Prices come from the database, not the browser.
drop function if exists public.create_order(text[], text, text, text, text);
create or replace function public.create_order(
  p_items jsonb, p_name text, p_email text, p_phone text, p_address text
) returns json
language plpgsql security definer set search_path = public as $$
declare
  it jsonb; v_art public.artworks%rowtype; v_qty int;
  v_lines jsonb := '[]'::jsonb; v_sub int := 0; v_ship int; v_total int;
  v_code text; v_id uuid;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Your cart is empty';
  end if;
  if jsonb_array_length(p_items) > 50 then raise exception 'Too many lines in one order'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Name is required'; end if;

  v_code := 'ORD-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));

  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := coalesce((it ->> 'qty')::int, 0);
    if v_qty < 1 or v_qty > 10 then raise exception 'You can order 1 to 10 of each piece'; end if;
    select * into v_art from public.artworks where slug = it ->> 'slug' and published for update;
    if not found then raise exception 'An item in your cart is no longer for sale'; end if;
    if v_art.stock < v_qty then
      raise exception '% has limited stock right now. Please lower the quantity and try again.', v_art.title;
    end if;
    update public.artworks set stock = stock - v_qty,
           status = case when stock - v_qty = 0 then 'sold' else 'available' end
     where id = v_art.id;
    insert into public.stock_movements (artwork_id, change, stock_after, reason, reference, note, created_by)
    values (v_art.id, -v_qty, v_art.stock - v_qty, 'sale', v_code, v_qty || ' sold', 'shop');
    v_lines := v_lines || jsonb_build_object('slug', v_art.slug, 'title', v_art.title, 'qty', v_qty, 'price', v_art.price);
    v_sub := v_sub + v_art.price * v_qty;
  end loop;

  v_ship := case when v_sub >= 20000 then 0 else 500 end;
  v_total := v_sub + v_ship;
  insert into public.orders (code, customer_name, email, phone, address, items, amount, shipping, status_history)
  values (v_code, left(p_name, 120), left(p_email, 200), left(p_phone, 20), left(p_address, 500), v_lines, v_total, v_ship,
          jsonb_build_array(jsonb_build_object('s', 'placed', 't', now())))
  returning id into v_id;
  return json_build_object('code', v_code, 'amount', v_total);
end;
$$;

-- Admin: restock, remove or correct stock. Every call is logged.
create or replace function public.adjust_stock(p_slug text, p_change int, p_reason text, p_note text default null)
returns int
language plpgsql security definer set search_path = public as $$
declare v_art public.artworks%rowtype; v_after int;
begin
  if not public.is_owner() then raise exception 'Only the owner can do this'; end if;
  if p_reason not in ('restock','adjust','damaged','returned') then raise exception 'Unknown reason'; end if;
  if p_change = 0 then raise exception 'Nothing to change'; end if;
  select * into v_art from public.artworks where slug = p_slug for update;
  if not found then raise exception 'Artwork not found'; end if;
  v_after := v_art.stock + p_change;
  if v_after < 0 then raise exception 'Only % in stock', v_art.stock; end if;
  update public.artworks set stock = v_after, status = case when v_after = 0 then 'sold' else 'available' end where id = v_art.id;
  insert into public.stock_movements (artwork_id, change, stock_after, reason, note, created_by)
  values (v_art.id, p_change, v_after, p_reason, left(p_note, 300), coalesce(auth.jwt() ->> 'email', 'admin'));
  return v_after;
end;
$$;

-- Admin: move an order along. Cancelling puts every item back into stock, once.
create or replace function public.set_order_status(p_code text, p_status text)
returns text
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype; it jsonb; v_art public.artworks%rowtype;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if p_status not in ('pending','paid','packed','shipped','delivered','cancelled') then raise exception 'Unknown status'; end if;
  select * into o from public.orders where code = p_code for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status = 'cancelled' then raise exception 'This order is already cancelled'; end if;
  if p_status = o.status then return o.status; end if;
  if p_status = 'cancelled' then
    for it in select * from jsonb_array_elements(o.items) loop
      select * into v_art from public.artworks where slug = it ->> 'slug' for update;
      if found then
        update public.artworks set stock = stock + (it ->> 'qty')::int, status = 'available' where id = v_art.id;
        insert into public.stock_movements (artwork_id, change, stock_after, reason, reference, note, created_by)
        values (v_art.id, (it ->> 'qty')::int, v_art.stock + (it ->> 'qty')::int, 'cancel', o.code, 'Returned to stock',
                coalesce(auth.jwt() ->> 'email', 'admin'));
      end if;
    end loop;
  end if;
  update public.orders set status = p_status,
         status_history = status_history || jsonb_build_array(jsonb_build_object('s', p_status, 't', now()))
   where id = o.id;
  return p_status;
end;
$$;

-- Customers review what they bought, only after delivery, once per piece per order.
create or replace function public.submit_review(p_code text, p_email text, p_slug text, p_rating int, p_body text)
returns uuid
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype; v_art uuid; v_id uuid;
begin
  select * into o from public.orders where upper(code) = upper(trim(p_code));
  if not found or lower(coalesce(o.email, '')) <> lower(trim(coalesce(p_email, ''))) then
    raise exception 'We could not match that order and email';
  end if;
  if o.status <> 'delivered' then raise exception 'You can review once your order is delivered'; end if;
  if not exists (select 1 from jsonb_array_elements(o.items) i where i ->> 'slug' = p_slug) then
    raise exception 'That piece is not in this order';
  end if;
  select id into v_art from public.artworks where slug = p_slug;
  insert into public.reviews (artwork_id, order_id, name, rating, body)
  values (v_art, o.id, split_part(o.customer_name, ' ', 1), p_rating, trim(p_body))
  returning id into v_id;
  return v_id;
exception when unique_violation then
  raise exception 'You have already reviewed this piece';
end;
$$;

-- Customers look up an order or commission by its code. Only safe fields are shown.
create or replace function public.track(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  select json_build_object('kind', 'commission', 'code', code, 'type', type, 'size', size,
         'style_slug', style_slug, 'est_low', est_low, 'est_high', est_high,
         'first_name', split_part(name, ' ', 1), 'stage', stage, 'artist_note', artist_note)
    into r from public.commissions where upper(code) = upper(trim(p_code));
  if r is not null then return r; end if;
  select json_build_object('kind', 'order', 'code', code, 'status', status, 'amount', amount, 'shipping', shipping,
         'first_name', split_part(customer_name, ' ', 1), 'created_at', created_at, 'history', status_history,
         'lines', items,
         'items', (select coalesce(json_agg(i ->> 'title'), '[]'::json) from jsonb_array_elements(items) i))
    into r from public.orders where upper(code) = upper(trim(p_code));
  return r;
end;
$$;

revoke all on function public.create_order(jsonb, text, text, text, text) from public;
revoke all on function public.adjust_stock(text, int, text, text) from public;
revoke all on function public.set_order_status(text, text) from public;
revoke all on function public.submit_review(text, text, text, int, text) from public;
revoke all on function public.track(text) from public;
grant execute on function public.create_order(jsonb, text, text, text, text) to anon, authenticated;
grant execute on function public.adjust_stock(text, int, text, text) to authenticated;
grant execute on function public.set_order_status(text, text) to authenticated;
grant execute on function public.submit_review(text, text, text, int, text) to anon, authenticated;
grant execute on function public.track(text) to anon, authenticated;

-- =====================================================================
-- Returns and refunds
-- =====================================================================
-- An order can be refunded in parts (some pieces, some units, or a goodwill amount)
-- or in full. Each refund is a row here. Returned pieces either go back into stock,
-- are written off as damaged, or stay with the customer (refund only).

do $$ declare c text; begin
  select conname into c from pg_constraint where conrelid = 'public.orders'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%status%';
  if c is not null then execute 'alter table public.orders drop constraint ' || quote_ident(c); end if;
  alter table public.orders add constraint orders_status_check
    check (status in ('pending','paid','packed','shipped','delivered','cancelled','refunded'));
  select conname into c from pg_constraint where conrelid = 'public.stock_movements'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%reason%';
  if c is not null then execute 'alter table public.stock_movements drop constraint ' || quote_ident(c); end if;
  alter table public.stock_movements add constraint stock_movements_reason_check
    check (reason in ('init','sale','restock','adjust','cancel','damaged','returned','writeoff'));
end $$;

create table if not exists public.refunds (
  id          uuid primary key default gen_random_uuid(),
  code        text unique not null default ('RF-' || upper(substr(md5(random()::text), 1, 6))),
  order_id    uuid not null references public.orders(id) on delete cascade,
  order_code  text not null,
  lines       jsonb not null default '[]'::jsonb,
  amount      int not null check (amount > 0),
  reason      text not null,
  condition   text not null check (condition in ('restock','writeoff','none')),
  note        text,
  created_by  text not null default 'admin',
  created_at  timestamptz not null default now()
);
create index if not exists refunds_order_idx on public.refunds (order_id);
alter table public.refunds enable row level security;
drop policy if exists "admin reads refunds" on public.refunds;
create policy "admin reads refunds" on public.refunds for select to authenticated using (public.is_admin());

-- Issues a refund. Locks the order and the pieces, checks nothing is refunded twice,
-- puts resellable items back into stock and logs every change.
create or replace function public.refund_order(
  p_code text, p_lines jsonb, p_amount int, p_reason text, p_condition text, p_note text default null
) returns text
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype; it jsonb; ln jsonb; v_art public.artworks%rowtype;
        v_q int; v_bought int; v_done int; v_paid int; v_lines jsonb := '[]'::jsonb; v_code text;
        v_who text := coalesce(auth.jwt() ->> 'email', 'admin'); v_all boolean := true;
begin
  if not public.is_owner() then raise exception 'Only the owner can do this'; end if;
  if p_condition not in ('restock','writeoff','none') then raise exception 'Choose what happens to the items'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'Choose a reason'; end if;
  select * into o from public.orders where code = p_code for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status in ('pending','cancelled') then raise exception 'Only paid orders can be refunded'; end if;
  select coalesce(sum(amount), 0) into v_paid from public.refunds where order_id = o.id;
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  if p_amount > o.amount - v_paid then raise exception 'You can refund at most % on this order', o.amount - v_paid; end if;

  for it in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_q := coalesce((it ->> 'qty')::int, 0);
    continue when v_q = 0;
    select l into ln from jsonb_array_elements(o.items) l where l ->> 'slug' = it ->> 'slug';
    if ln is null then raise exception 'That piece is not in this order'; end if;
    v_bought := (ln ->> 'qty')::int;
    select coalesce(sum((x ->> 'qty')::int), 0) into v_done
      from public.refunds r, jsonb_array_elements(r.lines) x where r.order_id = o.id and x ->> 'slug' = it ->> 'slug';
    if v_q < 0 or v_q > v_bought - v_done then
      raise exception 'Only % of % can still be refunded', v_bought - v_done, ln ->> 'title';
    end if;
    select * into v_art from public.artworks where slug = it ->> 'slug' for update;
    if p_condition = 'restock' and found then
      update public.artworks set stock = stock + v_q, status = 'available' where id = v_art.id;
      insert into public.stock_movements (artwork_id, change, stock_after, reason, reference, note, created_by)
      values (v_art.id, v_q, v_art.stock + v_q, 'returned', o.code, 'Customer return · ' || p_reason, v_who);
    elsif p_condition = 'writeoff' and found then
      insert into public.stock_movements (artwork_id, change, stock_after, reason, reference, note, created_by)
      values (v_art.id, 0, v_art.stock, 'writeoff', o.code, v_q || ' returned damaged, written off · ' || p_reason, v_who);
    end if;
    v_lines := v_lines || jsonb_build_object('slug', ln ->> 'slug', 'title', ln ->> 'title', 'qty', v_q, 'price', (ln ->> 'price')::int);
  end loop;

  insert into public.refunds (order_id, order_code, lines, amount, reason, condition, note, created_by)
  values (o.id, o.code, v_lines, p_amount, left(p_reason, 80), p_condition, left(p_note, 300), v_who)
  returning code into v_code;

  for ln in select * from jsonb_array_elements(o.items) loop
    select coalesce(sum((x ->> 'qty')::int), 0) into v_done
      from public.refunds r, jsonb_array_elements(r.lines) x where r.order_id = o.id and x ->> 'slug' = ln ->> 'slug';
    if v_done < (ln ->> 'qty')::int then v_all := false; end if;
  end loop;
  if v_all then
    update public.orders set status = 'refunded',
           status_history = status_history || jsonb_build_array(jsonb_build_object('s', 'refunded', 't', now()))
     where id = o.id;
  end if;
  return v_code;
end;
$$;

-- Cancelling now restocks only what was not already refunded, and refunds what is left.
create or replace function public.set_order_status(p_code text, p_status text)
returns text
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype; it jsonb; v_art public.artworks%rowtype; v_done int; v_left int;
        v_paid int; v_lines jsonb := '[]'::jsonb; v_who text := coalesce(auth.jwt() ->> 'email', 'admin');
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if p_status not in ('pending','paid','packed','shipped','delivered','cancelled') then raise exception 'Unknown status'; end if;
  select * into o from public.orders where code = p_code for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status = 'cancelled' then raise exception 'This order is already cancelled'; end if;
  if o.status = 'refunded' then raise exception 'This order is fully refunded'; end if;
  if p_status = o.status then return o.status; end if;
  if p_status = 'cancelled' then
    for it in select * from jsonb_array_elements(o.items) loop
      select coalesce(sum((x ->> 'qty')::int), 0) into v_done
        from public.refunds r, jsonb_array_elements(r.lines) x where r.order_id = o.id and x ->> 'slug' = it ->> 'slug';
      v_left := (it ->> 'qty')::int - v_done;
      continue when v_left <= 0;
      select * into v_art from public.artworks where slug = it ->> 'slug' for update;
      if found then
        update public.artworks set stock = stock + v_left, status = 'available' where id = v_art.id;
        insert into public.stock_movements (artwork_id, change, stock_after, reason, reference, note, created_by)
        values (v_art.id, v_left, v_art.stock + v_left, 'cancel', o.code, 'Returned to stock', v_who);
      end if;
      v_lines := v_lines || jsonb_build_object('slug', it ->> 'slug', 'title', it ->> 'title', 'qty', v_left, 'price', (it ->> 'price')::int);
    end loop;
    select coalesce(sum(amount), 0) into v_paid from public.refunds where order_id = o.id;
    if o.status <> 'pending' and o.amount - v_paid > 0 then
      insert into public.refunds (order_id, order_code, lines, amount, reason, condition, note, created_by)
      values (o.id, o.code, v_lines, o.amount - v_paid, 'Order cancelled', 'restock', 'Full refund on cancellation', v_who);
    end if;
  end if;
  update public.orders set status = p_status,
         status_history = status_history || jsonb_build_array(jsonb_build_object('s', p_status, 't', now()))
   where id = o.id;
  return p_status;
end;
$$;

-- Order tracking also shows the customer their refunds.
create or replace function public.track(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  select json_build_object('kind', 'commission', 'code', code, 'type', type, 'size', size,
         'style_slug', style_slug, 'est_low', est_low, 'est_high', est_high,
         'first_name', split_part(name, ' ', 1), 'stage', stage, 'artist_note', artist_note)
    into r from public.commissions where upper(code) = upper(trim(p_code));
  if r is not null then return r; end if;
  select json_build_object('kind', 'order', 'code', o.code, 'status', o.status, 'amount', o.amount, 'shipping', o.shipping,
         'first_name', split_part(o.customer_name, ' ', 1), 'created_at', o.created_at, 'history', o.status_history,
         'lines', o.items,
         'items', (select coalesce(json_agg(i ->> 'title'), '[]'::json) from jsonb_array_elements(o.items) i),
         'refunds', (select coalesce(json_agg(json_build_object('amount', f.amount, 'reason', f.reason, 'created_at', f.created_at) order by f.created_at), '[]'::json)
                       from public.refunds f where f.order_id = o.id))
    into r from public.orders o where upper(o.code) = upper(trim(p_code));
  return r;
end;
$$;

revoke all on function public.refund_order(text, jsonb, int, text, text, text) from public;
grant execute on function public.refund_order(text, jsonb, int, text, text, text) to authenticated;
revoke all on function public.set_order_status(text, text) from public;
grant execute on function public.set_order_status(text, text) to authenticated;
revoke all on function public.track(text) from public;
grant execute on function public.track(text) to anon, authenticated;


-- =====================================================================
-- Admin tools: team roles, shipping, customer returns, discount codes,
-- settings, commission slots and the email outbox
-- =====================================================================

-- ---------- Team roles: owners can do everything, staff run orders ----------
alter table public.admins add column if not exists role text not null default 'owner';
alter table public.admins add column if not exists created_at timestamptz not null default now();
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'admins_role_check') then
    alter table public.admins add constraint admins_role_check check (role in ('owner','staff'));
  end if;
end $$;

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')) and role = 'owner');
$$;
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.admins where lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''));
$$;
drop policy if exists "admins read self" on public.admins;
drop policy if exists "team reads team" on public.admins;
drop policy if exists "owner adds team" on public.admins;
drop policy if exists "owner removes team" on public.admins;
create policy "team reads team" on public.admins for select to authenticated using (public.is_admin());
create policy "owner adds team" on public.admins for insert to authenticated with check (public.is_owner());
create policy "owner removes team" on public.admins for delete to authenticated
  using (public.is_owner() and lower(email) <> lower(coalesce(auth.jwt() ->> 'email', '')));

-- ---------- Settings (business details for invoices, commission slots) ----------
create table if not exists public.settings (
  id             text primary key default 'shop' check (id = 'shop'),
  business       text default 'Atelier · Ravi Menon',
  address        text,
  gstin          text check (gstin is null or gstin = '' or gstin ~ '^[0-9]{2}[A-Z0-9]{13}$'),
  gst_rate       numeric not null default 12 check (gst_rate between 0 and 28),
  state          text default 'Kerala',
  invoice_prefix text default 'INV-',
  comm_slots     int not null default 5 check (comm_slots between 0 and 50),
  updated_at     timestamptz not null default now()
);
insert into public.settings (id) values ('shop') on conflict do nothing;
alter table public.settings enable row level security;
drop policy if exists "team reads settings" on public.settings;
drop policy if exists "owner edits settings" on public.settings;
drop policy if exists "owner inserts settings" on public.settings;
create policy "team reads settings" on public.settings for select to authenticated using (public.is_admin());
create policy "owner edits settings" on public.settings for update to authenticated using (public.is_owner()) with check (public.is_owner());
create policy "owner inserts settings" on public.settings for insert to authenticated with check (public.is_owner());

-- ---------- Commission slots per month and the waiting list ----------
alter table public.commissions add column if not exists waitlist boolean not null default false;
create or replace function public.commission_slots() returns json
language sql stable security definer set search_path = public as $$
  with s as (select comm_slots from public.settings where id = 'shop'),
       u as (select count(*)::int n from public.commissions
              where created_at >= date_trunc('month', now()) and not waitlist)
  select json_build_object('per', coalesce((select comm_slots from s), 5), 'used', (select n from u),
                           'left', greatest(0, coalesce((select comm_slots from s), 5) - (select n from u)));
$$;
create or replace function public.commission_waitlist() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.waitlist := ((public.commission_slots() ->> 'left')::int <= 0);
  return new;
end $$;
drop trigger if exists commission_waitlist on public.commissions;
create trigger commission_waitlist before insert on public.commissions for each row execute function public.commission_waitlist();

-- ---------- Discount codes ----------
create table if not exists public.discount_codes (
  code       text primary key check (code ~ '^[A-Z0-9]{3,20}$'),
  kind       text not null default 'percent' check (kind in ('percent','fixed')),
  value      int not null check (value > 0),
  min_order  int not null default 0 check (min_order >= 0),
  max_uses   int not null default 0 check (max_uses >= 0),
  uses       int not null default 0,
  expires_on date,
  active     boolean not null default true,
  created_at timestamptz not null default now(),
  check (kind <> 'percent' or value <= 90)
);
alter table public.discount_codes enable row level security;
drop policy if exists "owner manages codes" on public.discount_codes;
drop policy if exists "team reads codes" on public.discount_codes;
create policy "team reads codes" on public.discount_codes for select to authenticated using (public.is_admin());
create policy "owner manages codes" on public.discount_codes for all to authenticated using (public.is_owner()) with check (public.is_owner());

-- The shop checks a code before checkout. Only the rule is returned, never the list of codes.
create or replace function public.check_discount(p_code text) returns json
language sql stable security definer set search_path = public as $$
  select json_build_object('code', code, 'kind', kind, 'value', value, 'min_order', min_order,
                           'max_uses', max_uses, 'uses', uses, 'expires_on', expires_on, 'active', active)
    from public.discount_codes where code = upper(trim(p_code));
$$;

alter table public.orders add column if not exists discount_code text;
alter table public.orders add column if not exists discount_amount int not null default 0;
alter table public.orders add column if not exists courier text;
alter table public.orders add column if not exists tracking_no text;
alter table public.orders add column if not exists shipped_at timestamptz;

-- Orders now take an optional discount code, checked and counted on the server.
drop function if exists public.create_order(jsonb, text, text, text, text);
create or replace function public.create_order(
  p_items jsonb, p_name text, p_email text, p_phone text, p_address text, p_discount text default null
) returns json
language plpgsql security definer set search_path = public as $$
declare
  it jsonb; v_art public.artworks%rowtype; v_qty int; v_dc public.discount_codes%rowtype;
  v_lines jsonb := '[]'::jsonb; v_sub int := 0; v_ship int; v_total int; v_disc int := 0;
  v_code text; v_id uuid;
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Your cart is empty';
  end if;
  if jsonb_array_length(p_items) > 50 then raise exception 'Too many lines in one order'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'Name is required'; end if;
  v_code := 'ORD-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
  for it in select * from jsonb_array_elements(p_items) loop
    v_qty := coalesce((it ->> 'qty')::int, 0);
    if v_qty < 1 or v_qty > 10 then raise exception 'You can order 1 to 10 of each piece'; end if;
    select * into v_art from public.artworks where slug = it ->> 'slug' and published for update;
    if not found then raise exception 'An item in your cart is no longer for sale'; end if;
    if v_art.stock < v_qty then
      raise exception '% has limited stock right now. Please lower the quantity and try again.', v_art.title;
    end if;
    update public.artworks set stock = stock - v_qty,
           status = case when stock - v_qty = 0 then 'sold' else 'available' end
     where id = v_art.id;
    insert into public.stock_movements (artwork_id, change, stock_after, reason, reference, note, created_by)
    values (v_art.id, -v_qty, v_art.stock - v_qty, 'sale', v_code, v_qty || ' sold', 'shop');
    v_lines := v_lines || jsonb_build_object('slug', v_art.slug, 'title', v_art.title, 'qty', v_qty, 'price', v_art.price);
    v_sub := v_sub + v_art.price * v_qty;
  end loop;
  if coalesce(trim(p_discount), '') <> '' then
    select * into v_dc from public.discount_codes where code = upper(trim(p_discount)) for update;
    if not found or not v_dc.active then raise exception 'That discount code is not active'; end if;
    if v_dc.expires_on is not null and v_dc.expires_on < current_date then raise exception 'That discount code has expired'; end if;
    if v_dc.max_uses > 0 and v_dc.uses >= v_dc.max_uses then raise exception 'That discount code has been used up'; end if;
    if v_sub < v_dc.min_order then raise exception 'That code needs an order of % or more', v_dc.min_order; end if;
    v_disc := case when v_dc.kind = 'fixed' then least(v_dc.value, v_sub) else floor(v_sub * v_dc.value / 100.0)::int end;
    update public.discount_codes set uses = uses + 1 where code = v_dc.code;
  end if;
  v_ship := case when v_sub >= 20000 then 0 else 500 end;
  v_total := v_sub - v_disc + v_ship;
  insert into public.orders (code, customer_name, email, phone, address, items, amount, shipping, discount_code, discount_amount, status_history)
  values (v_code, left(p_name, 120), left(p_email, 200), left(p_phone, 20), left(p_address, 500), v_lines, v_total, v_ship,
          case when v_disc > 0 then v_dc.code end, v_disc,
          jsonb_build_array(jsonb_build_object('s', 'placed', 't', now())))
  returning id into v_id;
  return json_build_object('code', v_code, 'amount', v_total, 'discount', v_disc);
end;
$$;

-- ---------- Shipping: courier and tracking number ----------
create or replace function public.set_shipping(p_code text, p_courier text, p_tracking text) returns text
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if coalesce(trim(p_courier), '') = '' then raise exception 'Choose the courier'; end if;
  if length(coalesce(trim(p_tracking), '')) < 4 then raise exception 'Enter the tracking number'; end if;
  select * into o from public.orders where code = p_code for update;
  if not found then raise exception 'Order not found'; end if;
  if o.status in ('pending','cancelled','refunded') then raise exception 'This order cannot be shipped'; end if;
  update public.orders set courier = left(trim(p_courier), 40), tracking_no = left(trim(p_tracking), 40), shipped_at = now(),
         status = case when status in ('shipped','delivered') then status else 'shipped' end,
         status_history = case when status in ('shipped','delivered') then status_history
                               else status_history || jsonb_build_array(jsonb_build_object('s', 'shipped', 't', now())) end
   where id = o.id;
  return 'shipped';
end $$;

-- ---------- Return requests from customers ----------
create table if not exists public.return_requests (
  id            uuid primary key default gen_random_uuid(),
  code          text unique not null default ('RT-' || upper(substr(md5(random()::text), 1, 5))),
  order_id      uuid not null references public.orders(id) on delete cascade,
  order_code    text not null,
  name          text,
  email         text,
  lines         jsonb not null,
  reason        text not null,
  note          text,
  status        text not null default 'requested' check (status in ('requested','approved','declined')),
  decision_note text,
  decided_by    text,
  decided_at    timestamptz,
  created_at    timestamptz not null default now()
);
alter table public.return_requests enable row level security;
drop policy if exists "team reads returns" on public.return_requests;
create policy "team reads returns" on public.return_requests for select to authenticated using (public.is_admin());

create or replace function public.request_return(p_code text, p_email text, p_lines jsonb, p_reason text, p_note text)
returns text
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype; it jsonb; ln jsonb; v_q int; v_used int; v_lines jsonb := '[]'::jsonb;
        v_delivered timestamptz; v_code text;
begin
  select * into o from public.orders where upper(code) = upper(trim(p_code)) for update;
  if not found or lower(o.email) <> lower(trim(coalesce(p_email, ''))) then
    raise exception 'That email does not match this order';
  end if;
  if o.status <> 'delivered' then raise exception 'Returns open once the order is delivered'; end if;
  select max((h ->> 't')::timestamptz) into v_delivered from jsonb_array_elements(o.status_history) h where h ->> 's' = 'delivered';
  if v_delivered is null or v_delivered < now() - interval '7 days' then raise exception 'The 7-day return window has closed'; end if;
  if length(coalesce(trim(p_note), '')) < 10 then raise exception 'Tell us a little about what happened'; end if;
  for it in select * from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_q := coalesce((it ->> 'qty')::int, 0);
    continue when v_q = 0;
    select l into ln from jsonb_array_elements(o.items) l where l ->> 'slug' = it ->> 'slug';
    if ln is null then raise exception 'That piece is not in this order'; end if;
    select coalesce(sum((x ->> 'qty')::int), 0) into v_used from (
      select x from public.return_requests r, jsonb_array_elements(r.lines) x where r.order_id = o.id and r.status <> 'declined'
      union all
      select x from public.refunds f, jsonb_array_elements(f.lines) x where f.order_id = o.id) t
      where x ->> 'slug' = it ->> 'slug';
    if v_q < 0 or v_q > (ln ->> 'qty')::int - v_used then raise exception 'You can return at most % of %', (ln ->> 'qty')::int - v_used, ln ->> 'title'; end if;
    v_lines := v_lines || jsonb_build_object('slug', ln ->> 'slug', 'title', ln ->> 'title', 'qty', v_q, 'price', (ln ->> 'price')::int);
  end loop;
  if jsonb_array_length(v_lines) = 0 then raise exception 'Choose at least one piece to return'; end if;
  insert into public.return_requests (order_id, order_code, name, email, lines, reason, note)
  values (o.id, o.code, o.customer_name, o.email, v_lines, left(p_reason, 80), left(p_note, 500))
  returning code into v_code;
  return v_code;
end $$;

create or replace function public.decide_return(p_id uuid, p_decision text, p_note text default null) returns text
language plpgsql security definer set search_path = public as $$
declare r public.return_requests%rowtype;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if p_decision not in ('approved','declined') then raise exception 'Choose approve or decline'; end if;
  select * into r from public.return_requests where id = p_id for update;
  if not found then raise exception 'Return request not found'; end if;
  if r.status <> 'requested' then raise exception 'This request was already %', r.status; end if;
  if p_decision = 'declined' and length(coalesce(trim(p_note), '')) < 5 then raise exception 'Tell the customer why, in a sentence'; end if;
  update public.return_requests set status = p_decision, decision_note = left(p_note, 300),
         decided_by = coalesce(auth.jwt() ->> 'email', 'admin'), decided_at = now() where id = p_id;
  return p_decision;
end $$;

-- ---------- Email outbox: every customer email is written here ----------
-- Sending is not connected. When an email service is added, a small job can send
-- rows where sent_at is null and mark them sent.
create table if not exists public.email_outbox (
  id         uuid primary key default gen_random_uuid(),
  to_email   text not null,
  to_name    text,
  subject    text not null,
  body       text not null,
  reference  text,
  kind       text,
  sent_at    timestamptz,
  created_at timestamptz not null default now()
);
alter table public.email_outbox enable row level security;
drop policy if exists "team reads emails" on public.email_outbox;
create policy "team reads emails" on public.email_outbox for select to authenticated using (public.is_admin());

create or replace function public.queue_email(p_to text, p_name text, p_subject text, p_body text, p_ref text, p_kind text)
returns void language sql security definer set search_path = public as $$
  insert into public.email_outbox (to_email, to_name, subject, body, reference, kind)
  select p_to, p_name, p_subject, p_body, p_ref, p_kind where coalesce(p_to, '') <> '';
$$;
revoke all on function public.queue_email(text, text, text, text, text, text) from public, anon, authenticated;

create or replace function public.email_on_order() returns trigger
language plpgsql security definer set search_path = public as $$
declare hi text := 'Hi ' || coalesce(split_part(new.customer_name, ' ', 1), 'there') || ',' || chr(10) || chr(10);
        sig text := chr(10) || chr(10) || 'Ravi Menon · Atelier';
begin
  if tg_op = 'INSERT' then
    perform public.queue_email(new.email, new.customer_name, 'Order ' || new.code || ' received',
      hi || 'Thank you for your order ' || new.code || '. Total: ₹' || new.amount || '. Track it any time on the Track order page.' || sig, new.code, 'order');
  elsif new.tracking_no is distinct from old.tracking_no and new.tracking_no is not null then
    perform public.queue_email(new.email, new.customer_name, 'Your Atelier order ' || new.code || ' is on its way',
      hi || 'Your order has shipped with ' || new.courier || '.' || chr(10) || 'Tracking number: ' || new.tracking_no || sig, new.code, 'shipped');
  elsif new.status is distinct from old.status and new.status in ('paid','packed','delivered','cancelled') then
    perform public.queue_email(new.email, new.customer_name,
      case new.status when 'paid' then 'Payment received for order ' || new.code
                      when 'packed' then 'Your Atelier order ' || new.code || ' is packed'
                      when 'delivered' then 'Your Atelier order ' || new.code || ' has been delivered'
                      else 'Your Atelier order ' || new.code || ' was cancelled' end,
      hi || case new.status when 'paid' then 'We received your payment. The artist will pack your pieces soon.'
                            when 'packed' then 'Your pieces are packed. You will get the tracking number when the courier collects them.'
                            when 'delivered' then 'Your order was delivered. You can review your pieces, or ask for a return within 7 days, on the Track order page.'
                            else 'Your order has been cancelled. Any payment is refunded to your original payment method.' end || sig,
      new.code, new.status);
  end if;
  return new;
end $$;
drop trigger if exists email_on_order on public.orders;
create trigger email_on_order after insert or update on public.orders for each row execute function public.email_on_order();

create or replace function public.email_on_refund() returns trigger
language plpgsql security definer set search_path = public as $$
declare o public.orders%rowtype;
begin
  select * into o from public.orders where id = new.order_id;
  perform public.queue_email(o.email, o.customer_name, 'Refund of ₹' || new.amount || ' for order ' || o.code,
    'Hi ' || split_part(o.customer_name, ' ', 1) || ',' || chr(10) || chr(10) || 'We have refunded ₹' || new.amount || ' (' || new.reason || '). It usually shows up in 5 to 7 working days.' || chr(10) || 'Refund reference: ' || new.code || chr(10) || chr(10) || 'Ravi Menon · Atelier', o.code, 'refund');
  return new;
end $$;
drop trigger if exists email_on_refund on public.refunds;
create trigger email_on_refund after insert on public.refunds for each row execute function public.email_on_refund();

create or replace function public.email_on_return() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    perform public.queue_email(new.email, new.name, 'We received your return request ' || new.code,
      'Hi ' || split_part(new.name, ' ', 1) || ',' || chr(10) || chr(10) || 'We received your return request for order ' || new.order_code || '. The studio will reply within a day.' || chr(10) || chr(10) || 'Ravi Menon · Atelier', new.order_code, 'return-requested');
  elsif new.status is distinct from old.status then
    perform public.queue_email(new.email, new.name,
      case when new.status = 'approved' then 'Your return for order ' || new.order_code || ' is approved' else 'About your return request for order ' || new.order_code end,
      'Hi ' || split_part(new.name, ' ', 1) || ',' || chr(10) || chr(10) ||
      case when new.status = 'approved' then 'Your return is approved. We will arrange the pickup; the refund is issued when the piece reaches the studio.'
           else 'We cannot accept this return: ' || coalesce(new.decision_note, '') end || chr(10) || chr(10) || 'Ravi Menon · Atelier',
      new.order_code, 'return-' || new.status);
  end if;
  return new;
end $$;
drop trigger if exists email_on_return on public.return_requests;
create trigger email_on_return after insert or update on public.return_requests for each row execute function public.email_on_return();

create or replace function public.email_on_commission() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform public.queue_email(new.email, new.name, 'We received your commission request ' || new.code,
    'Hi ' || split_part(new.name, ' ', 1) || ',' || chr(10) || chr(10) || 'Thank you for your commission request.' ||
    case when new.waitlist then ' This month is fully booked, so it is on the waiting list for next month.' else '' end ||
    ' Ravi will reply within 2 working days.' || chr(10) || 'Request number: ' || new.code || chr(10) || chr(10) || 'Ravi Menon · Atelier', new.code, 'commission');
  return new;
end $$;
drop trigger if exists email_on_commission on public.commissions;
create trigger email_on_commission after insert on public.commissions for each row execute function public.email_on_commission();

-- ---------- Tracking shows shipping and return requests too ----------
create or replace function public.track(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  select json_build_object('kind', 'commission', 'code', code, 'type', type, 'size', size,
         'style_slug', style_slug, 'est_low', est_low, 'est_high', est_high,
         'first_name', split_part(name, ' ', 1), 'stage', stage, 'artist_note', artist_note, 'waitlist', waitlist)
    into r from public.commissions where upper(code) = upper(trim(p_code));
  if r is not null then return r; end if;
  select json_build_object('kind', 'order', 'code', o.code, 'status', o.status, 'amount', o.amount, 'shipping', o.shipping,
         'first_name', split_part(o.customer_name, ' ', 1), 'created_at', o.created_at, 'history', o.status_history,
         'lines', o.items, 'courier', o.courier, 'tracking_no', o.tracking_no,
         'items', (select coalesce(json_agg(i ->> 'title'), '[]'::json) from jsonb_array_elements(o.items) i),
         'refunds', (select coalesce(json_agg(json_build_object('amount', f.amount, 'reason', f.reason, 'created_at', f.created_at) order by f.created_at), '[]'::json)
                       from public.refunds f where f.order_id = o.id),
         'returns', (select coalesce(json_agg(json_build_object('code', q.code, 'lines', q.lines, 'status', q.status, 'decision_note', q.decision_note) order by q.created_at), '[]'::json)
                       from public.return_requests q where q.order_id = o.id))
    into r from public.orders o where upper(o.code) = upper(trim(p_code));
  return r;
end;
$$;

revoke all on function public.create_order(jsonb, text, text, text, text, text) from public;
grant execute on function public.create_order(jsonb, text, text, text, text, text) to anon, authenticated;
grant execute on function public.check_discount(text) to anon, authenticated;
grant execute on function public.commission_slots() to anon, authenticated;
grant execute on function public.request_return(text, text, jsonb, text, text) to anon, authenticated;
grant execute on function public.track(text) to anon, authenticated;
grant execute on function public.my_role() to authenticated;
grant execute on function public.is_owner() to authenticated;
revoke all on function public.set_shipping(text, text, text) from public;
grant execute on function public.set_shipping(text, text, text) to authenticated;
revoke all on function public.decide_return(uuid, text, text) from public;
grant execute on function public.decide_return(uuid, text, text) to authenticated;

-- =====================================================================
-- Commission flow: quote, deposit, sketch approval, photos, balance,
-- shipping and cancellation with clear refund rules
-- =====================================================================
alter table public.commissions add column if not exists status text not null default 'new';
alter table public.commissions add column if not exists quote jsonb;
alter table public.commissions add column if not exists payments jsonb not null default '[]'::jsonb;
alter table public.commissions add column if not exists refunds jsonb not null default '[]'::jsonb;
alter table public.commissions add column if not exists updates jsonb not null default '[]'::jsonb;
alter table public.commissions add column if not exists history jsonb not null default '[]'::jsonb;
alter table public.commissions add column if not exists ship jsonb;
alter table public.commissions add column if not exists decline_reason text;
alter table public.commissions add column if not exists cancel_reason text;
alter table public.commissions add column if not exists revisions_used int not null default 0;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'commissions_status_check') then
    alter table public.commissions add constraint commissions_status_check check (status in
      ('new','quoted','declined','deposit_paid','sketch_sent','changes','sketch_ok','in_progress','final_sent','balance_paid','shipped','delivered','cancelled'));
  end if;
end $$;

-- Photos the artist sends (sketch, progress, final). Paths are random, so links are hard to guess.
insert into storage.buckets (id, name, public) values ('commission-updates', 'commission-updates', true) on conflict (id) do nothing;
drop policy if exists "admin uploads commission photos" on storage.objects;
create policy "admin uploads commission photos" on storage.objects for insert to authenticated
  with check (bucket_id = 'commission-updates' and public.is_admin());

create or replace function public._cm_go(c public.commissions, p_status text) returns jsonb
language sql immutable as $$ select c.history || jsonb_build_array(jsonb_build_object('s', p_status, 't', now())) $$;

create or replace function public.commission_quote(p_code text, p_price int, p_deposit_pct int, p_days int, p_revisions int, p_note text default null)
returns text language plpgsql security definer set search_path = public as $$
declare c public.commissions%rowtype; v_dep int;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into c from public.commissions where code = p_code for update;
  if not found then raise exception 'Commission not found'; end if;
  if c.status <> 'new' then raise exception 'A quote can only be sent for a new request'; end if;
  if coalesce(p_price, 0) < 1000 then raise exception 'Enter the price (at least ₹1,000)'; end if;
  if p_deposit_pct not between 10 and 100 then raise exception 'Deposit must be 10%% to 100%%'; end if;
  if p_days not between 3 and 365 then raise exception 'Enter a timeline of 3 to 365 days'; end if;
  if p_revisions not between 0 and 5 then raise exception 'Included revisions must be 0 to 5'; end if;
  v_dep := round(p_price * p_deposit_pct / 100.0);
  update public.commissions set status = 'quoted', history = public._cm_go(c, 'quoted'),
    quote = jsonb_build_object('price', p_price, 'deposit_pct', p_deposit_pct, 'deposit', v_dep, 'balance', p_price - v_dep,
                               'days', p_days, 'revisions', p_revisions, 'note', left(p_note, 500), 't', now())
   where id = c.id;
  perform public.queue_email(c.email, c.name, 'Ravi has accepted your commission ' || c.code,
    'Hi ' || split_part(c.name, ' ', 1) || ',' || chr(10) || chr(10) || 'Ravi would love to make this for you. Price ₹' || p_price ||
    ', deposit ₹' || v_dep || ', about ' || p_days || ' days. Open Track order with ' || c.code || ' to accept the quote.' || chr(10) || chr(10) || 'Ravi Menon · Atelier', c.code, 'commission-quote');
  return 'quoted';
end $$;

create or replace function public.commission_decline(p_code text, p_reason text) returns text
language plpgsql security definer set search_path = public as $$
declare c public.commissions%rowtype;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into c from public.commissions where code = p_code for update;
  if not found then raise exception 'Commission not found'; end if;
  if c.status not in ('new','quoted') then raise exception 'Only new or quoted requests can be declined'; end if;
  if length(coalesce(trim(p_reason), '')) < 5 then raise exception 'Tell the customer why, in a sentence'; end if;
  update public.commissions set status = 'declined', decline_reason = left(p_reason, 300), history = public._cm_go(c, 'declined') where id = c.id;
  perform public.queue_email(c.email, c.name, 'About your commission request ' || c.code,
    'Hi ' || split_part(c.name, ' ', 1) || ',' || chr(10) || chr(10) || 'Ravi cannot take this one on: ' || p_reason || chr(10) || chr(10) || 'Ravi Menon · Atelier', c.code, 'commission-declined');
  return 'declined';
end $$;

create or replace function public.commission_update(p_code text, p_kind text, p_image text, p_note text default null) returns text
language plpgsql security definer set search_path = public as $$
declare c public.commissions%rowtype; v_status text;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  if coalesce(p_image, '') = '' then raise exception 'Add a photo'; end if;
  select * into c from public.commissions where code = p_code for update;
  if not found then raise exception 'Commission not found'; end if;
  if p_kind = 'sketch' and c.status not in ('deposit_paid','changes') then raise exception 'A sketch can be sent once the deposit is paid'; end if;
  if p_kind in ('progress','final') and c.status not in ('sketch_ok','in_progress') then raise exception 'Photos can be sent once the sketch is approved'; end if;
  if p_kind not in ('sketch','progress','final') then raise exception 'Unknown photo type'; end if;
  v_status := case p_kind when 'sketch' then 'sketch_sent' when 'final' then 'final_sent' else 'in_progress' end;
  update public.commissions set status = v_status, history = public._cm_go(c, v_status),
    updates = updates || jsonb_build_array(jsonb_build_object('id', 'UP-' || upper(substr(md5(random()::text), 1, 5)), 'kind', p_kind, 'img', p_image, 'note', left(p_note, 400), 't', now()))
   where id = c.id;
  perform public.queue_email(c.email, c.name,
    case p_kind when 'sketch' then 'Your sketch is ready to review' when 'final' then 'Your commission is finished' else 'A progress photo of your commission' end,
    'Hi ' || split_part(c.name, ' ', 1) || ',' || chr(10) || chr(10) || 'There is a new photo of ' || c.code || ' on the Track order page.' || chr(10) || chr(10) || 'Ravi Menon · Atelier', c.code, 'commission-' || p_kind);
  return v_status;
end $$;

create or replace function public.commission_ship(p_code text, p_courier text, p_tracking text) returns text
language plpgsql security definer set search_path = public as $$
declare c public.commissions%rowtype;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into c from public.commissions where code = p_code for update;
  if not found then raise exception 'Commission not found'; end if;
  if c.status <> 'balance_paid' then raise exception 'It ships once the balance is paid'; end if;
  if coalesce(trim(p_courier), '') = '' then raise exception 'Choose the courier'; end if;
  if length(coalesce(trim(p_tracking), '')) < 4 then raise exception 'Enter the tracking number'; end if;
  update public.commissions set status = 'shipped', history = public._cm_go(c, 'shipped'),
    ship = jsonb_build_object('courier', left(p_courier, 40), 'tracking', left(p_tracking, 40), 't', now()) where id = c.id;
  perform public.queue_email(c.email, c.name, 'Your commission is on its way', 'Hi ' || split_part(c.name, ' ', 1) || ',' || chr(10) || chr(10) || 'Shipped with ' || p_courier || '. Tracking number: ' || p_tracking || chr(10) || chr(10) || 'Ravi Menon · Atelier', c.code, 'commission-shipped');
  return 'shipped';
end $$;

create or replace function public.commission_deliver(p_code text) returns text
language plpgsql security definer set search_path = public as $$
declare c public.commissions%rowtype;
begin
  if not public.is_admin() then raise exception 'Not allowed'; end if;
  select * into c from public.commissions where code = p_code for update;
  if not found or c.status <> 'shipped' then raise exception 'Only shipped commissions can be marked delivered'; end if;
  update public.commissions set status = 'delivered', history = public._cm_go(c, 'delivered') where id = c.id;
  perform public.queue_email(c.email, c.name, 'Your commission has been delivered', 'Hi ' || split_part(c.name, ' ', 1) || ',' || chr(10) || chr(10) || 'We hope you love it.' || chr(10) || chr(10) || 'Ravi Menon · Atelier', c.code, 'commission-delivered');
  return 'delivered';
end $$;

create or replace function public.commission_cancel(p_code text, p_refund int, p_reason text) returns text
language plpgsql security definer set search_path = public as $$
declare c public.commissions%rowtype; v_left int;
begin
  if not public.is_owner() then raise exception 'Only the owner can cancel a commission'; end if;
  select * into c from public.commissions where code = p_code for update;
  if not found then raise exception 'Commission not found'; end if;
  if c.status in ('declined','cancelled','delivered') then raise exception 'This commission is already closed'; end if;
  if length(coalesce(trim(p_reason), '')) < 5 then raise exception 'Give a reason, in a sentence'; end if;
  select coalesce((select sum((p ->> 'amount')::int) from jsonb_array_elements(c.payments) p), 0)
       - coalesce((select sum((p ->> 'amount')::int) from jsonb_array_elements(c.refunds) p), 0) into v_left;
  if coalesce(p_refund, 0) < 0 or p_refund > v_left then raise exception 'You can refund 0 to %', v_left; end if;
  update public.commissions set status = 'cancelled', cancel_reason = left(p_reason, 300), history = public._cm_go(c, 'cancelled'),
    refunds = case when p_refund > 0 then refunds || jsonb_build_array(jsonb_build_object('id', 'RF-' || upper(substr(md5(random()::text), 1, 6)), 'amount', p_refund, 'reason', p_reason, 't', now(), 'by', coalesce(auth.jwt() ->> 'email', 'admin'))) else refunds end
   where id = c.id;
  perform public.queue_email(c.email, c.name, 'Your commission ' || c.code || ' is cancelled', 'Hi ' || split_part(c.name, ' ', 1) || ',' || chr(10) || chr(10) || p_reason ||
    case when p_refund > 0 then chr(10) || 'We have refunded ₹' || p_refund || '.' else '' end || chr(10) || chr(10) || 'Ravi Menon · Atelier', c.code, 'commission-cancelled');
  return 'cancelled';
end $$;

-- What the customer can do, checked against the email on the request.
-- Payments here are test payments from the concept checkout. With real payments, the deposit and
-- balance should be confirmed by the payment server (like orders), not by this function.
create or replace function public.commission_customer(p_code text, p_email text, p_action text, p_feedback text default null) returns text
language plpgsql security definer set search_path = public as $$
declare c public.commissions%rowtype; v_dep int; v_refund int := 0; v_status text; v_msg text;
begin
  select * into c from public.commissions where upper(code) = upper(trim(p_code)) for update;
  if not found or lower(coalesce(c.email, '')) <> lower(trim(coalesce(p_email, ''))) then raise exception 'That email does not match this request'; end if;
  if p_action = 'pay_deposit' then
    if c.status <> 'quoted' then raise exception 'There is no quote waiting for a deposit'; end if;
    v_status := 'deposit_paid';
    update public.commissions set payments = payments || jsonb_build_array(jsonb_build_object('id', 'CP-' || upper(substr(md5(random()::text), 1, 5)), 'kind', 'deposit', 'amount', (quote ->> 'deposit')::int, 'method', 'Test checkout', 't', now())) where id = c.id;
    v_msg := 'We received your deposit. Your slot is booked.';
  elsif p_action = 'decline_quote' then
    if c.status <> 'quoted' then raise exception 'There is no quote to decline'; end if;
    v_status := 'cancelled'; update public.commissions set cancel_reason = 'You declined the quote.' where id = c.id;
    v_msg := 'Your commission request is closed.';
  elsif p_action = 'approve_sketch' then
    if c.status <> 'sketch_sent' then raise exception 'There is no sketch waiting for approval'; end if;
    v_status := 'sketch_ok';
    update public.commissions set updates = jsonb_set(updates, array[(jsonb_array_length(updates) - 1)::text, 'decision'], '"approved"') where id = c.id;
    v_msg := 'You approved the sketch. Ravi is starting on the painting.';
  elsif p_action = 'request_changes' then
    if c.status <> 'sketch_sent' then raise exception 'There is no sketch waiting for approval'; end if;
    if length(coalesce(trim(p_feedback), '')) < 10 then raise exception 'Describe the changes in a sentence or two'; end if;
    if c.revisions_used >= coalesce((c.quote ->> 'revisions')::int, 0) then raise exception 'You have used the included revisions. Write to the studio about extra changes.'; end if;
    v_status := 'changes';
    update public.commissions set revisions_used = revisions_used + 1,
      updates = jsonb_set(jsonb_set(updates, array[(jsonb_array_length(updates) - 1)::text, 'decision'], '"changes"'), array[(jsonb_array_length(updates) - 1)::text, 'feedback'], to_jsonb(left(p_feedback, 500)))
     where id = c.id;
    v_msg := 'Ravi received your changes and will send an updated sketch.';
  elsif p_action = 'pay_balance' then
    if c.status <> 'final_sent' then raise exception 'There is no balance due yet'; end if;
    v_status := 'balance_paid';
    update public.commissions set payments = payments || jsonb_build_array(jsonb_build_object('id', 'CP-' || upper(substr(md5(random()::text), 1, 5)), 'kind', 'balance', 'amount', (quote ->> 'balance')::int, 'method', 'Test checkout', 't', now())) where id = c.id;
    v_msg := 'We received the balance. Your piece will ship soon.';
  elsif p_action = 'cancel' then
    select coalesce(sum((p ->> 'amount')::int), 0) into v_dep from jsonb_array_elements(c.payments) p where p ->> 'kind' = 'deposit';
    if c.status in ('balance_paid','shipped','delivered','declined','cancelled') then raise exception 'This commission can no longer be cancelled here. Write to the studio.'; end if;
    if c.status in ('deposit_paid','sketch_sent','changes') then v_refund := round(v_dep * 0.9); end if;
    v_status := 'cancelled';
    update public.commissions set cancel_reason = 'You cancelled this commission.',
      refunds = case when v_refund > 0 then refunds || jsonb_build_array(jsonb_build_object('id', 'RF-' || upper(substr(md5(random()::text), 1, 6)), 'amount', v_refund, 'reason', 'Cancelled by the customer', 't', now(), 'by', 'customer')) else refunds end
     where id = c.id;
    v_msg := case when v_refund > 0 then 'Your commission is cancelled. We have refunded ₹' || v_refund || ' (your deposit minus a 10% fee).'
                  when v_dep > 0 then 'Your commission is cancelled. The sketch was approved, so the deposit is not refunded.'
                  else 'Your commission is cancelled.' end;
  else
    raise exception 'Unknown action';
  end if;
  select * into c from public.commissions where id = c.id;
  update public.commissions set status = v_status, history = public._cm_go(c, v_status) where id = c.id;
  perform public.queue_email(c.email, c.name, 'Update on your commission ' || c.code, 'Hi ' || split_part(c.name, ' ', 1) || ',' || chr(10) || chr(10) || v_msg || chr(10) || chr(10) || 'Ravi Menon · Atelier', c.code, 'commission-' || p_action);
  return v_status;
end $$;

-- Tracking a commission shows the quote, payments, photos and status.
create or replace function public.track(p_code text) returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  select json_build_object('kind', 'commission', 'code', code, 'type', type, 'size', size,
         'style_slug', style_slug, 'est_low', est_low, 'est_high', est_high,
         'first_name', split_part(name, ' ', 1), 'stage', stage, 'artist_note', artist_note, 'waitlist', waitlist,
         'status', status, 'quote', quote, 'payments', payments, 'refunds', refunds, 'updates', updates, 'history', history,
         'ship', ship, 'decline_reason', decline_reason, 'cancel_reason', cancel_reason, 'revisions_used', revisions_used)
    into r from public.commissions where upper(code) = upper(trim(p_code));
  if r is not null then return r; end if;
  select json_build_object('kind', 'order', 'code', o.code, 'status', o.status, 'amount', o.amount, 'shipping', o.shipping,
         'first_name', split_part(o.customer_name, ' ', 1), 'created_at', o.created_at, 'history', o.status_history,
         'lines', o.items, 'courier', o.courier, 'tracking_no', o.tracking_no,
         'items', (select coalesce(json_agg(i ->> 'title'), '[]'::json) from jsonb_array_elements(o.items) i),
         'refunds', (select coalesce(json_agg(json_build_object('amount', f.amount, 'reason', f.reason, 'created_at', f.created_at) order by f.created_at), '[]'::json)
                       from public.refunds f where f.order_id = o.id),
         'returns', (select coalesce(json_agg(json_build_object('code', q.code, 'lines', q.lines, 'status', q.status, 'decision_note', q.decision_note) order by q.created_at), '[]'::json)
                       from public.return_requests q where q.order_id = o.id))
    into r from public.orders o where upper(o.code) = upper(trim(p_code));
  return r;
end;
$$;

revoke all on function public.commission_quote(text, int, int, int, int, text) from public;
revoke all on function public.commission_decline(text, text) from public;
revoke all on function public.commission_update(text, text, text, text) from public;
revoke all on function public.commission_ship(text, text, text) from public;
revoke all on function public.commission_deliver(text) from public;
revoke all on function public.commission_cancel(text, int, text) from public;
grant execute on function public.commission_quote(text, int, int, int, int, text) to authenticated;
grant execute on function public.commission_decline(text, text) to authenticated;
grant execute on function public.commission_update(text, text, text, text) to authenticated;
grant execute on function public.commission_ship(text, text, text) to authenticated;
grant execute on function public.commission_deliver(text) to authenticated;
grant execute on function public.commission_cancel(text, int, text) to authenticated;
grant execute on function public.commission_customer(text, text, text, text) to anon, authenticated;
grant execute on function public.track(text) to anon, authenticated;

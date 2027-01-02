-- Mixdeck's shared comments, for a Supabase project.
-- Paste all of it into the SQL Editor and press Run. It can be run again at any time: nothing that was written is lost.
-- How to set up the project: docs/comments-server.md

begin;

-- ---------------------------------------------------------------- Tables

create table if not exists public.profiles (
  id uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  username text not null,
  created_at timestamptz not null default now(),
  -- The same rule as in the app.
  constraint username_rule check (username ~ '^[A-Za-z0-9_.]{2,20}$' and username ~ '[A-Za-z0-9]')
);
-- "Ann" and "ann" are the same name.
create unique index if not exists profiles_username on public.profiles (lower(username));

create table if not exists public.comments (
  id uuid primary key default gen_random_uuid(),
  -- A YouTube video ID, or "soundcloud-" and a number.
  song text not null,
  author uuid not null default auth.uid() references public.profiles (id) on delete cascade,
  parent uuid references public.comments (id) on delete cascade,
  at_seconds double precision not null,
  body text not null,
  created_at timestamptz not null default now(),
  edited_at timestamptz,
  -- Deleted by its author. The row stays, its text doesn't.
  deleted boolean not null default false,
  -- Reported by three people.
  hidden boolean not null default false,
  constraint song_rule check (song ~ '^[A-Za-z0-9_-]{5,40}$'),
  constraint moment_rule check (at_seconds >= 0 and at_seconds < 86400),
  -- The app stops at 500 characters. An emoji can count as several here.
  constraint body_rule check (deleted or (body ~ '\S' and char_length(body) <= 2000))
);
create index if not exists comments_song on public.comments (song, created_at desc);
create index if not exists comments_parent on public.comments (parent);
create index if not exists comments_author on public.comments (author, created_at desc);

create table if not exists public.likes (
  comment uuid not null references public.comments (id) on delete cascade,
  liker uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment, liker)
);
create index if not exists likes_liker on public.likes (liker, created_at desc);

create table if not exists public.reports (
  comment uuid not null references public.comments (id) on delete cascade,
  reporter uuid not null default auth.uid() references auth.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (comment, reporter)
);
create index if not exists reports_reporter on public.reports (reporter, created_at desc);

-- ---------------------------------------------------------------- Who may do what

-- Supabase gives its public roles everything on new tables, so that is taken away first.
revoke all on public.profiles, public.comments, public.likes, public.reports from anon, authenticated;

grant select on public.profiles, public.comments, public.likes, public.reports to authenticated;
grant insert (username), update (username) on public.profiles to authenticated;
grant insert (id, song, parent, at_seconds, body), update (body, deleted) on public.comments to authenticated;
grant insert (comment), delete on public.likes to authenticated;
grant insert (comment) on public.reports to authenticated;

alter table public.profiles enable row level security;
alter table public.comments enable row level security;
alter table public.likes enable row level security;
alter table public.reports enable row level security;

-- Everybody sees and changes only their own rows. Other people's comments are read through song_comments() below.
drop policy if exists "own profile: see" on public.profiles;
drop policy if exists "own profile: make" on public.profiles;
drop policy if exists "own profile: change" on public.profiles;
create policy "own profile: see" on public.profiles for select to authenticated using (id = (select auth.uid()));
create policy "own profile: make" on public.profiles for insert to authenticated with check (id = (select auth.uid()));
create policy "own profile: change" on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

drop policy if exists "own comments: see" on public.comments;
drop policy if exists "own comments: write" on public.comments;
drop policy if exists "own comments: change" on public.comments;
create policy "own comments: see" on public.comments for select to authenticated using (author = (select auth.uid()));
create policy "own comments: write" on public.comments for insert to authenticated with check (author = (select auth.uid()));
create policy "own comments: change" on public.comments for update to authenticated
  using (author = (select auth.uid())) with check (author = (select auth.uid()));

drop policy if exists "own likes: see" on public.likes;
drop policy if exists "own likes: add" on public.likes;
drop policy if exists "own likes: remove" on public.likes;
create policy "own likes: see" on public.likes for select to authenticated using (liker = (select auth.uid()));
create policy "own likes: add" on public.likes for insert to authenticated with check (liker = (select auth.uid()));
create policy "own likes: remove" on public.likes for delete to authenticated using (liker = (select auth.uid()));

drop policy if exists "own reports: see" on public.reports;
drop policy if exists "own reports: add" on public.reports;
create policy "own reports: see" on public.reports for select to authenticated using (reporter = (select auth.uid()));
create policy "own reports: add" on public.reports for insert to authenticated with check (reporter = (select auth.uid()));

-- ---------------------------------------------------------------- Rules

-- At most so many rows a minute for each account. Arguments: how many, and the column with the account.
-- PostgREST turns the code PT429 into the web's own "too many requests", and the app tries again later.
create or replace function public.slow_down() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  who uuid := auth.uid();
  recent integer;
begin
  if who is null then return new; end if;  -- the owner, in the SQL Editor
  perform pg_advisory_xact_lock(hashtextextended(tg_table_name || who::text, 0));
  execute format('select count(*) from %I.%I where %I = $1 and created_at > now() - interval ''1 minute''', tg_table_schema, tg_table_name, tg_argv[1])
    into recent using who;
  if recent >= tg_argv[0]::integer then
    raise sqlstate 'PT429' using message = 'Too fast. Wait a minute.';
  end if;
  return new;
end $$;

drop trigger if exists slow_down on public.comments;
drop trigger if exists slow_down on public.likes;
drop trigger if exists slow_down on public.reports;
create trigger slow_down before insert on public.comments for each row execute function public.slow_down('10', 'author');
create trigger slow_down before insert on public.likes for each row execute function public.slow_down('60', 'liker');
create trigger slow_down before insert on public.reports for each row execute function public.slow_down('10', 'reporter');

-- Replies are one level deep and belong to the same song and moment.
create or replace function public.check_reply() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  above public.comments;
begin
  if new.parent is null then return new; end if;
  select c.* into above from public.comments c where c.id = new.parent;
  if not found or above.deleted or above.hidden or above.parent is not null or above.song <> new.song then
    raise sqlstate 'PT404' using message = 'That comment is gone.';
  end if;
  new.at_seconds := above.at_seconds;
  return new;
end $$;

drop trigger if exists check_reply on public.comments;
create trigger check_reply before insert on public.comments for each row execute function public.check_reply();

-- Deleting takes the text away for good.
create or replace function public.change_comment() returns trigger
language plpgsql set search_path = '' as $$
begin
  if old.deleted or new.deleted then
    new.deleted := true;
    new.body := '';
  elsif new.body is distinct from old.body then
    new.edited_at := now();
  end if;
  return new;
end $$;

drop trigger if exists change_comment on public.comments;
create trigger change_comment before update on public.comments for each row execute function public.change_comment();

-- Three different accounts hide a comment. Its author's own report doesn't count.
create or replace function public.count_reports() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.comments c set hidden = true
  where c.id = new.comment and not c.hidden
    and (select count(*) from public.reports r where r.comment = c.id and r.reporter <> c.author) >= 3;
  return null;
end $$;

drop trigger if exists count_reports on public.reports;
create trigger count_reports after insert on public.reports for each row execute function public.count_reports();

-- ---------------------------------------------------------------- What the app calls

-- Takes or changes the username. A name somebody else has gives the error 23505.
create or replace function public.set_username(p_name text) returns void
language sql security invoker set search_path = '' as $$
  insert into public.profiles (username) values (p_name)
  on conflict (id) do update set username = excluded.username;
$$;

-- A song's comments, with their replies, usernames and likes. Works without an account too.
-- p_skip and p_limit count comments, not replies. Supabase returns at most 1000 rows, so the comments come first.
create or replace function public.song_comments(p_song text, p_sort text default 'new', p_skip integer default 0, p_limit integer default 100)
returns table (
  id uuid, parent uuid, at_seconds double precision, body text, created double precision,
  author uuid, username text, likes bigint, liked boolean, mine boolean
)
language sql stable security definer set search_path = '' as $$
  with seen as (
    select c.* from public.comments c
    where c.song = p_song and not c.deleted
      and (not c.hidden or c.author = (select auth.uid()))
      and not exists (select 1 from public.reports r where r.comment = c.id and r.reporter = (select auth.uid()))
  ), page as (
    select s.id from seen s
    where s.parent is null
    order by case when p_sort = 'time' then s.at_seconds end, s.created_at desc, s.id
    offset greatest(p_skip, 0) limit least(greatest(p_limit, 1), 200)
  )
  select s.id, s.parent, s.at_seconds, s.body, extract(epoch from s.created_at)::double precision,
    s.author, p.username,
    (select count(*) from public.likes l where l.comment = s.id),
    exists (select 1 from public.likes l where l.comment = s.id and l.liker = (select auth.uid())),
    coalesce(s.author = (select auth.uid()), false)
  from seen s
  join public.profiles p on p.id = s.author
  where s.id in (select page.id from page) or s.parent in (select page.id from page)
  order by (s.parent is not null), s.created_at desc;
$$;

revoke all on function public.slow_down(), public.check_reply(), public.change_comment(), public.count_reports(),
  public.set_username(text), public.song_comments(text, text, integer, integer) from public, anon, authenticated;
grant execute on function public.set_username(text) to authenticated;
grant execute on function public.song_comments(text, text, integer, integer) to anon, authenticated;

commit;

-- Lets the web interface notice the new tables at once.
notify pgrst, 'reload schema';

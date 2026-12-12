-- PERTINEO group live streams.
-- Requires LiveKit credentials in the Node server environment:
-- LIVEKIT_URL, LIVEKIT_API_KEY, LIVEKIT_API_SECRET.
-- All reads and writes are restricted to authenticated group members.

create table if not exists public.group_live_streams (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  host_id uuid not null references auth.users(id) on delete cascade,
  title text not null check (char_length(title) between 1 and 80),
  room_name text not null unique check (char_length(room_name) between 8 and 120),
  status text not null default 'live' check (status in ('live','ended')),
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  host_heartbeat_at timestamptz not null default now(),
  unique (id, group_id),
  check ((status = 'live' and ended_at is null) or (status = 'ended' and ended_at is not null))
);

create index if not exists group_live_streams_active_idx
  on public.group_live_streams(group_id, status, host_heartbeat_at desc);

alter table public.group_live_streams enable row level security;
revoke all on public.group_live_streams from anon, authenticated;
grant select on public.group_live_streams to authenticated;
grant insert (group_id, host_id, title, room_name, status, host_heartbeat_at)
  on public.group_live_streams to authenticated;
grant update (status, ended_at, host_heartbeat_at)
  on public.group_live_streams to authenticated;

drop policy if exists "group members read live streams" on public.group_live_streams;
create policy "group members read live streams" on public.group_live_streams
  for select to authenticated using (
    exists (
      select 1 from public.group_memberships m
      where m.group_id = public.group_live_streams.group_id
        and m.user_id = (select auth.uid())
    )
  );

drop policy if exists "members start group live streams" on public.group_live_streams;
create policy "members start group live streams" on public.group_live_streams
  for insert to authenticated with check (
    host_id = (select auth.uid()) and exists (
      select 1 from public.group_memberships m
      where m.group_id = public.group_live_streams.group_id
        and m.user_id = (select auth.uid())
    )
  );

drop policy if exists "hosts update their live streams" on public.group_live_streams;
create policy "hosts update their live streams" on public.group_live_streams
  for update to authenticated
  using (
    host_id = (select auth.uid()) and exists (
      select 1 from public.group_memberships m
      where m.group_id = public.group_live_streams.group_id
        and m.user_id = (select auth.uid())
    )
  )
  with check (
    host_id = (select auth.uid()) and exists (
      select 1 from public.group_memberships m
      where m.group_id = public.group_live_streams.group_id
        and m.user_id = (select auth.uid())
    )
  );

create table if not exists public.group_live_chat (
  id uuid primary key default gen_random_uuid(),
  stream_id uuid not null,
  group_id uuid not null,
  author_id uuid not null references auth.users(id) on delete cascade,
  message_type text not null default 'comment' check (message_type in ('comment','reaction')),
  content text not null check (char_length(content) between 1 and 280),
  created_at timestamptz not null default now(),
  foreign key (stream_id, group_id)
    references public.group_live_streams(id, group_id) on delete cascade,
  check (
    (message_type = 'comment' and char_length(content) <= 280)
    or (message_type = 'reaction' and content in ('❤️','🔥','👏','😂','🎉'))
  )
);

create index if not exists group_live_chat_stream_created_idx
  on public.group_live_chat(stream_id, created_at desc);

alter table public.group_live_chat enable row level security;
revoke all on public.group_live_chat from anon, authenticated;
grant select on public.group_live_chat to authenticated;
grant insert (stream_id, group_id, author_id, message_type, content)
  on public.group_live_chat to authenticated;

drop policy if exists "group members read live chat" on public.group_live_chat;
create policy "group members read live chat" on public.group_live_chat
  for select to authenticated using (
    exists (
      select 1 from public.group_memberships m
      where m.group_id = public.group_live_chat.group_id
        and m.user_id = (select auth.uid())
    )
  );

drop policy if exists "group members write live chat while live" on public.group_live_chat;
create policy "group members write live chat while live" on public.group_live_chat
  for insert to authenticated with check (
    author_id = (select auth.uid())
    and exists (
      select 1 from public.group_memberships m
      where m.group_id = public.group_live_chat.group_id
        and m.user_id = (select auth.uid())
    )
    and exists (
      select 1 from public.group_live_streams s
      where s.id = public.group_live_chat.stream_id
        and s.group_id = public.group_live_chat.group_id
        and s.status = 'live'
    )
  );

create or replace function public.read_group_live_chat(p_stream_id uuid)
returns table (
  id uuid,
  author_id uuid,
  username text,
  message_type text,
  content text,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare v_group_id uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  select s.group_id into v_group_id
  from public.group_live_streams s
  where s.id = p_stream_id;

  if v_group_id is null or not exists (
    select 1 from public.group_memberships m
    where m.group_id = v_group_id and m.user_id = auth.uid()
  ) then
    raise exception 'Group membership required' using errcode = '42501';
  end if;

  return query
    select c.id, c.author_id, coalesce(p.username, 'Miembro'),
      c.message_type, c.content, c.created_at
    from (
      select *
      from public.group_live_chat c
      where c.stream_id = p_stream_id
      order by c.created_at desc
      limit 60
    ) c
    left join public.profiles p on p.user_id = c.author_id
    order by c.created_at asc;
end;
$$;

revoke all on function public.read_group_live_chat(uuid) from public, anon;
grant execute on function public.read_group_live_chat(uuid) to authenticated;


-- Only one live broadcast may exist per group. Stale sessions are closed by
-- the security-definer RPC before a member starts a new broadcast.
create unique index if not exists group_live_streams_one_live_per_group_idx
  on public.group_live_streams(group_id)
  where status = 'live';

create or replace function public.expire_stale_group_live_streams(p_group_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare affected integer;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not exists (
    select 1 from public.group_memberships m
    where m.group_id = p_group_id and m.user_id = auth.uid()
  ) then
    raise exception 'Group membership required' using errcode = '42501';
  end if;
  update public.group_live_streams
    set status = 'ended', ended_at = now()
    where group_id = p_group_id
      and status = 'live'
      and host_heartbeat_at < now() - interval '60 seconds';
  get diagnostics affected = row_count;
  return affected;
end;
$$;
revoke all on function public.expire_stale_group_live_streams(uuid) from public, anon;
grant execute on function public.expire_stale_group_live_streams(uuid) to authenticated;

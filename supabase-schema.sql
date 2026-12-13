-- Apply once in the Supabase SQL editor. Never put a service-role key in the browser.

drop view if exists public.public_profiles;
create table if not exists public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text not null check (char_length(username) between 1 and 40),
  avatar_key text,
  profile_visibility text not null default 'public' check (profile_visibility in ('public', 'members', 'private')),
  app_preferences jsonb not null default '{}'::jsonb check (jsonb_typeof(app_preferences) = 'object')
);
alter table public.profiles add column if not exists avatar_key text;
alter table public.profiles add column if not exists profile_visibility text not null default 'public'
  check (profile_visibility in ('public', 'members', 'private'));
alter table public.profiles add column if not exists app_preferences jsonb not null default '{}'::jsonb
  check (jsonb_typeof(app_preferences) = 'object');
alter table public.profiles drop column if exists avatar_url;
create unique index if not exists profiles_username_ci_unique on public.profiles (lower(username));
alter table public.profiles enable row level security;
revoke all on public.profiles from anon, authenticated;
grant select (user_id, username, avatar_key, profile_visibility, app_preferences) on public.profiles to authenticated;
grant update (username, avatar_key, profile_visibility, app_preferences) on public.profiles to authenticated;
drop policy if exists "profile owner reads own row" on public.profiles;
create policy "profile owner reads own row" on public.profiles
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "profile owner updates own row" on public.profiles;
create policy "profile owner updates own row" on public.profiles
  for update to authenticated using ((select auth.uid()) = user_id)
  with check (
    (select auth.uid()) = user_id and
    (avatar_key is null or (
      avatar_key ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp)$'
      and exists (
        select 1 from storage.objects so
        where so.bucket_id = 'avatars'
          and so.name = avatar_key
          and so.owner_id::text = (select auth.uid())::text
      )
    ))
  );

create or replace function public.create_profile_for_new_user()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare requested_username text;
begin
  requested_username := nullif(btrim(new.raw_user_meta_data ->> 'username'), '');
  if requested_username is null then requested_username := 'member-' || left(new.id::text, 8); end if;
  insert into public.profiles (user_id, username) values (new.id, left(requested_username, 40));
  return new;
end;
$$;
drop trigger if exists create_profile_after_signup on auth.users;
create trigger create_profile_after_signup after insert on auth.users
  for each row execute procedure public.create_profile_for_new_user();

create table if not exists public.groups (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 45),
  topic text not null check (char_length(topic) between 1 and 40),
  description text not null check (char_length(description) between 1 and 180),
  art text not null default 'art-space',
  initials text not null default '',
  test_mode text not null check (test_mode in ('topic', 'custom')),
  created_at timestamptz not null default now()
);
alter table public.groups add column if not exists topic text not null default 'Otro';
alter table public.groups add column if not exists description text not null default 'Comunidad migrada';
alter table public.groups add column if not exists art text not null default 'art-space';
alter table public.groups add column if not exists initials text not null default '';
alter table public.groups add column if not exists test_mode text not null default 'topic'
  check (test_mode in ('topic', 'custom'));
alter table public.groups enable row level security;
revoke all on public.groups from anon, authenticated;
grant select (id, name, topic, description, art, initials, test_mode, created_at)
  on public.groups to anon, authenticated;
grant delete on public.groups to authenticated;
drop policy if exists "groups are discoverable" on public.groups;
create policy "groups are discoverable" on public.groups
  for select to anon, authenticated using (true);
drop policy if exists "owners manage groups" on public.groups;
drop policy if exists "owners delete groups" on public.groups;
create policy "owners delete groups" on public.groups
  for delete to authenticated using ((select auth.uid()) = owner_id);

create or replace function public.create_group(
  p_name text, p_topic text, p_description text, p_art text, p_initials text, p_test_mode text
)
returns table (id uuid, name text, topic text, description text, art text, initials text, test_mode text)
language plpgsql security definer set search_path = ''
as $$
declare created public.groups%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if char_length(p_name) not between 1 and 45 or char_length(p_topic) not between 1 and 40
      or char_length(p_description) not between 1 and 180
      or p_test_mode not in ('topic', 'custom')
      or p_art not in ('art-astro', 'art-space', 'art-book', 'art-garden', 'art-camera')
      or char_length(p_initials) not between 1 and 4 then
    raise exception 'Invalid group fields' using errcode = '22023';
  end if;
  insert into public.groups (owner_id, name, topic, description, art, initials, test_mode)
    values (auth.uid(), p_name, p_topic, p_description, p_art, p_initials, p_test_mode)
    returning * into created;
  return query select created.id, created.name, created.topic, created.description,
    created.art, created.initials, created.test_mode;
end;
$$;
revoke all on function public.create_group(text, text, text, text, text, text) from public, anon;
grant execute on function public.create_group(text, text, text, text, text, text) to authenticated;

create or replace function public.is_group_owner(p_group_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.groups g where g.id = p_group_id and g.owner_id = auth.uid()
  );
$$;
revoke all on function public.is_group_owner(uuid) from public, anon;
grant execute on function public.is_group_owner(uuid) to authenticated;

create table if not exists public.group_memberships (
  group_id uuid not null references public.groups(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
alter table public.group_memberships enable row level security;
revoke all on public.group_memberships from anon, authenticated;
grant select (group_id, user_id, joined_at) on public.group_memberships to authenticated;
drop policy if exists "members read own membership" on public.group_memberships;
create policy "members read own membership" on public.group_memberships
  for select to authenticated using ((select auth.uid()) = user_id);

create or replace function public.add_group_owner_membership()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.group_memberships (group_id, user_id) values (new.id, new.owner_id)
    on conflict do nothing;
  return new;
end;
$$;
drop trigger if exists group_owner_joins_group on public.groups;
create trigger group_owner_joins_group after insert on public.groups
  for each row execute procedure public.add_group_owner_membership();

-- Public profile rows omit identity fields and honor each owner's visibility choice.
create view public.public_profiles as
  select p.username, p.avatar_key
  from public.profiles p
  where p.profile_visibility = 'public'
    or (p.profile_visibility = 'members' and auth.uid() is not null and exists (
      select 1
      from public.group_memberships profile_membership
      join public.group_memberships viewer_membership using (group_id)
      where profile_membership.user_id = p.user_id
        and viewer_membership.user_id = auth.uid()
    ));
revoke all on public.public_profiles from public;
grant select (username, avatar_key) on public.public_profiles to anon, authenticated;

create table if not exists public.quiz_questions (
  group_id uuid not null references public.groups(id) on delete cascade,
  question_no integer not null check (question_no > 0),
  prompt text not null check (char_length(prompt) between 8 and 300),
  options text[] not null check (cardinality(options) = 4),
  primary key (group_id, question_no)
);
create table if not exists public.quiz_answer_keys (
  group_id uuid not null,
  question_no integer not null,
  correct_index integer not null check (correct_index between 0 and 3),
  primary key (group_id, question_no),
  foreign key (group_id, question_no)
    references public.quiz_questions(group_id, question_no) on delete cascade
);
alter table public.quiz_questions enable row level security;
alter table public.quiz_answer_keys enable row level security;
revoke all on public.quiz_questions, public.quiz_answer_keys from anon, authenticated;
grant select on public.quiz_questions to anon, authenticated;
grant insert, update, delete on public.quiz_questions to authenticated;
drop policy if exists "group owners write answer keys" on public.quiz_answer_keys;
drop policy if exists "group owners delete answer keys" on public.quiz_answer_keys;
drop policy if exists "quiz questions are public" on public.quiz_questions;
create policy "quiz questions are public" on public.quiz_questions
  for select to anon, authenticated using (true);
drop policy if exists "group owners manage questions" on public.quiz_questions;
create policy "group owners manage questions" on public.quiz_questions
  for all to authenticated using (
    exists (select 1 from public.groups g where g.id = group_id and g.owner_id = (select auth.uid()))
  ) with check (
    exists (select 1 from public.groups g where g.id = group_id and g.owner_id = (select auth.uid()))
  );
-- The answer-key table has no client grants and intentionally has no client SELECT policy.

create or replace function public.save_group_quiz(p_group_id uuid, p_questions jsonb)
returns void language plpgsql security definer set search_path = ''
as $$
declare item jsonb; question_no integer := 0; question_count integer;
begin
  if auth.uid() is null or not exists (
    select 1 from public.groups g where g.id = p_group_id and g.owner_id = auth.uid()
  ) then
    raise exception 'Only the group owner may configure its quiz' using errcode = '42501';
  end if;
  if p_questions is null or jsonb_typeof(p_questions) is distinct from 'array' then
    raise exception 'Questions must be an array' using errcode = '22023';
  end if;
  question_count := jsonb_array_length(p_questions);
  if question_count < 5 or question_count > 30 then
    raise exception 'Quiz must contain 5 to 30 questions' using errcode = '22023';
  end if;
  delete from public.quiz_questions where group_id = p_group_id;
  for item in select value from jsonb_array_elements(p_questions)
  loop
    question_no := question_no + 1;
    if jsonb_typeof(item -> 'prompt') is distinct from 'string'
        or char_length(item ->> 'prompt') not between 8 and 300
        or jsonb_typeof(item -> 'options') is distinct from 'array'
        or jsonb_array_length(item -> 'options') <> 4
        or exists (
          select 1 from jsonb_array_elements(item -> 'options') as option_rows(option_value)
          where jsonb_typeof(option_value) is distinct from 'string'
            or char_length(option_value #>> '{}') not between 1 and 160
        )
        or jsonb_typeof(item -> 'correct_index') is distinct from 'number'
        or (item ->> 'correct_index') !~ '^[0-3]$' then
      raise exception 'Invalid quiz question' using errcode = '22023';
    end if;
    insert into public.quiz_questions (group_id, question_no, prompt, options)
      values (p_group_id, question_no, item ->> 'prompt',
        array(select jsonb_array_elements_text(item -> 'options')));
    insert into public.quiz_answer_keys (group_id, question_no, correct_index)
      values (p_group_id, question_no, (item ->> 'correct_index')::integer);
  end loop;
end;
$$;
revoke all on function public.save_group_quiz(uuid, jsonb) from public, anon;
grant execute on function public.save_group_quiz(uuid, jsonb) to authenticated;

create table if not exists public.quiz_attempts (
  group_id uuid not null references public.groups(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  attempt_count integer not null default 0 check (attempt_count between 0 and 3),
  primary key (group_id, user_id)
);
alter table public.quiz_attempts enable row level security;
revoke all on public.quiz_attempts from public, anon, authenticated;

create or replace function public.grade_group_quiz(p_group_id uuid, p_answers jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  answer_count integer;
  question_count integer;
  key_count integer;
  score integer := 0;
  v_attempt_count integer;
  item record;
  submitted integer;
  passing integer;
  passed boolean;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_answers is null or jsonb_typeof(p_answers) is distinct from 'array' then
    raise exception 'Answers must be an array' using errcode = '22023';
  end if;
  answer_count := jsonb_array_length(p_answers);
  select count(*) into question_count from public.quiz_questions where group_id = p_group_id;
  select count(*) into key_count from public.quiz_answer_keys where group_id = p_group_id;
  if question_count < 5 or question_count > 30 or answer_count <> question_count
      or key_count <> question_count then
    raise exception 'Invalid answer count or incomplete quiz' using errcode = '22023';
  end if;
  insert into public.quiz_attempts (group_id, user_id) values (p_group_id, auth.uid())
    on conflict do nothing;
  select qa.attempt_count into v_attempt_count from public.quiz_attempts as qa
    where qa.group_id = p_group_id and qa.user_id = auth.uid() for update;
  if v_attempt_count >= 3 then raise exception 'Quiz attempt limit reached' using errcode = '42501'; end if;
  update public.quiz_attempts as qa set attempt_count = qa.attempt_count + 1
    where qa.group_id = p_group_id and qa.user_id = auth.uid();
  for item in
    select q.question_no, k.correct_index from public.quiz_questions q
      join public.quiz_answer_keys k using (group_id, question_no)
      where q.group_id = p_group_id order by q.question_no
  loop
    if jsonb_typeof(p_answers -> (item.question_no - 1)) is distinct from 'number'
        or (p_answers ->> (item.question_no - 1)) !~ '^(0|1|2|3|-1)$' then
      raise exception 'Invalid answer value' using errcode = '22023';
    end if;
    submitted := (p_answers ->> (item.question_no - 1))::integer;
    if submitted < -1 or submitted > 3 then
      raise exception 'Invalid answer value' using errcode = '22023';
    end if;
    if submitted = item.correct_index then score := score + 1; end if;
  end loop;
  passing := ceil(question_count * 0.7);
  passed := score >= passing;
  if passed then
    insert into public.group_memberships (group_id, user_id) values (p_group_id, auth.uid())
      on conflict do nothing;
  end if;
  return jsonb_build_object('score', score, 'total', question_count,
    'passing', passing, 'passed', passed);
end;
$$;

revoke all on function public.grade_group_quiz(uuid, jsonb) from public, anon;
grant execute on function public.grade_group_quiz(uuid, jsonb) to authenticated;

create table if not exists public.group_messages (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  author_id uuid not null references auth.users(id) on delete cascade,
  content text not null check (char_length(content) between 1 and 2000),
  created_at timestamptz not null default now()
);
alter table public.group_messages enable row level security;
revoke all on public.group_messages from anon, authenticated;
grant select (id, group_id, content, created_at) on public.group_messages to authenticated;
grant select (content_type, payload) on public.group_messages to authenticated;
grant insert (group_id, author_id, content) on public.group_messages to authenticated;
drop policy if exists "members read group messages" on public.group_messages;
create policy "members read group messages" on public.group_messages
  for select to authenticated using (exists (
    select 1 from public.group_memberships m
      where m.group_id = public.group_messages.group_id and m.user_id = (select auth.uid())
  ));
drop policy if exists "members send group messages" on public.group_messages;
create policy "members send group messages" on public.group_messages
  for insert to authenticated with check (
    author_id = (select auth.uid()) and exists (
      select 1 from public.group_memberships m
        where m.group_id = public.group_messages.group_id and m.user_id = (select auth.uid())
    )
  );

drop function if exists public.read_group_messages(uuid);
create function public.read_group_messages(p_group_id uuid)
returns table (id uuid, username text, content text, created_at timestamptz, is_own boolean)
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (
     select 1 from public.group_memberships m
       where m.group_id = p_group_id and m.user_id = auth.uid()
  ) then
     raise exception 'Group membership required' using errcode = '42501';
  end if;
  return query
     select gm.id, p.username, gm.content, gm.created_at, gm.author_id = auth.uid()
       from public.group_messages gm
       join public.profiles p on p.user_id = gm.author_id
       where gm.group_id = p_group_id
       order by gm.created_at asc;
end;
$$;
revoke all on function public.read_group_messages(uuid) from public, anon;
grant execute on function public.read_group_messages(uuid) to authenticated;

create table if not exists public.group_statuses (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  author_id uuid not null references auth.users(id) on delete cascade,
  content text not null check (char_length(content) between 1 and 180),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours')
);
alter table public.group_statuses enable row level security;
revoke all on public.group_statuses from anon, authenticated;
grant insert (group_id, author_id, content) on public.group_statuses to authenticated;
drop policy if exists "members read current group statuses" on public.group_statuses;
create policy "members read current group statuses" on public.group_statuses
  for select to authenticated using (
    expires_at > now() and exists (
      select 1 from public.group_memberships m
        where m.group_id = public.group_statuses.group_id and m.user_id = (select auth.uid())
    )
  );
drop policy if exists "members publish group statuses" on public.group_statuses;
create policy "members publish group statuses" on public.group_statuses
  for insert to authenticated with check (
    author_id = (select auth.uid()) and exists (
      select 1 from public.group_memberships m
        where m.group_id = public.group_statuses.group_id and m.user_id = (select auth.uid())
    )
  );

drop function if exists public.read_group_statuses();
create function public.read_group_statuses()
returns table (
  id uuid, group_id uuid, username text, content text,
  created_at timestamptz, expires_at timestamptz, is_own boolean
)
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  return query
     select gs.id, gs.group_id, p.username, gs.content, gs.created_at,
       gs.expires_at, gs.author_id = auth.uid()
       from public.group_statuses gs
       join public.profiles p on p.user_id = gs.author_id
       join public.group_memberships m on m.group_id = gs.group_id and m.user_id = auth.uid()
       where gs.expires_at > now()
       order by gs.created_at desc;
end;
$$;
revoke all on function public.read_group_statuses() from public, anon;
grant execute on function public.read_group_statuses() to authenticated;

-- Typed group conversations, private media, and short-lived live location.
alter table public.group_messages add column if not exists content_type text not null default 'text';
alter table public.group_messages add column if not exists payload jsonb not null default '{}'::jsonb;
update public.group_messages set payload = jsonb_build_object('text', content)
  where content_type = 'text' and payload = '{}'::jsonb;
alter table public.group_messages drop constraint if exists group_messages_content_type_check;
alter table public.group_messages add constraint group_messages_content_type_check
  check (content_type in ('text','image','video','audio','document','sticker','contact','location','live_location','poll'));
alter table public.group_messages drop constraint if exists group_messages_payload_check;
alter table public.group_messages add constraint group_messages_payload_check check (
  (content_type <> 'text' or (
    jsonb_typeof(payload -> 'text') = 'string' and char_length(payload ->> 'text') between 1 and 2000
  )) and
  (content_type not in ('image','video','audio','document','sticker') or (
    jsonb_typeof(payload -> 'path') = 'string' and jsonb_typeof(payload -> 'mime') = 'string'
  )) and
  (content_type not in ('location','live_location') or (
    (content_type = 'live_location' and payload ? 'stopped_at') or (
    jsonb_typeof(payload -> 'latitude') = 'number' and
    (payload ->> 'latitude')::numeric between -90 and 90 and
    jsonb_typeof(payload -> 'longitude') = 'number' and
    (payload ->> 'longitude')::numeric between -180 and 180
    )
  )) and
  (content_type <> 'live_location' or (
    (payload ->> 'duration_minutes') in ('15','60','480')
  )) and
  (content_type <> 'contact' or (
    payload ->> 'contact_shared' = 'true' and
    jsonb_typeof(payload -> 'username') = 'string' and char_length(payload ->> 'username') between 1 and 40 and
    (payload - 'username' - 'avatar_key' - 'contact_shared' - 'reply_to_message_id') = '{}'::jsonb
  )) and
  (content_type <> 'poll' or (
    jsonb_typeof(payload -> 'question') = 'string' and
    char_length(payload ->> 'question') between 1 and 200 and
    jsonb_typeof(payload -> 'options') = 'array' and
    jsonb_array_length(payload -> 'options') between 2 and 8
  ))
);
grant insert (group_id, author_id, content, content_type, payload) on public.group_messages to authenticated;

create or replace function public.validate_group_message_payload()
returns trigger language plpgsql set search_path = ''
as $$
declare expected_mimes text[];
begin
  if new.content_type = 'text' and (
      jsonb_typeof(new.payload -> 'text') is distinct from 'string' or
      char_length(new.payload ->> 'text') not between 1 and 2000
  ) then raise exception 'Invalid message text' using errcode = '22023'; end if;
  if new.content_type in ('image','video','audio','document','sticker') then
    expected_mimes := case new.content_type
      when 'image' then array['image/jpeg','image/png','image/webp']
      when 'video' then array['video/mp4','video/webm']
      when 'audio' then array['audio/webm','audio/ogg','audio/mpeg']
      when 'document' then array['application/pdf']
      else array['image/gif'] end;
    if jsonb_typeof(new.payload -> 'path') is distinct from 'string' or
        jsonb_typeof(new.payload -> 'mime') is distinct from 'string' or
        not (new.payload ->> 'mime' = any(expected_mimes)) or
        new.payload ->> 'path' !~ ('^' || new.group_id::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp|gif|mp4|webm|ogg|mp3|pdf)$') then
      raise exception 'Invalid group media reference' using errcode = '22023';
    end if;
  end if;
  if (new.content_type = 'location' or
      (new.content_type = 'live_location' and not (new.payload ? 'stopped_at'))) and (
      jsonb_typeof(new.payload -> 'latitude') is distinct from 'number' or
      jsonb_typeof(new.payload -> 'longitude') is distinct from 'number' or
      (new.payload ->> 'latitude')::numeric not between -90 and 90 or
      (new.payload ->> 'longitude')::numeric not between -180 and 180
  ) then raise exception 'Invalid message location' using errcode = '22023'; end if;
  if new.content_type = 'live_location' and (new.payload ->> 'duration_minutes') not in ('15','60','480') then
    raise exception 'Invalid live location duration' using errcode = '22023';
  end if;
  if new.content_type = 'contact' and (
      new.payload ->> 'contact_shared' is distinct from 'true' or
      jsonb_typeof(new.payload -> 'username') is distinct from 'string' or
      char_length(new.payload ->> 'username') not between 1 and 40 or
      jsonb_typeof(new.payload -> 'avatar_key') is distinct from 'string' or
      (new.payload ->> 'avatar_key' <> '' and new.payload ->> 'avatar_key' !~
        '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp)$')
  ) then raise exception 'Invalid public contact card' using errcode = '22023'; end if;
  if new.content_type = 'poll' and (
      jsonb_typeof(new.payload -> 'question') is distinct from 'string' or
      char_length(new.payload ->> 'question') not between 1 and 200 or
      jsonb_typeof(new.payload -> 'options') is distinct from 'array' or
      jsonb_array_length(new.payload -> 'options') not between 2 and 8 or
      exists (
        select 1 from jsonb_array_elements(new.payload -> 'options') as opts(value)
          where jsonb_typeof(opts.value) is distinct from 'string'
            or char_length(opts.value #>> '{}') not between 1 and 100
      )
  ) then raise exception 'Invalid poll' using errcode = '22023'; end if;
  if new.payload ? 'reply_to_message_id' and not exists (
    select 1 from public.group_messages parent where parent.id = (new.payload ->> 'reply_to_message_id')::uuid
      and parent.group_id = new.group_id
  ) then raise exception 'Invalid message reply' using errcode = '22023'; end if;
  return new;
end;
$$;
drop trigger if exists validate_group_message_payload on public.group_messages;
create trigger validate_group_message_payload before insert or update on public.group_messages
  for each row execute procedure public.validate_group_message_payload();

create or replace function public.set_live_location_expiry()
returns trigger language plpgsql set search_path = ''
as $$
declare duration integer;
begin
  if new.content_type = 'live_location' then
    duration := (new.payload ->> 'duration_minutes')::integer;
    if duration not in (15, 60, 480) then
      raise exception 'Invalid live location duration' using errcode = '22023';
    end if;
    new.payload := (new.payload - 'expires_at' - 'stopped_at') ||
      jsonb_build_object('expires_at', now() + make_interval(mins => duration));
  end if;
  return new;
end;
$$;
drop trigger if exists set_live_location_expiry on public.group_messages;
create trigger set_live_location_expiry before insert on public.group_messages
  for each row execute procedure public.set_live_location_expiry();

create table if not exists public.group_message_reactions (
  message_id uuid not null references public.group_messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  reaction text not null check (reaction in ('👍','❤️','😂','😮','😢','🙏')),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, reaction)
);
alter table public.group_message_reactions enable row level security;
revoke all on public.group_message_reactions from anon, authenticated;
grant select (message_id, reaction, created_at), insert, delete
  on public.group_message_reactions to authenticated;
drop policy if exists "members read message reactions" on public.group_message_reactions;
create policy "members read message reactions" on public.group_message_reactions for select to authenticated using (
  exists (select 1 from public.group_messages gm join public.group_memberships m using (group_id)
    where gm.id = message_id and m.user_id = (select auth.uid()))
);
drop policy if exists "members add own message reactions" on public.group_message_reactions;
create policy "members add own message reactions" on public.group_message_reactions for insert to authenticated with check (
  user_id = (select auth.uid()) and exists (
    select 1 from public.group_messages gm join public.group_memberships m using (group_id)
      where gm.id = message_id and m.user_id = (select auth.uid()))
);
drop policy if exists "members remove own message reactions" on public.group_message_reactions;
create policy "members remove own message reactions" on public.group_message_reactions for delete to authenticated using (
  user_id = (select auth.uid()) and exists (
    select 1 from public.group_messages gm join public.group_memberships m using (group_id)
      where gm.id = message_id and m.user_id = (select auth.uid()))
);

create table if not exists public.group_poll_votes (
  message_id uuid not null references public.group_messages(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  option_index integer not null check (option_index between 0 and 7),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id)
);
alter table public.group_poll_votes enable row level security;
revoke all on public.group_poll_votes from anon, authenticated;
grant select (message_id, option_index, created_at), insert, update, delete
  on public.group_poll_votes to authenticated;
drop policy if exists "members read poll votes" on public.group_poll_votes;
create policy "members read poll votes" on public.group_poll_votes for select to authenticated using (
  exists (select 1 from public.group_messages gm join public.group_memberships m using (group_id)
    where gm.id = message_id and gm.content_type = 'poll' and m.user_id = (select auth.uid()))
);
drop policy if exists "members vote on group polls" on public.group_poll_votes;
create policy "members vote on group polls" on public.group_poll_votes for all to authenticated
  using (user_id = (select auth.uid()) and exists (
    select 1 from public.group_messages gm join public.group_memberships m using (group_id)
      where gm.id = message_id and gm.content_type = 'poll' and m.user_id = (select auth.uid())))
  with check (user_id = (select auth.uid()) and exists (
    select 1 from public.group_messages gm join public.group_memberships m using (group_id)
      where gm.id = message_id and gm.content_type = 'poll' and m.user_id = (select auth.uid())
        and option_index < jsonb_array_length(gm.payload -> 'options')));

create or replace function public.read_group_messages(p_group_id uuid)
returns table (id uuid, username text, content text, created_at timestamptz, is_own boolean,
  content_type text, payload jsonb)
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.group_memberships m where m.group_id = p_group_id and m.user_id = auth.uid()
  ) then raise exception 'Group membership required' using errcode = '42501'; end if;
  return query select gm.id, p.username, gm.content, gm.created_at, gm.author_id = auth.uid(),
    gm.content_type, case when gm.content_type = 'live_location' and (
      (gm.payload ? 'stopped_at') or (gm.payload ->> 'expires_at')::timestamptz <= now()
    ) then gm.payload - 'latitude' - 'longitude' else gm.payload end
    from public.group_messages gm join public.profiles p on p.user_id = gm.author_id
    where gm.group_id = p_group_id order by gm.created_at asc;
end;
$$;
revoke all on function public.read_group_messages(uuid) from public, anon;
grant execute on function public.read_group_messages(uuid) to authenticated;

create or replace function public.stop_live_location(p_message_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  update public.group_messages set payload = (payload - 'latitude' - 'longitude') || jsonb_build_object('stopped_at', now())
    where id = p_message_id and author_id = auth.uid() and content_type = 'live_location'
      and payload ? 'expires_at' and (payload ->> 'expires_at')::timestamptz > now();
  if not found then raise exception 'Live location not found or not owned' using errcode = '42501'; end if;
end;
$$;
revoke all on function public.stop_live_location(uuid) from public, anon;
grant execute on function public.stop_live_location(uuid) to authenticated;

create or replace function public.update_live_location(
  p_group_id uuid, p_message_id uuid, p_latitude double precision, p_longitude double precision
)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if p_latitude not between -90 and 90 or p_longitude not between -180 and 180
      or not exists (select 1 from public.group_memberships m
        where m.group_id = p_group_id and m.user_id = auth.uid()) then
    raise exception 'Invalid location update' using errcode = '42501';
  end if;
  update public.group_messages set payload = payload || jsonb_build_object(
    'latitude', p_latitude, 'longitude', p_longitude, 'updated_at', now())
    where id = p_message_id and group_id = p_group_id and author_id = auth.uid()
      and content_type = 'live_location' and payload ? 'expires_at'
      and (payload ->> 'expires_at')::timestamptz > now()
      and not (payload ? 'stopped_at');
  if not found then raise exception 'Live location not active' using errcode = '42501'; end if;
end;
$$;
revoke all on function public.update_live_location(uuid, uuid, double precision, double precision) from public, anon;
grant execute on function public.update_live_location(uuid, uuid, double precision, double precision) to authenticated;

alter table public.group_statuses add column if not exists content_type text not null default 'text';
alter table public.group_statuses add column if not exists payload jsonb not null default '{}'::jsonb;
update public.group_statuses set payload = jsonb_build_object('text', content)
  where content_type = 'text' and payload = '{}'::jsonb;
alter table public.group_statuses drop constraint if exists group_statuses_content_type_check;
alter table public.group_statuses add constraint group_statuses_content_type_check
  check (content_type in ('text','image','video','audio','link','sticker'));
alter table public.group_statuses drop constraint if exists group_statuses_payload_check;
alter table public.group_statuses add constraint group_statuses_payload_check check (
  (content_type <> 'text' or (jsonb_typeof(payload -> 'text') = 'string' and char_length(payload ->> 'text') between 1 and 180)) and
  (content_type not in ('image','video','audio','sticker') or jsonb_typeof(payload -> 'path') = 'string') and
  (content_type <> 'link' or jsonb_typeof(payload -> 'url') = 'string')
);
grant insert (group_id, author_id, content, content_type, payload) on public.group_statuses to authenticated;

create or replace function public.validate_group_status_payload()
returns trigger language plpgsql set search_path = ''
as $$
declare expected_mimes text[];
begin
  if new.content_type = 'text' and (
      jsonb_typeof(new.payload -> 'text') is distinct from 'string' or
      char_length(new.payload ->> 'text') not between 1 and 180
  ) then raise exception 'Invalid status text' using errcode = '22023'; end if;
  if new.content_type in ('image','video','audio','sticker') then
    expected_mimes := case new.content_type
      when 'image' then array['image/jpeg','image/png','image/webp']
      when 'video' then array['video/mp4','video/webm']
      when 'audio' then array['audio/webm','audio/ogg','audio/mpeg']
      else array['image/gif'] end;
    if not (new.payload ->> 'mime' = any(expected_mimes)) or
        new.payload ->> 'path' !~ ('^' || new.group_id::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp|gif|mp4|webm|ogg|mp3)$') then
      raise exception 'Invalid status media reference' using errcode = '22023';
    end if;
  end if;
  if new.content_type = 'link' and (
      jsonb_typeof(new.payload -> 'url') is distinct from 'string' or
      (new.payload ->> 'url') !~ '^https://'
  ) then raise exception 'Invalid status link' using errcode = '22023'; end if;
  return new;
end;
$$;
drop trigger if exists validate_group_status_payload on public.group_statuses;
create trigger validate_group_status_payload before insert or update on public.group_statuses
  for each row execute procedure public.validate_group_status_payload();

create or replace function public.publish_group_status(
  p_group_id uuid, p_content_type text, p_payload jsonb
)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare status_id uuid;
begin
  if auth.uid() is null or not exists (
    select 1 from public.group_memberships m where m.group_id = p_group_id and m.user_id = auth.uid()
  ) then raise exception 'Group membership required' using errcode = '42501'; end if;
  if p_content_type not in ('text','image','video','audio','link','sticker') then
    raise exception 'Invalid status type' using errcode = '22023';
  end if;
  if p_content_type = 'text' and (jsonb_typeof(p_payload -> 'text') <> 'string'
      or char_length(p_payload ->> 'text') not between 1 and 180) then
    raise exception 'Invalid status text' using errcode = '22023';
  end if;
  if p_content_type in ('image','video','audio','sticker') and jsonb_typeof(p_payload -> 'path') <> 'string' then
    raise exception 'Invalid media status' using errcode = '22023';
  end if;
  if p_content_type = 'link' and (jsonb_typeof(p_payload -> 'url') <> 'string'
      or (p_payload ->> 'url') !~ '^https://') then
    raise exception 'Invalid link status' using errcode = '22023';
  end if;
  insert into public.group_statuses(group_id, author_id, content, content_type, payload, expires_at)
    values (p_group_id, auth.uid(), coalesce(p_payload ->> 'text', '[' || p_content_type || ']'),
      p_content_type, p_payload, now() + interval '24 hours')
    returning id into status_id;
  return status_id;
end;
$$;
revoke all on function public.publish_group_status(uuid, text, jsonb) from public, anon;
grant execute on function public.publish_group_status(uuid, text, jsonb) to authenticated;

create or replace function public.read_group_statuses()
returns table (
  id uuid, group_id uuid, username text, content text,
  created_at timestamptz, expires_at timestamptz, is_own boolean,
  content_type text, payload jsonb
)
language plpgsql security definer set search_path = ''
as $$
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  return query select gs.id, gs.group_id, p.username, gs.content, gs.created_at, gs.expires_at,
    gs.author_id = auth.uid(), gs.content_type, gs.payload
    from public.group_statuses gs join public.profiles p on p.user_id = gs.author_id
    join public.group_memberships m on m.group_id = gs.group_id and m.user_id = auth.uid()
    where gs.expires_at > now() order by gs.created_at desc;
end;
$$;
revoke all on function public.read_group_statuses() from public, anon;
grant execute on function public.read_group_statuses() to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('group-media','group-media',false,20971520,array[
  'image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm',
  'audio/webm','audio/ogg','audio/mpeg','application/pdf'
])
on conflict (id) do update set public=false,file_size_limit=20971520,allowed_mime_types=excluded.allowed_mime_types;
drop policy if exists "members upload group media" on storage.objects;
create policy "members upload group media" on storage.objects for insert to authenticated with check (
  bucket_id = 'group-media' and (storage.foldername(name))[1] ~
    '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' and
  owner_id::text = (select auth.uid())::text and exists (
    select 1 from public.group_memberships m where m.group_id = ((storage.foldername(name))[1])::uuid
      and m.user_id = (select auth.uid()))
);
drop policy if exists "members read group media" on storage.objects;
create policy "members read group media" on storage.objects for select to authenticated using (
  bucket_id = 'group-media' and exists (
    select 1 from public.group_memberships m where m.group_id = ((storage.foldername(name))[1])::uuid
      and m.user_id = (select auth.uid()))
);
drop policy if exists "owners delete group media" on storage.objects;
create policy "owners delete group media" on storage.objects for delete to authenticated using (
  bucket_id = 'group-media' and owner_id::text = (select auth.uid())::text
);

create table if not exists public.push_subscriptions (
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null check (
    char_length(endpoint) <= 2048 and
    endpoint ~ '^https://(fcm\.googleapis\.com|push\.services\.mozilla\.com|updates\.push\.services\.mozilla\.com|web\.push\.apple\.com|[a-z0-9-]+\.notify\.windows\.com)(:443)?/'
  ),
  p256dh text not null check (p256dh ~ '^[A-Za-z0-9_-]{87}$'),
  auth text not null check (auth ~ '^[A-Za-z0-9_-]{22}$'),
  created_at timestamptz not null default now(),
  primary key (user_id, endpoint)
);
create index if not exists push_subscriptions_endpoint_idx on public.push_subscriptions(endpoint);
alter table public.push_subscriptions enable row level security;
revoke all on public.push_subscriptions from anon, authenticated;
grant select, insert, update, delete on public.push_subscriptions to authenticated;
drop policy if exists "users manage own push subscriptions" on public.push_subscriptions;
create policy "users manage own push subscriptions" on public.push_subscriptions
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create table if not exists public.call_signals (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  signal_type text not null check (signal_type in ('offer','answer','ice','leave')),
  payload jsonb not null check (pg_column_size(payload) <= 16000),
  created_at timestamptz not null default now(),
  check (sender_id <> recipient_id)
);
create index if not exists call_signals_recipient_created_idx
  on public.call_signals(group_id, recipient_id, created_at);
alter table public.call_signals enable row level security;
revoke all on public.call_signals from anon, authenticated;
grant select, insert, delete on public.call_signals to authenticated;
drop policy if exists "members receive their call signals" on public.call_signals;
create policy "members receive their call signals" on public.call_signals for select to authenticated using (
  recipient_id = (select auth.uid()) and exists (
    select 1 from public.group_memberships m where m.group_id = call_signals.group_id and m.user_id = (select auth.uid()))
);
drop policy if exists "members send call signals to members" on public.call_signals;
create policy "members send call signals to members" on public.call_signals for insert to authenticated with check (
  sender_id = (select auth.uid()) and exists (
    select 1 from public.group_memberships m where m.group_id = call_signals.group_id and m.user_id = (select auth.uid()))
  and exists (
    select 1 from public.group_memberships m where m.group_id = call_signals.group_id and m.user_id = call_signals.recipient_id)
);
drop policy if exists "members clear received call signals" on public.call_signals;
create policy "members clear received call signals" on public.call_signals for delete to authenticated using (
  recipient_id = (select auth.uid())
);

create or replace function public.group_call_mesh_allowed(p_group_id uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select auth.uid() is not null and exists (
    select 1 from public.group_memberships mine
      where mine.group_id = p_group_id and mine.user_id = auth.uid()
  ) and (select count(*) from public.group_memberships m where m.group_id = p_group_id) between 2 and 4;
$$;
revoke all on function public.group_call_mesh_allowed(uuid) from public, anon;
grant execute on function public.group_call_mesh_allowed(uuid) to authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 3145728, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update set public = true, file_size_limit = 3145728,
  allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];
drop policy if exists "users read own avatar metadata" on storage.objects;
drop policy if exists "users upload own avatar images" on storage.objects;
drop policy if exists "users update own avatar images" on storage.objects;
drop policy if exists "users delete own avatar images" on storage.objects;
create policy "users read own avatar metadata" on storage.objects
  for select to authenticated using (
    bucket_id = 'avatars' and owner_id::text = (select auth.uid())::text
  );
create policy "users upload own avatar images" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'avatars'
    and owner_id::text = (select auth.uid())::text
    and name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\.(jpg|png|webp)$'
    and metadata ->> 'mimetype' in ('image/jpeg', 'image/png', 'image/webp')
  );
create policy "users update own avatar images" on storage.objects
  for update to authenticated using (
    bucket_id = 'avatars' and owner_id::text = (select auth.uid())::text
  ) with check (
    bucket_id = 'avatars' and owner_id::text = (select auth.uid())::text
    and metadata ->> 'mimetype' in ('image/jpeg', 'image/png', 'image/webp')
  );
create policy "users delete own avatar images" on storage.objects
  for delete to authenticated using (
    bucket_id = 'avatars' and owner_id::text = (select auth.uid())::text
  );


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


-- Included migration: 20261212163000_group_live_speakers.sql
-- PERTINEO: hasta ocho invitados pueden subir al escenario de un directo.
-- Las solicitudes, invitaciones y aprobaciones se validan y serializan en PostgreSQL.
-- Nadie que no pertenezca al grupo puede solicitar, ser invitado o participar.

create table if not exists public.group_live_participants (
  id uuid primary key default gen_random_uuid(),
  stream_id uuid not null,
  group_id uuid not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  invited_by uuid references auth.users(id) on delete set null,
  status text not null check (status in ('pending','invited','accepted','rejected','declined','left')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (stream_id, user_id),
  foreign key (stream_id, group_id)
    references public.group_live_streams(id, group_id) on delete cascade
);

create index if not exists group_live_participants_stream_status_idx
  on public.group_live_participants(stream_id, status, updated_at);

create index if not exists group_live_participants_user_status_idx
  on public.group_live_participants(user_id, status, updated_at desc);

alter table public.group_live_participants enable row level security;
revoke all on public.group_live_participants from public, anon, authenticated;

-- Esta función serializa las reservas bloqueando la fila del directo.
-- Las plazas invitadas también se reservan, evitando sobreventa de las ocho plazas.
create or replace function public.manage_group_live_participant(
  p_stream_id uuid,
  p_target_user_id uuid,
  p_action text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_group_id uuid;
  v_host_id uuid;
  v_stream_status text;
  v_current_status text;
  v_active_count integer;
  v_target uuid;
  v_row public.group_live_participants%rowtype;
  v_username text;
begin
  if v_user_id is null then
    return jsonb_build_object('ok',false,'status',401,'error','Inicia sesión para participar.');
  end if;

  select s.group_id, s.host_id, s.status
    into v_group_id, v_host_id, v_stream_status
    from public.group_live_streams s
    where s.id = p_stream_id
    for update;

  if v_group_id is null or v_stream_status <> 'live' then
    return jsonb_build_object('ok',false,'status',404,'error','El directo ya no está disponible.');
  end if;

  if not exists (
    select 1 from public.group_memberships m
    where m.group_id = v_group_id and m.user_id = v_user_id
  ) then
    return jsonb_build_object('ok',false,'status',403,'error','Solo los miembros del grupo pueden participar.');
  end if;

  v_target := coalesce(p_target_user_id, v_user_id);

  if p_action in ('request','accept','decline','leave') and v_target <> v_user_id then
    return jsonb_build_object('ok',false,'status',403,'error','No puedes cambiar la participación de otra persona.');
  end if;

  if p_action in ('invite','approve','reject') and v_user_id <> v_host_id then
    return jsonb_build_object('ok',false,'status',403,'error','Solo el anfitrión puede gestionar las invitaciones.');
  end if;

  if p_action = 'request' then
    if v_target = v_host_id then
      return jsonb_build_object('ok',false,'status',400,'error','El anfitrión ya está en el escenario.');
    end if;
    insert into public.group_live_participants(stream_id,group_id,user_id,status)
      values (p_stream_id,v_group_id,v_user_id,'pending')
      on conflict (stream_id,user_id) do update
        set status = 'pending', invited_by = null, updated_at = now()
        where public.group_live_participants.status in ('rejected','declined','left');

  elsif p_action = 'invite' then
    if v_target = v_host_id or not exists (
      select 1 from public.group_memberships m
      where m.group_id = v_group_id and m.user_id = v_target
    ) then
      return jsonb_build_object('ok',false,'status',403,'error','Solo puedes invitar a miembros de este grupo.');
    end if;
    select p.status into v_current_status
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.user_id = v_target;
    select count(*) into v_active_count
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.status in ('invited','accepted');
    if coalesce(v_current_status,'') not in ('invited','accepted') and v_active_count >= 8 then
      return jsonb_build_object('ok',false,'status',409,'error','El escenario ya tiene sus ocho plazas de invitado ocupadas o reservadas.');
    end if;
    insert into public.group_live_participants(stream_id,group_id,user_id,invited_by,status)
      values (p_stream_id,v_group_id,v_target,v_user_id,'invited')
      on conflict (stream_id,user_id) do update
        set status = 'invited', invited_by = v_user_id, updated_at = now()
        where public.group_live_participants.status not in ('invited','accepted');

  elsif p_action = 'approve' then
    select p.status into v_current_status
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.user_id = v_target;
    if v_current_status is distinct from 'pending' then
      return jsonb_build_object('ok',false,'status',404,'error','La solicitud ya no está pendiente.');
    end if;
    select count(*) into v_active_count
      from public.group_live_participants p
      where p.stream_id = p_stream_id and p.status in ('invited','accepted');
    if v_active_count >= 8 then
      return jsonb_build_object('ok',false,'status',409,'error','El escenario ya tiene sus ocho plazas ocupadas o reservadas.');
    end if;
    update public.group_live_participants
      set status = 'accepted', updated_at = now()
      where stream_id = p_stream_id and user_id = v_target and status = 'pending';

  elsif p_action = 'reject' then
    update public.group_live_participants
      set status = 'rejected', updated_at = now()
      where stream_id = p_stream_id and user_id = v_target and status = 'pending';
    if not found then
      return jsonb_build_object('ok',false,'status',404,'error','La solicitud ya no está pendiente.');
    end if;

  elsif p_action = 'accept' then
    update public.group_live_participants
      set status = 'accepted', updated_at = now()
      where stream_id = p_stream_id and user_id = v_user_id and status = 'invited';
    if not found then
      return jsonb_build_object('ok',false,'status',404,'error','No tienes una invitación pendiente para este directo.');
    end if;

  elsif p_action = 'decline' then
    update public.group_live_participants
      set status = 'declined', updated_at = now()
      where stream_id = p_stream_id and user_id = v_user_id and status = 'invited';
    if not found then
      return jsonb_build_object('ok',false,'status',404,'error','No tienes una invitación pendiente para rechazar.');
    end if;

  elsif p_action = 'leave' then
    update public.group_live_participants
      set status = 'left', updated_at = now()
      where stream_id = p_stream_id and user_id = v_user_id and status = 'accepted';
    if not found then
      return jsonb_build_object('ok',false,'status',409,'error','No estás participando en el escenario.');
    end if;
  else
    return jsonb_build_object('ok',false,'status',400,'error','La acción de participación no es válida.');
  end if;

  select p.* into v_row
    from public.group_live_participants p
    where p.stream_id = p_stream_id and p.user_id = v_target;
  select coalesce(pr.username,'Miembro') into v_username
    from public.profiles pr where pr.user_id = v_target;

  return jsonb_build_object(
    'ok',true,
    'participant',jsonb_build_object(
      'user_id',v_target,
      'username',coalesce(v_username,'Miembro'),
      'status',coalesce(v_row.status,'viewer'),
      'is_host',v_target = v_host_id,
      'updated_at',coalesce(v_row.updated_at,now())
    )
  );
end;
$$;

revoke all on function public.manage_group_live_participant(uuid,uuid,text) from public, anon;
grant execute on function public.manage_group_live_participant(uuid,uuid,text) to authenticated;

create or replace function public.list_group_live_participants(p_stream_id uuid)
returns table (
  user_id uuid,
  username text,
  status text,
  is_host boolean,
  updated_at timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare v_group_id uuid; v_host_id uuid;
begin
  select s.group_id,s.host_id into v_group_id,v_host_id
    from public.group_live_streams s
    where s.id = p_stream_id and s.status = 'live';
  if v_group_id is null or not exists (
    select 1 from public.group_memberships m
    where m.group_id = v_group_id and m.user_id = auth.uid()
  ) then
    raise exception 'Directo no disponible para este miembro' using errcode = '42501';
  end if;
  return query
    select v_host_id,coalesce(h.username,'Miembro'),'accepted'::text,true,now()
      from public.profiles h where h.user_id = v_host_id
    union all
    select p.user_id,coalesce(pr.username,'Miembro'),p.status,false,p.updated_at
      from public.group_live_participants p
      left join public.profiles pr on pr.user_id = p.user_id
      where p.stream_id = p_stream_id
        and p.status in ('pending','invited','accepted')
    order by 4 desc, 5 asc;
end;
$$;

revoke all on function public.list_group_live_participants(uuid) from public, anon;
grant execute on function public.list_group_live_participants(uuid) to authenticated;

create or replace function public.list_my_group_live_streams()
returns table (
  id uuid,
  group_id uuid,
  host_id uuid,
  title text,
  room_name text,
  status text,
  started_at timestamptz,
  host_heartbeat_at timestamptz,
  participant_status text
)
language sql
security definer
set search_path = ''
as $$
  select s.id,s.group_id,s.host_id,s.title,s.room_name,s.status,s.started_at,s.host_heartbeat_at,
    coalesce(p.status,'viewer') as participant_status
  from public.group_live_streams s
  join public.group_memberships m
    on m.group_id = s.group_id and m.user_id = (select auth.uid())
  left join public.group_live_participants p
    on p.stream_id = s.id and p.user_id = (select auth.uid())
  where s.status = 'live'
    and s.host_heartbeat_at >= now() - interval '60 seconds'
  order by s.started_at desc
  limit 50;
$$;

revoke all on function public.list_my_group_live_streams() from public, anon;
grant execute on function public.list_my_group_live_streams() to authenticated;


-- Trigger/event-trigger functions are not client RPC endpoints.
revoke all on function public.add_group_owner_membership() from public, anon, authenticated;
revoke all on function public.create_profile_for_new_user() from public, anon, authenticated;
revoke all on function public.rls_auto_enable() from public, anon, authenticated;


-- Cache auth.uid() once per statement in policies instead of per row.
DO $policy_opt$
DECLARE
  p record;
  v_using text;
  v_check text;
BEGIN
  FOR p IN
    SELECT schemaname, tablename, policyname, qual, with_check
    FROM pg_policies
    WHERE schemaname = 'public'
      AND policyname = ANY (ARRAY[
        'members update group profile',
        'dueno lee sus bloqueos',
        'dueno crea sus bloqueos',
        'dueno quita sus bloqueos',
        'autor ve quien leyo sus mensajes',
        'dueno crea su clave publica',
        'dueno actualiza su clave publica',
        'miembro lee su copia de la clave',
        'miembro reparte la clave del grupo',
        'dueno lee sus stickers favoritos',
        'miembro guarda stickers favoritos de su grupo',
        'dueno quita sus stickers favoritos'
      ])
  LOOP
    v_using := CASE WHEN p.qual IS NULL THEN NULL
      ELSE replace(p.qual, 'auth.uid()', '(select auth.uid())') END;
    v_check := CASE WHEN p.with_check IS NULL THEN NULL
      ELSE replace(p.with_check, 'auth.uid()', '(select auth.uid())') END;
    EXECUTE format(
      'ALTER POLICY %I ON %I.%I%s%s',
      p.policyname, p.schemaname, p.tablename,
      CASE WHEN v_using IS NULL THEN '' ELSE format(' USING (%s)', v_using) END,
      CASE WHEN v_check IS NULL THEN '' ELSE format(' WITH CHECK (%s)', v_check) END
    );
  END LOOP;
END;
$policy_opt$;


-- Cover foreign keys used by membership, messaging, live streams and group lookups.
create index if not exists idx_bloqueos_blocked_id on public.bloqueos (blocked_id);
create index if not exists idx_call_signals_recipient_id on public.call_signals (recipient_id);
create index if not exists idx_call_signals_sender_id on public.call_signals (sender_id);
create index if not exists idx_claves_grupo_creada_por on public.claves_grupo (creada_por);
create index if not exists idx_claves_grupo_user_id on public.claves_grupo (user_id);
create index if not exists idx_group_live_chat_author_id on public.group_live_chat (author_id);
create index if not exists idx_group_live_chat_stream_group on public.group_live_chat (stream_id, group_id);
create index if not exists idx_group_live_participants_invited_by on public.group_live_participants (invited_by);
create index if not exists idx_group_live_participants_stream_group on public.group_live_participants (stream_id, group_id);
create index if not exists idx_group_live_streams_host_id on public.group_live_streams (host_id);
create index if not exists idx_group_memberships_user_id on public.group_memberships (user_id);
create index if not exists idx_group_message_reactions_user_id on public.group_message_reactions (user_id);
create index if not exists idx_group_messages_author_id on public.group_messages (author_id);
create index if not exists idx_group_messages_group_id on public.group_messages (group_id);
create index if not exists idx_group_poll_votes_user_id on public.group_poll_votes (user_id);
create index if not exists idx_group_statuses_author_id on public.group_statuses (author_id);
create index if not exists idx_group_statuses_group_id on public.group_statuses (group_id);
create index if not exists idx_groups_owner_id on public.groups (owner_id);
create index if not exists idx_lecturas_mensajes_user_id on public.lecturas_mensajes (user_id);
create index if not exists idx_live_comments_group_id on public.live_comments (group_id);
create index if not exists idx_live_comments_user_id on public.live_comments (user_id);
create index if not exists idx_live_guests_group_id on public.live_guests (group_id);
create index if not exists idx_live_guests_host_id on public.live_guests (host_id);
create index if not exists idx_quiz_attempts_user_id on public.quiz_attempts (user_id);
create index if not exists idx_sticker_favoritos_group_id on public.sticker_favoritos (group_id);


-- Split ALL policies so public/member SELECT policies do not overlap with write policies.
DO $split_policies$
DECLARE
  v_owner_using text;
  v_owner_check text;
  v_vote_using text;
  v_vote_check text;
BEGIN
  SELECT qual, with_check INTO v_owner_using, v_owner_check
  FROM pg_policies
  WHERE schemaname='public' AND tablename='quiz_questions'
    AND policyname='group owners manage questions';
  IF v_owner_using IS NOT NULL AND v_owner_check IS NOT NULL THEN
    DROP POLICY IF EXISTS "group owners manage questions" ON public.quiz_questions;
    CREATE POLICY "owners insert quiz questions" ON public.quiz_questions
      FOR INSERT TO authenticated WITH CHECK (EXISTS (
        SELECT 1 FROM public.groups g
        WHERE g.id = quiz_questions.group_id AND g.owner_id = (SELECT auth.uid())
      ));
    CREATE POLICY "owners update quiz questions" ON public.quiz_questions
      FOR UPDATE TO authenticated USING (EXISTS (
        SELECT 1 FROM public.groups g
        WHERE g.id = quiz_questions.group_id AND g.owner_id = (SELECT auth.uid())
      )) WITH CHECK (EXISTS (
        SELECT 1 FROM public.groups g
        WHERE g.id = quiz_questions.group_id AND g.owner_id = (SELECT auth.uid())
      ));
    CREATE POLICY "owners delete quiz questions" ON public.quiz_questions
      FOR DELETE TO authenticated USING (EXISTS (
        SELECT 1 FROM public.groups g
        WHERE g.id = quiz_questions.group_id AND g.owner_id = (SELECT auth.uid())
      ));
  END IF;

  SELECT qual, with_check INTO v_vote_using, v_vote_check
  FROM pg_policies
  WHERE schemaname='public' AND tablename='group_poll_votes'
    AND policyname='members vote on group polls';
  IF v_vote_using IS NOT NULL AND v_vote_check IS NOT NULL THEN
    DROP POLICY IF EXISTS "members vote on group polls" ON public.group_poll_votes;
    CREATE POLICY "members insert poll votes" ON public.group_poll_votes
      FOR INSERT TO authenticated WITH CHECK (
        user_id = (SELECT auth.uid()) AND EXISTS (
          SELECT 1 FROM public.group_messages gm
          JOIN public.group_memberships m USING (group_id)
          WHERE gm.id = group_poll_votes.message_id
            AND gm.content_type = 'poll'
            AND m.user_id = (SELECT auth.uid())
            AND group_poll_votes.option_index < jsonb_array_length(gm.payload -> 'options')
        )
      );
    CREATE POLICY "members update poll votes" ON public.group_poll_votes
      FOR UPDATE TO authenticated USING (
        user_id = (SELECT auth.uid()) AND EXISTS (
          SELECT 1 FROM public.group_messages gm
          JOIN public.group_memberships m USING (group_id)
          WHERE gm.id = group_poll_votes.message_id
            AND gm.content_type = 'poll'
            AND m.user_id = (SELECT auth.uid())
        )
      ) WITH CHECK (
        user_id = (SELECT auth.uid()) AND EXISTS (
          SELECT 1 FROM public.group_messages gm
          JOIN public.group_memberships m USING (group_id)
          WHERE gm.id = group_poll_votes.message_id
            AND gm.content_type = 'poll'
            AND m.user_id = (SELECT auth.uid())
            AND group_poll_votes.option_index < jsonb_array_length(gm.payload -> 'options')
        )
      );
    CREATE POLICY "members delete poll votes" ON public.group_poll_votes
      FOR DELETE TO authenticated USING (
        user_id = (SELECT auth.uid()) AND EXISTS (
          SELECT 1 FROM public.group_messages gm
          JOIN public.group_memberships m USING (group_id)
          WHERE gm.id = group_poll_votes.message_id
            AND gm.content_type = 'poll'
            AND m.user_id = (SELECT auth.uid())
        )
      );
  END IF;
END;
$split_policies$;


-- GIF/sticker is no longer an allowed group status type.
-- Keep media stickers available in group chat messages; this change only applies to states.
CREATE OR REPLACE FUNCTION public.publish_group_status(p_group_id uuid, p_content_type text, p_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  status_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.group_memberships m
    WHERE m.group_id = p_group_id AND m.user_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Group membership required' USING errcode = '42501';
  END IF;
  IF p_content_type NOT IN ('text','image','video','audio','link') THEN
    RAISE EXCEPTION 'Invalid status type' USING errcode = '22023';
  END IF;
  IF p_content_type = 'text' AND (
    jsonb_typeof(p_payload -> 'text') <> 'string'
    OR char_length(p_payload ->> 'text') NOT BETWEEN 1 AND 180
  ) THEN
    RAISE EXCEPTION 'Invalid status text' USING errcode = '22023';
  END IF;
  IF p_content_type IN ('image','video','audio')
     AND jsonb_typeof(p_payload -> 'path') <> 'string' THEN
    RAISE EXCEPTION 'Invalid media status' USING errcode = '22023';
  END IF;
  IF p_content_type = 'link' AND (
    jsonb_typeof(p_payload -> 'url') <> 'string'
    OR (p_payload ->> 'url') !~ '^https://'
  ) THEN
    RAISE EXCEPTION 'Invalid link status' USING errcode = '22023';
  END IF;
  INSERT INTO public.group_statuses(group_id, author_id, content, content_type, payload, expires_at)
  VALUES (p_group_id, auth.uid(), coalesce(p_payload ->> 'text', '[' || p_content_type || ']'),
    p_content_type, p_payload, now() + interval '24 hours')
  RETURNING id INTO status_id;
  RETURN status_id;
END;
$function$;

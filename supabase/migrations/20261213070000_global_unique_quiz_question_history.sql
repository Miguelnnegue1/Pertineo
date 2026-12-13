-- Enforce global uniqueness for every question used by a group quiz.
-- Keep history even if a group is later deleted.
create or replace function public.normalize_quiz_prompt(p_prompt text)
returns text
language sql
immutable
set search_path = ''
as $$
  select lower(regexp_replace(btrim(coalesce(p_prompt, '')), '[[:space:][:punct:]]+', ' ', 'g'));
$$;

create table if not exists public.quiz_question_history (
  normalized_prompt text primary key,
  prompt text not null,
  group_id uuid,
  created_at timestamptz not null default now()
);

revoke all on public.quiz_question_history from public, anon, authenticated;
alter table public.quiz_question_history enable row level security;

-- Seed the complete history from every quiz already stored in Pertineo.
insert into public.quiz_question_history (normalized_prompt, prompt, group_id)
select distinct on (public.normalize_quiz_prompt(q.prompt))
  public.normalize_quiz_prompt(q.prompt), q.prompt, q.group_id
from public.quiz_questions q
where public.normalize_quiz_prompt(q.prompt) <> ''
order by public.normalize_quiz_prompt(q.prompt), q.group_id, q.question_no
on conflict (normalized_prompt) do nothing;

create or replace function public.list_group_quiz_question_history(p_group_id uuid)
returns setof text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.groups g where g.id = p_group_id and g.owner_id = auth.uid()
  ) then
    raise exception 'Only the group owner may inspect quiz history' using errcode = '42501';
  end if;
  return query
    select h.prompt from public.quiz_question_history h
    order by h.created_at desc, h.normalized_prompt
    limit 3000;
end;
$$;
revoke all on function public.list_group_quiz_question_history(uuid) from public, anon;
grant execute on function public.list_group_quiz_question_history(uuid) to authenticated;

create or replace function public.save_group_quiz(p_group_id uuid, p_questions jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  item jsonb;
  question_no integer := 0;
  question_count integer;
  prompt_text text;
  normalized text;
  option_values text[];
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

  -- Validate and reserve every prompt in the same transaction. The primary key
  -- prevents duplicates even when several users generate tests simultaneously.
  for item in select value from jsonb_array_elements(p_questions)
  loop
    question_no := question_no + 1;
    prompt_text := btrim(item ->> 'prompt');
    normalized := public.normalize_quiz_prompt(prompt_text);
    if jsonb_typeof(item -> 'prompt') is distinct from 'string'
        or char_length(prompt_text) not between 8 and 300
        or normalized = ''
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
    option_values := array(select jsonb_array_elements_text(item -> 'options'));
    if (select count(distinct lower(regexp_replace(btrim(value), '[[:space:][:punct:]]+', ' ', 'g'))) from unnest(option_values) value) <> 4 then
      raise exception 'Repeated answer options in quiz question' using errcode = '22023';
    end if;
    insert into public.quiz_question_history (normalized_prompt, prompt, group_id)
      values (normalized, prompt_text, p_group_id);
  end loop;

  delete from public.quiz_questions where group_id = p_group_id;
  question_no := 0;
  for item in select value from jsonb_array_elements(p_questions)
  loop
    question_no := question_no + 1;
    insert into public.quiz_questions (group_id, question_no, prompt, options)
      values (p_group_id, question_no, btrim(item ->> 'prompt'),
        array(select jsonb_array_elements_text(item -> 'options')));
    insert into public.quiz_answer_keys (group_id, question_no, correct_index)
      values (p_group_id, question_no, (item ->> 'correct_index')::integer);
  end loop;
end;
$$;
revoke all on function public.save_group_quiz(uuid, jsonb) from public, anon;
grant execute on function public.save_group_quiz(uuid, jsonb) to authenticated;

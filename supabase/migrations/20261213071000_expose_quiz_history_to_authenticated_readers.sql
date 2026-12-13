-- Question prompts are public quiz content. Authenticated users may read
-- only the prompt and timestamp; answer keys and group metadata stay private.
grant select (prompt, created_at) on public.quiz_question_history to authenticated;
drop policy if exists "authenticated users can read public quiz question history" on public.quiz_question_history;
create policy "authenticated users can read public quiz question history"
  on public.quiz_question_history
  for select to authenticated
  using (true);

create or replace function public.list_group_quiz_question_history(p_group_id uuid)
returns setof text
language sql
stable
security invoker
set search_path = ''
as $$
  select h.prompt
  from public.quiz_question_history h
  order by h.created_at desc, h.normalized_prompt
  limit 1000;
$$;
revoke all on function public.list_group_quiz_question_history(uuid) from public, anon;
grant execute on function public.list_group_quiz_question_history(uuid) to authenticated;

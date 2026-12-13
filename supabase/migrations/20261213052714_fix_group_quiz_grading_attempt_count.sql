-- Pertineo: fix quiz grading attempt_count ambiguity.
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

-- Support short K6 and long K10 questionnaire records for the same protected intake flow.
alter table public.intake_responses
  add column questionnaire_type text not null default 'short' check (questionnaire_type in ('short', 'long')),
  add column k10_answers integer[],
  add column k10_score integer check (k10_score between 10 and 50),
  add column impact_score integer check (impact_score between 0 and 4),
  add column long_answers jsonb not null default '{}'::jsonb;
alter table public.intake_responses alter column k6_answers drop not null;
alter table public.intake_responses alter column k6_score drop not null;
alter table public.intake_responses add constraint questionnaire_score_shape check (
  (questionnaire_type = 'short' and k6_score is not null and k10_score is null)
  or (questionnaire_type = 'long' and k10_score is not null and k6_score is null and impact_score is not null)
);
create function public.save_intake(
  p_slot uuid, p_listener_gender text, p_topics text[], p_k6 integer[], p_note text,
  p_questionnaire_type text, p_k10 integer[], p_impact_score integer, p_long_answers jsonb
) returns void language plpgsql security definer set search_path = '' as $$
declare calculated_k6 integer; calculated_k10 integer;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if not exists (select 1 from public.profiles where id = auth.uid() and date_of_birth <= (current_date - interval '18 years')::date) then
    raise exception 'An adult customer profile is required';
  end if;
  if not exists (select 1 from public.availability s join public.listeners l on l.id = s.listener_id
    where s.id = p_slot and s.enabled and l.active and s.starts_at > now() + interval '1 hour') then
    raise exception 'Choose an available appointment time';
  end if;
  if p_listener_gender not in ('No preference', 'Woman', 'Man', 'Non-binary or another gender') then raise exception 'Choose a valid listener preference'; end if;
  if p_topics is null or cardinality(p_topics) < 1 or cardinality(p_topics) > 18 then raise exception 'Choose at least one topic'; end if;
  if p_questionnaire_type not in ('short', 'long') then raise exception 'Choose a valid questionnaire'; end if;
  if length(coalesce(p_note, '')) > 1000 then raise exception 'The listener note is too long'; end if;
  if length(coalesce(p_long_answers, '{}'::jsonb)::text) > 12000 then raise exception 'The questionnaire response is too long'; end if;

  if p_questionnaire_type = 'short' then
    if p_k6 is null or cardinality(p_k6) <> 6 or exists (select 1 from unnest(p_k6) value where value is null or value < 0 or value > 4) then
      raise exception 'Complete all six wellbeing ratings';
    end if;
    select sum(value) into calculated_k6 from unnest(p_k6) value;
  else
    if p_k10 is null or cardinality(p_k10) <> 10 or exists (select 1 from unnest(p_k10) value where value is null or value < 1 or value > 5) then
      raise exception 'Complete all ten wellbeing ratings';
    end if;
    if p_impact_score is null or p_impact_score < 0 or p_impact_score > 4 then raise exception 'Choose how much these feelings affect everyday life'; end if;
    select sum(value) into calculated_k10 from unnest(p_k10) value;
  end if;

  insert into public.intake_responses (
    user_id, selected_slot_id, listener_gender_preference, topics, k6_answers, k6_score,
    listener_note, questionnaire_type, k10_answers, k10_score, impact_score, long_answers
  ) values (
    auth.uid(), p_slot, p_listener_gender, p_topics,
    case when p_questionnaire_type = 'short' then p_k6 else null end,
    calculated_k6, coalesce(p_note, ''), p_questionnaire_type,
    case when p_questionnaire_type = 'long' then p_k10 else null end,
    calculated_k10, case when p_questionnaire_type = 'long' then p_impact_score else null end,
    case when p_questionnaire_type = 'long' then coalesce(p_long_answers, '{}'::jsonb) else '{}'::jsonb end
  )
  on conflict (user_id, selected_slot_id) do update set
    listener_gender_preference = excluded.listener_gender_preference, topics = excluded.topics,
    k6_answers = excluded.k6_answers, k6_score = excluded.k6_score, listener_note = excluded.listener_note,
    questionnaire_type = excluded.questionnaire_type, k10_answers = excluded.k10_answers,
    k10_score = excluded.k10_score, impact_score = excluded.impact_score,
    long_answers = excluded.long_answers, updated_at = now();
end;
$$;
revoke all on function public.save_intake(uuid, text, text[], integer[], text, text, integer[], integer, jsonb) from public, anon;
grant execute on function public.save_intake(uuid, text, text[], integer[], text, text, integer[], integer, jsonb) to authenticated;

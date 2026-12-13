-- GIF/sticker is no longer an allowed group status type.
-- Chat message stickers remain supported; this change applies only to group statuses.
CREATE OR REPLACE FUNCTION public.publish_group_status(p_group_id uuid, p_content_type text, p_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE status_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.group_memberships m
    WHERE m.group_id = p_group_id AND m.user_id = auth.uid()
  ) THEN RAISE EXCEPTION 'Group membership required' USING errcode = '42501'; END IF;
  IF p_content_type NOT IN ('text','image','video','audio','link') THEN
    RAISE EXCEPTION 'Invalid status type' USING errcode = '22023';
  END IF;
  IF p_content_type = 'text' AND (
    jsonb_typeof(p_payload -> 'text') <> 'string'
    OR char_length(p_payload ->> 'text') NOT BETWEEN 1 AND 180
  ) THEN RAISE EXCEPTION 'Invalid status text' USING errcode = '22023'; END IF;
  IF p_content_type IN ('image','video','audio')
     AND jsonb_typeof(p_payload -> 'path') <> 'string' THEN
    RAISE EXCEPTION 'Invalid media status' USING errcode = '22023';
  END IF;
  IF p_content_type = 'link' AND (
    jsonb_typeof(p_payload -> 'url') <> 'string'
    OR (p_payload ->> 'url') !~ '^https://'
  ) THEN RAISE EXCEPTION 'Invalid link status' USING errcode = '22023'; END IF;
  INSERT INTO public.group_statuses(group_id, author_id, content, content_type, payload, expires_at)
  VALUES (p_group_id, auth.uid(), coalesce(p_payload ->> 'text', '[' || p_content_type || ']'),
    p_content_type, p_payload, now() + interval '24 hours')
  RETURNING id INTO status_id;
  RETURN status_id;
END;
$function$;

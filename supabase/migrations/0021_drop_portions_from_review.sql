-- The app no longer has a portion count (dishes, weekly pledges). Drafts stop
-- carrying it, so it must stop counting as content: otherwise every re-save
-- of an approved profile would look like an edit (draft: no portions vs
-- published: 6) and trigger a fresh review.
--
-- dishes.portions and week_pledges.portions stay for now, filled by their
-- column defaults (expand/contract): installed builds still send them.
-- ponytail: drop both columns once no installed build reads them.
create or replace function public.normalized_dishes(d jsonb)
returns jsonb
language sql immutable
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', lower(x->>'id'), 'name', x->>'name', 'emoji', x->>'emoji',
           'blurb', x->>'blurb', 'allergen_note', x->>'allergen_note',
           'photo_path', x->>'photo_path')
           order by lower(x->>'id')), '[]'::jsonb)
  from jsonb_array_elements(d) x;
$$;

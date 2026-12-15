-- ZIP is required to be discoverable (the whole point of the app): the
-- signup trigger creates the row with '' so empty stays legal until setup,
-- but anything else must be a US 5-digit ZIP. The text_pattern_ops index
-- serves the client's area query (area_code like '803%').
alter table public.profiles
  add constraint profiles_area_code_zip
  check (area_code = '' or area_code ~ '^[0-9]{5}$');

create index profiles_area_code_prefix_idx
  on public.profiles (area_code text_pattern_ops);

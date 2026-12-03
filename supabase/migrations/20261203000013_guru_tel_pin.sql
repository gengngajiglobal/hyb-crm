-- Satu link untuk semua guru: log masuk App Laporan Guru dengan no. telefon (dari jadual guru) + PIN 4 digit.
-- Kali pertama guru set PIN sendiri. Admin boleh reset PIN dalam CRM (Guru > Akses laporan).
-- Selepas log masuk, telefon guru simpan token sesi (180 hari). Link peribadi ?k= lama masih sah.

-- ---------------------------------------------------------------- jadual
create table if not exists pin_guru (
  guru_id   text primary key references guru(id) on delete cascade,
  garam     text not null,
  hash_pin  text not null,
  dicipta   timestamptz not null default now()
);

create table if not exists sesi_guru (
  id        bigint generated always as identity primary key,
  guru_id   text not null references guru(id) on delete cascade,
  hash_kod  text not null,
  dicipta   timestamptz not null default now(),
  tamat     timestamptz not null,
  aktif     boolean not null default true
);
create index if not exists sesi_guru_hash on sesi_guru (hash_kod) where aktif;

do $$
declare t text;
begin
  foreach t in array array['pin_guru','sesi_guru'] loop
    execute format('alter table %I enable row level security', t);
    execute format('alter table %I force row level security', t);
    execute format('revoke all on %I from anon, authenticated', t);
  end loop;
end $$;

-- No. telefon Malaysia ke bentuk 01xxxxxxxx (buang ruang, sengkang, +60 / 60)
create or replace function _norm_tel(t text) returns text language sql immutable as $$
  select case when d ~ '^60' then '0' || substr(d, 3) when d ~ '^1' then '0' || d else d end
  from (select regexp_replace(coalesce(t, ''), '\D', '', 'g') d) x;
$$;

-- ---------------------------------------------------------------- semak kod (link lama ATAU token sesi)
create or replace function _guru_kod(k text, out g guru, out ralat text)
language plpgsql security definer set search_path = public as $$
declare kod text := lower(coalesce(k, '')); gid text;
begin
  if (select bil from had_cubaan where kunci = 'guru_gagal' and mula > now() - interval '15 minutes') >= 30 then
    ralat := 'Terlalu banyak cubaan. Cuba lagi dalam 15 minit.'; return;
  end if;
  if kod !~ '^[a-f0-9]{32}$' then
    ralat := 'Sila log masuk semula dengan no. telefon dan PIN.';
  else
    select guru_id into gid from akses_guru where hash_kod = _hash(kod) and aktif limit 1;
    if gid is null then
      select guru_id into gid from sesi_guru where hash_kod = _hash(kod) and aktif and tamat > now() limit 1;
    end if;
    if gid is null then ralat := 'Sesi tamat atau PIN dah direset. Sila log masuk semula.';
    else
      select * into g from guru where id = gid;
      if g.id is null then ralat := 'Rekod guru tidak dijumpai. Hubungi admin HYB.';
      elsif g.status not in ('Aktif','Latihan','Simpanan') then ralat := 'Akses laporan tidak aktif untuk akaun ini. Hubungi admin HYB.';
      end if;
    end if;
  end if;
  if ralat is not null then g := null; perform _had('guru_gagal', 1000000, 900); end if;
end $$;

-- ---------------------------------------------------------------- log masuk guru (anon)
-- Pulangkan {k, nama} bila berjaya, {pinBaru:true} bila guru belum ada PIN (minta ulang PIN), atau {ralat}.
-- Tiada raise selepas kiraan cubaan, supaya kiraan kekal.
create or replace function guru_masuk(tel text, pin text, ulang text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  t text := _norm_tel(tel); n int; g guru; pg pin_guru; kod text; garam text;
begin
  if not _had('guru_masuk', 300, 900) then
    return jsonb_build_object('ralat', 'Sistem sibuk. Cuba lagi dalam 15 minit.');
  end if;
  if (select bil from had_cubaan where kunci = 'tel_gagal' and mula > now() - interval '15 minutes') >= 60 then
    return jsonb_build_object('ralat', 'Terlalu banyak cubaan. Cuba lagi dalam 15 minit.');
  end if;
  if t !~ '^01\d{7,9}$' then
    return jsonb_build_object('ralat', 'Isi no. telefon yang betul, contoh 012-345 6789.');
  end if;
  if coalesce(pin, '') !~ '^\d{4}$' then
    return jsonb_build_object('ralat', 'PIN mesti 4 digit nombor.');
  end if;

  select count(*) into n from guru where _norm_tel(guru.tel) = t and status in ('Aktif','Latihan','Simpanan');
  if n = 0 then
    perform _had('tel_gagal', 1000000, 900);
    return jsonb_build_object('ralat', 'No. telefon ini tiada dalam senarai guru aktif HYB. Hubungi admin HYB.');
  elsif n > 1 then
    return jsonb_build_object('ralat', 'No. telefon ini didaftar untuk lebih daripada seorang guru. Hubungi admin HYB.');
  end if;
  select * into g from guru where _norm_tel(guru.tel) = t and status in ('Aktif','Latihan','Simpanan');

  if (select bil from had_cubaan where kunci = 'pin_' || g.id and mula > now() - interval '15 minutes') >= 5 then
    return jsonb_build_object('ralat', 'PIN salah terlalu banyak kali. Cuba lagi dalam 15 minit, atau minta admin HYB reset PIN.');
  end if;

  select * into pg from pin_guru where guru_id = g.id;
  if pg.guru_id is null then
    -- Kali pertama: guru set PIN sendiri
    if pin ~ '^(\d)\1{3}$' or pin in ('1234', '4321', '0123') then
      return jsonb_build_object('ralat', 'PIN terlalu mudah diteka. Pilih 4 digit lain.');
    end if;
    if ulang is null then return jsonb_build_object('pinBaru', true); end if;
    if ulang <> pin then return jsonb_build_object('ralat', 'PIN tidak sama. Taip semula.'); end if;
    garam := replace(gen_random_uuid()::text, '-', '');
    insert into pin_guru (guru_id, garam, hash_pin) values (g.id, garam, _hash(garam || pin))
      on conflict (guru_id) do nothing;
    if not found then return jsonb_build_object('ralat', 'PIN baru sahaja diset. Log masuk semula.'); end if;
    insert into log (masa, jenis, ref, interaksi, oleh)
      values (now(), 'Guru', g.id, 'PIN App Laporan Guru diset oleh guru (log masuk kali pertama)', 'App guru');
  elsif pg.hash_pin <> _hash(pg.garam || pin) then
    perform _had('pin_' || g.id, 1000000, 900);
    perform _had('tel_gagal', 1000000, 900);
    return jsonb_build_object('ralat', 'PIN salah. Kalau lupa, minta admin HYB reset PIN.');
  end if;

  delete from had_cubaan where kunci = 'pin_' || g.id;
  kod := replace(gen_random_uuid()::text, '-', '');
  insert into sesi_guru (guru_id, hash_kod, tamat) values (g.id, _hash(kod), now() + interval '180 days');
  return jsonb_build_object('k', kod, 'nama', btrim(coalesce(nullif(g.gelaran, '') || ' ', '') || g.nama));
end $$;

create or replace function guru_keluar(k text) returns jsonb
language sql security definer set search_path = public as $$
  update sesi_guru set aktif = false where hash_kod = _hash(lower(coalesce(k, ''))) and aktif;
  select jsonb_build_object('ok', true);
$$;

-- ---------------------------------------------------------------- CRM: status & reset PIN
create or replace function status_pin_guru() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare u akses_crm := _penulis(); url text;
begin
  select url_app_guru into url from tetapan where id = 1;
  return jsonb_build_object(
    'url', coalesce(url, ''),
    'pin', (select coalesce(jsonb_object_agg(guru_id, _m(dicipta)), '{}'::jsonb) from pin_guru),
    'sesi', (select coalesce(jsonb_object_agg(guru_id, n), '{}'::jsonb)
             from (select guru_id, count(*) n from sesi_guru where aktif and tamat > now() group by guru_id) s));
end $$;

-- p = {id}
create or replace function reset_pin_guru(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u akses_crm := _penulis(); gid text := p->>'id'; n int;
begin
  if not exists (select 1 from guru where id = gid) then raise exception 'Guru % tidak dijumpai.', gid; end if;
  delete from pin_guru where guru_id = gid;
  get diagnostics n = row_count;
  update sesi_guru set aktif = false where guru_id = gid and aktif;
  delete from had_cubaan where kunci = 'pin_' || gid;
  perform _log(u, 'Guru', gid, 'PIN App Laporan Guru direset (guru set PIN baru bila log masuk)');
  return jsonb_build_object('ok', true, 'id', gid,
    'mesej', case when n > 0 then 'PIN ' || gid || ' direset. Guru set PIN baru bila log masuk.' else 'Guru ' || gid || ' belum ada PIN. Sesi lama (jika ada) ditutup.' end);
end $$;

-- ---------------------------------------------------------------- hak akses
do $$
begin
  execute 'revoke all on function _norm_tel(text) from public, anon, authenticated';
  execute 'revoke all on function _guru_kod(text) from public, anon, authenticated';
  execute 'revoke all on function guru_masuk(text, text, text) from public';
  execute 'revoke all on function guru_keluar(text) from public';
  execute 'grant execute on function guru_masuk(text, text, text), guru_keluar(text) to anon, authenticated';
  execute 'revoke all on function status_pin_guru() from public, anon';
  execute 'revoke all on function reset_pin_guru(jsonb) from public, anon';
  execute 'grant execute on function status_pin_guru(), reset_pin_guru(jsonb) to authenticated';
end $$;

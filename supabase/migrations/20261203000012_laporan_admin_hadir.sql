-- 03/12/2026: (1) Laporan kelas yang admin isi bagi pihak guru kini boleh tanda kehadiran ikut nama pelajar
--                 (sebelum ini hanya bilangan hadir). Kehadiran disimpan dalam table kehadiran, sama seperti app guru.
--             (2) App Laporan Guru: setiap tempat bawa laporan terakhir (tarikh, guru, bilangan hadir, topik).
--                 Tiada data pelajar atau nombor telefon dalam medan ini.

-- ---------------------------------------------------------------- Laporan kelas (CRM)
-- p = {tarikh, tempatId, guru, hadir, topik, isu, hadirId[]?, lihatId[]?}
-- Jika hadirId dihantar dan tempat ada pelajar Aktif: bilangan hadir dikira dari senarai, kehadiran ditulis.
create or replace function simpan_laporan(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  u akses_crm := _penulis(); d date := _tarikh(p->>'tarikh'); h numeric := _nombor(p->'hadir');
  tp text := _teks(p->>'topik', 500); gr text := _teks(p->>'guru', 80); isu text := _teks(p->>'isu', 500);
  t tempat; senarai text[]; hadir_id text[]; lihat text[]; ikut_nama boolean := jsonb_typeof(p->'hadirId') = 'array';
begin
  if d is null then raise exception 'Tarikh kelas wajib diisi.'; end if;
  if d > _hari_ini() then raise exception 'Tarikh kelas tidak boleh pada masa depan.'; end if;
  select * into t from tempat where id = p->>'tempatId';
  if t.id is null then raise exception 'ID tempat tidak wujud.'; end if;
  if tp = '' then raise exception 'Aktiviti / topik wajib diisi.'; end if;

  perform pg_advisory_xact_lock(hashtext('hyb_laporan_guru'));
  if exists (select 1 from laporan_kelas where tempat_id = t.id and tarikh = d) then
    raise exception 'Laporan untuk % pada % dah ada. Semak menu Laporan.', t.nama, to_char(d, 'DD/MM/YYYY');
  end if;
  select coalesce(array_agg(id), '{}') into senarai from pelajar where tempat_id = t.id and status = 'Aktif';

  if ikut_nama and coalesce(array_length(senarai, 1), 0) > 0 then
    select coalesce(array_agg(x), '{}') into hadir_id from jsonb_array_elements_text(p->'hadirId') x;
    if exists (select 1 from unnest(hadir_id) x where not x = any(senarai)) then
      raise exception 'Senarai pelajar dah berubah. Tutup borang dan muat semula CRM.';
    end if;
    if jsonb_typeof(p->'lihatId') = 'array' then
      select coalesce(array_agg(x), '{}') into lihat from jsonb_array_elements_text(p->'lihatId') x;
      if exists (select 1 from unnest(senarai) s where not s = any(lihat)) then
        raise exception 'Ada pelajar baru di tempat ini. Tutup borang, muat semula CRM dan isi semula.';
      end if;
    end if;
    h := coalesce(array_length(hadir_id, 1), 0);
  end if;
  if h is null or h < 0 or h > 200 or h <> trunc(h) then raise exception 'Bilangan hadir tidak sah.'; end if;

  insert into laporan_kelas (tarikh, tempat_id, guru, hadir, topik, isu, oleh)
  values (d, t.id, gr, h::int, tp, isu, _oleh(u));
  if ikut_nama and coalesce(array_length(senarai, 1), 0) > 0 then
    insert into kehadiran (tarikh, tempat_id, pelajar_id, nama_pelajar, status, guru, oleh)
      select d, t.id, pl.id, left(pl.nama, 100), case when pl.id = any(hadir_id) then 'Hadir' else 'Tidak hadir' end, gr, _oleh(u)
      from pelajar pl where pl.id = any(senarai);
  end if;
  perform _log(u, 'Guru', t.id, 'Laporan kelas ' || to_char(d, 'DD/MM/YYYY') || ' diisi melalui CRM' ||
    case when gr <> '' then ' bagi pihak ' || gr else '' end || ': ' || h::int ||
    case when ikut_nama and coalesce(array_length(senarai, 1), 0) > 0 then '/' || array_length(senarai, 1) else '' end || ' hadir');
  return jsonb_build_object('ok', true, 'id', t.id, 'mesej', 'Laporan kelas disimpan');
end $$;

-- ---------------------------------------------------------------- App Laporan Guru: laporan terakhir setiap tempat
create or replace function _guru_data(g guru) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  nama_g text := btrim(coalesce(nullif(g.gelaran, '') || ' ', '') || g.nama);
  hari text[] := array['Ahad','Isnin','Selasa','Rabu','Khamis','Jumaat','Sabtu'];
  mula date := (select mula_laporan from tetapan where id = 1);
  kini date := _hari_ini();
begin
  return (
    with aktif as (select tempat_id, count(*) n from pelajar where status = 'Aktif' group by tempat_id),
    saya as (
      select t.*, t.status in ('Kelas berjalan','Berisiko') jalan,
        array(select i - 1 from generate_subscripts(hari, 1) i where t.hari_masa ~* ('\m' || hari[i] || '\M')) hr
      from tempat t where t.status <> 'Tutup' and _norm_nama(t.guru) = _norm_nama(g.nama) and _norm_nama(g.nama) <> ''),
    belum as (
      select s.id tempat_id, d::date tarikh from saya s,
        generate_series(greatest(mula, coalesce(s.tarikh_mula, mula)), kini, interval '1 day') d
      where s.jalan and extract(dow from d)::int = any(s.hr)
        and not exists (select 1 from laporan_kelas l where l.tempat_id = s.id and l.tarikh = d::date)
      order by d desc limit 20),
    nama_guru as (
      select distinct on (_norm_nama(n)) btrim(n) n from (
        select coalesce(nullif(gelaran, '') || ' ', '') || nama n from guru where status in ('Aktif','Latihan','Simpanan')
        union all select guru from tempat) x
      where _norm_nama(n) <> '' order by _norm_nama(n), n)
    select jsonb_build_object(
      'guru', jsonb_build_object('nama', nama_g),
      'hariIni', _t(kini),
      'senaraiGuru', (select coalesce(jsonb_agg(n order by n), '[]'::jsonb) from nama_guru),
      'tempat', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'nama', t.nama, 'hariMasa', t.hari_masa, 'guru', t.guru,
                   'aktif', coalesce(a.n, 0), 'saya', t.id in (select id from saya),
                   'akhir', (select jsonb_build_object('tarikh', _t(l.tarikh), 'guru', l.guru, 'hadir', coalesce(to_jsonb(l.hadir), '""'::jsonb), 'topik', l.topik)
                             from laporan_kelas l where l.tempat_id = t.id order by l.tarikh desc, l.id desc limit 1))
                   order by (t.id in (select id from saya)) desc, t.nama), '[]'::jsonb)
                 from tempat t left join aktif a on a.tempat_id = t.id where t.status <> '' and t.status <> 'Tutup'),
      'belum', (select coalesce(jsonb_agg(jsonb_build_object('tempatId', tempat_id, 'tarikh', _t(tarikh)) order by tarikh desc), '[]'::jsonb) from belum),
      'laporan', (select coalesce(jsonb_agg(jsonb_build_object('tarikh', _t(l.tarikh), 'tempatId', l.tempat_id, 'guru', l.guru,
                    'hadir', coalesce(to_jsonb(l.hadir), '""'::jsonb), 'topik', l.topik, 'isu', l.isu) order by l.tarikh desc, l.id desc), '[]'::jsonb)
                  from (select * from laporan_kelas where tempat_id in (select id from saya) order by tarikh desc, id desc limit 10) l)
    ));
end $$;

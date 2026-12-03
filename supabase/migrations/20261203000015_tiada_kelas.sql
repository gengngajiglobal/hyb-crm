-- 03/12/2026: Sesi "tiada kelas" (cuti / kelas ditangguh / lain-lain).
-- Sebelum ini sesi yang dijadual tapi tak berjalan nampak sama dengan guru belum hantar laporan.
-- Admin kini boleh tanda sesi itu tiada kelas dari CRM. Kesannya:
--   * CRM: tak keluar dalam "Sesi dijadual tanpa laporan", "Laporan belum diterima", kalendar dan peringatan dashboard.
--   * App Laporan Guru: tak keluar sebagai "Kelas anda belum dilaporkan".
--   * Tak dikira untuk elaun mana-mana guru (sama seperti sebelum ini, sebab elaun ikut laporan).
-- Satu tempat + tarikh hanya boleh ada laporan ATAU tanda tiada kelas, bukan kedua-duanya.
-- Nota: crm_data() di bawah ialah salinan penuh dari migrasi 2 + kunci tiadaKelas. Kalau ubah crm_data lagi, salin dari fail ini.

create table if not exists tiada_kelas (
  tempat_id  text not null references tempat(id) on update cascade on delete cascade,
  tarikh     date not null,
  sebab      text not null default '' check (sebab in ('Cuti','Kelas ditangguh','Lain-lain')),
  catatan    text not null default '',
  oleh       text not null default '',
  dicipta    timestamptz not null default now(),
  primary key (tempat_id, tarikh)
);
alter table tiada_kelas enable row level security;
revoke all on table tiada_kelas from anon, authenticated;

-- p = {tempatId, tarikh, sebab, catatan}
create or replace function tanda_tiada_kelas(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  u akses_crm := _penulis(); d date := _tarikh(p->>'tarikh'); t tempat;
  sb text := coalesce(nullif(btrim(p->>'sebab'), ''), 'Cuti'); ct text := _teks(p->>'catatan', 300);
begin
  if d is null then raise exception 'Tarikh tidak sah.'; end if;
  if d > _hari_ini() + 120 then raise exception 'Tarikh terlalu jauh ke depan.'; end if;
  select * into t from tempat where id = p->>'tempatId';
  if t.id is null then raise exception 'ID tempat tidak wujud.'; end if;
  if sb not in ('Cuti','Kelas ditangguh','Lain-lain') then raise exception 'Sebab tidak sah.'; end if;
  perform pg_advisory_xact_lock(hashtext('hyb_laporan_guru'));
  if exists (select 1 from laporan_kelas where tempat_id = t.id and tarikh = d) then
    raise exception 'Laporan kelas untuk % pada % dah ada, jadi tak boleh tanda tiada kelas.', t.nama, to_char(d, 'DD/MM/YYYY');
  end if;
  insert into tiada_kelas (tempat_id, tarikh, sebab, catatan, oleh) values (t.id, d, sb, ct, _oleh(u))
  on conflict (tempat_id, tarikh) do update set sebab = excluded.sebab, catatan = excluded.catatan, oleh = excluded.oleh, dicipta = now();
  perform _log(u, 'Tempat', t.id, 'Tiada kelas ' || to_char(d, 'DD/MM/YYYY') || ' (' || sb || case when ct <> '' then ': ' || ct else '' end || ')');
  return jsonb_build_object('ok', true, 'id', t.id, 'mesej', t.nama || ' ' || to_char(d, 'DD/MM/YYYY') || ' ditanda tiada kelas');
end $$;

-- p = {tempatId, tarikh}
create or replace function buang_tiada_kelas(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare u akses_crm := _penulis(); d date := _tarikh(p->>'tarikh'); n int;
begin
  delete from tiada_kelas where tempat_id = p->>'tempatId' and tarikh = d;
  get diagnostics n = row_count;
  if n = 0 then raise exception 'Tanda tiada kelas ini tak dijumpai. Muat semula CRM.'; end if;
  perform _log(u, 'Tempat', p->>'tempatId', 'Tanda tiada kelas ' || to_char(d, 'DD/MM/YYYY') || ' dibuang');
  return jsonb_build_object('ok', true, 'id', p->>'tempatId', 'mesej', 'Sesi ' || to_char(d, 'DD/MM/YYYY') || ' kembali dijadual');
end $$;

-- Bila laporan masuk (CRM atau App Guru) untuk sesi yang ditanda tiada kelas, tanda itu dibuang: laporan menang.
create or replace function _laporan_buang_tiada() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from tiada_kelas where tempat_id = new.tempat_id and tarikh = new.tarikh;
  return new;
end $$;
revoke all on function _laporan_buang_tiada() from public, anon, authenticated;
drop trigger if exists laporan_buang_tiada on laporan_kelas;
create trigger laporan_buang_tiada after insert on laporan_kelas for each row execute function _laporan_buang_tiada();

revoke all on function tanda_tiada_kelas(jsonb) from public, anon;
grant execute on function tanda_tiada_kelas(jsonb) to authenticated;
revoke all on function buang_tiada_kelas(jsonb) from public, anon;
grant execute on function buang_tiada_kelas(jsonb) to authenticated;

-- ---------------------------------------------------------------- CRM: crm_data + tiadaKelas
create or replace function crm_data()
returns jsonb
language plpgsql stable security definer set search_path = public
as $$
declare
  u akses_crm;
  t tetapan;
  out jsonb;
  lihat boolean;
  boleh_link boolean;
begin
  u := pengguna_semasa();
  if u.emel is null then
    raise exception 'Tiada akses. Minta manager tambah emel anda dalam senarai akses CRM.' using errcode = '42501';
  end if;
  select * into t from tetapan where id = 1;
  lihat := u.peranan = 'Lihat';
  boleh_link := u.peranan in ('Manager','Ketua','Staf');

  out := jsonb_build_object(
    'user', jsonb_build_object('emel', u.emel, 'nama', u.nama, 'peranan', u.peranan, 'tempat', '[]'::jsonb),
    'dijana', to_char(now() at time zone 'Asia/Kuala_Lumpur', 'YYYY-MM-DD"T"HH24:MI:SS'),
    'tetapan', jsonb_build_object(
      'yuranStandard', t.yuran_standard, 'guru', t.guru, 'masjid', t.masjid, 'kapasiti', t.kapasiti,
      'minBuka', t.min_buka, 'sasaran', t.sasaran, 'target', t.target,
      'pulangModal', case when t.yuran_standard > 0 then ceil((t.guru + t.masjid) / t.yuran_standard) else 0 end,
      'yuranAwal', t.yuran_awal),
    'senarai', (select coalesce(jsonb_object_agg(jenis, v), '{}'::jsonb) from (
        select jenis, jsonb_agg(nilai order by susunan, nilai) v from senarai group by jenis) s),
    'bulanList', (select coalesce(jsonb_agg(nama order by susunan), '[]'::jsonb) from bulan_yuran),
    'bulanDipantau', t.bulan_dipantau,
    'ringkasan', '[]'::jsonb,
    'tempat', (select coalesce(jsonb_agg(jsonb_build_object(
        'baris', x.susunan, 'id', x.id, 'nama', x.nama, 'kawasan', x.kawasan, 'pic', x.pic, 'telPic', x.tel_pic,
        'guru', x.guru, 'telGuru', x.tel_guru, 'hariMasa', x.hari_masa, 'tarikhMula', _t(x.tarikh_mula),
        'status', x.status, 'owner', x.owner, 'tindakan', x.tindakan, 'tarikhTindakan', _t(x.tarikh_tindakan),
        'catatan', x.catatan, 'yuran', _n(x.yuran), 'kosKhas', _n(x.kos_khas), 'sheet', '{}'::jsonb)
        order by x.susunan, x.id), '[]'::jsonb) from tempat x),
    'pelajar', (select coalesce(jsonb_agg(jsonb_build_object(
        'baris', p.susunan, 'id', p.id, 'nama', p.nama, 'umur', coalesce(to_jsonb(p.umur), '""'::jsonb),
        'ibuBapa', p.ibu_bapa, 'tel', p.tel, 'tempatId', coalesce(p.tempat_id, ''),
        'tempatNama', coalesce(tp.nama, case when p.tempat_id is null then '' else 'ID tempat tak wujud' end),
        'tarikhDaftar', _t(p.tarikh_daftar), 'sumber', p.sumber, 'status', p.status,
        'tarikhBerhenti', _t(p.tarikh_berhenti), 'sebabBerhenti', p.sebab_berhenti, 'catatan', p.catatan,
        'yuran', (select coalesce(jsonb_object_agg(b.nama, coalesce(y.status, '')), '{}'::jsonb)
                  from bulan_yuran b left join yuran y on y.pelajar_id = p.id and y.bulan = b.nama))
        order by p.susunan, p.id), '[]'::jsonb)
        from pelajar p left join tempat tp on tp.id = p.tempat_id),
    'laporan', (select coalesce(jsonb_agg(jsonb_build_object(
        'tarikh', _t(l.tarikh), 'tempatId', l.tempat_id, 'tempatNama', coalesce(tp.nama, 'ID tempat tak wujud'),
        'guru', l.guru, 'hadir', coalesce(to_jsonb(l.hadir), '""'::jsonb), 'topik', l.topik, 'isu', l.isu, 'oleh', l.oleh)
        order by l.id), '[]'::jsonb)
        from (select * from laporan_kelas order by id desc limit 1000) l left join tempat tp on tp.id = l.tempat_id),
    'kehadiran', (select coalesce(jsonb_agg(jsonb_build_object(
        'tarikh', _t(k.tarikh), 'tempatId', k.tempat_id, 'pelajarId', k.pelajar_id, 'status', k.status)
        order by k.id), '[]'::jsonb)
        from (select * from kehadiran order by id desc limit 8000) k),
    'lokasi', (select coalesce(jsonb_object_agg(tempat_id, jsonb_build_object('lat', lat, 'lng', lng, 'sumber', sumber)), '{}'::jsonb) from lokasi),
    'guru', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', g.id, 'nama', g.nama, 'tel', g.tel, 'emel', g.emel, 'gelaran', g.gelaran, 'kawasan', g.kawasan,
        'status', g.status, 'sumber', g.sumber, 'tarikhMohon', _t(g.tarikh_mohon), 'tarikhTemuduga', _t(g.tarikh_temuduga),
        'tarikhMula', _t(g.tarikh_mula), 'kelayakan', g.kelayakan, 'catatan', g.catatan) order by g.id), '[]'::jsonb) from guru g),
    'aksesGuru', case when boleh_link then (select coalesce(jsonb_object_agg(guru_id, jsonb_build_object('dicipta', _m(dicipta), 'oleh', oleh)), '{}'::jsonb)
        from (select distinct on (guru_id) * from akses_guru where aktif order by guru_id, dicipta desc) a) else '{}'::jsonb end,
    'urlAppGuru', t.url_app_guru <> '',
    'statusGuru', '["Calon","Temuduga","Latihan","Aktif","Simpanan","Tidak diteruskan"]'::jsonb,
    'log', (select coalesce(jsonb_agg(jsonb_build_object(
        'tarikh', _m(g.masa), 'jenis', g.jenis, 'ref', g.ref, 'interaksi', g.interaksi, 'oleh', g.oleh,
        'tindakan', g.tindakan, 'tarikhTindakan', _t(g.tarikh_tindakan)) order by g.id), '[]'::jsonb)
        from (select * from log order by id desc limit 1000) g),
    'daftar', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', d.id, 'dihantar', _m(d.dihantar), 'status', d.status, 'tempatId', d.tempat_id, 'tempatNama', d.tempat_nama,
        'nama', d.nama, 'lahir', case when lihat then '' else _t(d.lahir) end, 'umur', coalesce(to_jsonb(d.umur), '""'::jsonb),
        'jantina', d.jantina, 'ibuBapa', d.ibu_bapa,
        'tel', case when lihat then '' else d.tel end, 'emel', case when lihat then '' else d.emel end,
        'kawasan', d.kawasan, 'kesihatan', case when lihat then '' else d.kesihatan end,
        'sumber', d.sumber, 'mesej', case when lihat then '' else d.mesej end, 'gambar', d.gambar, 'pdpa', d.pdpa,
        'kumpulan', d.kumpulan, 'pelajarId', d.pelajar_id, 'oleh', d.oleh, 'diproses', _m(d.diproses), 'catatan', d.catatan)
        order by d.dihantar), '[]'::jsonb)
        from (select * from pendaftaran order by dihantar desc limit 1500) d),
    'urlAppDaftar', t.url_app_daftar,
    'bayaran', (select coalesce(jsonb_agg(jsonb_build_object(
        'masa', _m(r.masa), 'pelajarId', r.ref_id, 'tempatId', r.tempat_id, 'bulan', r.bulan, 'status', r.status,
        'amaun', r.amaun, 'oleh', r.oleh, 'sumber', r.sumber) order by r.masa, r.id), '[]'::jsonb)
        from (select * from rekod_bayaran
              where masa >= now() - interval '400 days' and sumber <> 'Baki awal' and amaun <> 0
              order by masa desc, id desc limit 5000) r),
    'bayaranMula', coalesce(
        nullif((select _m(min(masa)) from rekod_bayaran where sumber = 'Baki awal'), ''),
        (select _m(min(masa)) from rekod_bayaran)),
    'penaja', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'nama', s.nama, 'tempatId', s.tempat_id, 'jenis', s.jenis, 'amaun', s.amaun, 'aktif', s.aktif, 'catatan', s.catatan)
        order by s.id), '[]'::jsonb) from penaja s),
    'sewa', jsonb_build_object(
      'tetapan', (select coalesce(jsonb_agg(jsonb_build_object(
          'tempatId', w.tempat_id, 'penerima', w.penerima, 'amaun', w.amaun, 'aktif', w.aktif, 'cara', w.cara, 'catatan', w.catatan)
          order by w.tempat_id), '[]'::jsonb) from sewa_masjid w),
      'rekod', (select coalesce(jsonb_agg(jsonb_build_object(
          'masa', _m(r.masa), 'tempatId', r.tempat_id, 'bulan', r.bulan, 'status', r.status, 'amaun', r.amaun,
          'resit', r.resit, 'cara', r.cara, 'rujukan', r.rujukan, 'oleh', r.oleh, 'catatan', r.catatan)
          order by r.id), '[]'::jsonb) from rekod_bayaran_masjid r)),
    'amaran', '[]'::jsonb,
    'importTerakhir', _m(t.import_terakhir)
  );
  -- 03/12/2026 (migrasi 15): sesi yang ditanda tiada kelas (cuti / tangguh). Rekod mengajar, laporan lewat dan kalendar abaikan sesi ini.
  out := out || jsonb_build_object('tiadaKelas', (select coalesce(jsonb_agg(jsonb_build_object(
      'tempatId', k.tempat_id, 'tarikh', _t(k.tarikh), 'sebab', k.sebab, 'catatan', k.catatan, 'oleh', k.oleh) order by k.tarikh, k.tempat_id), '[]'::jsonb)
      from tiada_kelas k where k.tarikh >= current_date - 400));
  return out;
end $$;

revoke all on function crm_data() from public, anon;
grant execute on function crm_data() to authenticated;

-- ---------------------------------------------------------------- App Laporan Guru: abaikan sesi tiada kelas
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
        and not exists (select 1 from tiada_kelas k where k.tempat_id = s.id and k.tarikh = d::date)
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

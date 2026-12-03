-- 03/12/2026: (1) Admin boleh betulkan guru / topik / isu pada laporan kelas yang dah dihantar (butang Edit dalam CRM).
--                 Laporan dikenal pasti ikut tempat + tarikh (satu laporan sahaja bagi setiap tempat+tarikh, sama seperti simpan_laporan).
--                 Guru dalam table kehadiran untuk sesi yang sama ikut ditukar, supaya rekod mengajar dan elaun dikira atas nama guru yang betul.
--                 Bilangan hadir / kehadiran pelajar TIDAK diubah di sini.
--             (2) Pembetulan sekali: laporan HQ GNG (HYB-T04) 21/11/2026 tersalah isi atas nama Ustazah Athirah,
--                 guru sebenar Ustaz Farish (HYB-G12, guru ganti). Hanya baris yang masih atas nama Athirah diubah.

-- p = {tempatId, tarikh, guruLama, guru, topik, isu}
create or replace function kemaskini_laporan(p jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  u akses_crm := _penulis(); d date := _tarikh(p->>'tarikh');
  gr text := _teks(p->>'guru', 80); v_tp text := _teks(p->>'topik', 500); v_isu text := _teks(p->>'isu', 500);
  l laporan_kelas; berubah text[] := '{}';
begin
  if d is null then raise exception 'Tarikh laporan tidak sah.'; end if;
  if gr = '' then raise exception 'Pilih guru yang mengajar.'; end if;
  if v_tp = '' then raise exception 'Aktiviti / topik wajib diisi.'; end if;

  perform pg_advisory_xact_lock(hashtext('hyb_laporan_guru'));
  select * into l from laporan_kelas where tempat_id = p->>'tempatId' and tarikh = d order by id limit 1 for update;
  if l.id is null then raise exception 'Laporan ini tak dijumpai. Muat semula CRM.'; end if;
  if p ? 'guruLama' and _norm_nama(l.guru) <> _norm_nama(p->>'guruLama') then
    raise exception 'Laporan ini baru diubah oleh orang lain (guru kini: %). Muat semula CRM.', l.guru;
  end if;

  if l.guru <> gr then berubah := berubah || ('guru ' || coalesce(nullif(l.guru, ''), '(kosong)') || ' → ' || gr); end if;
  if l.topik <> v_tp then berubah := berubah || 'topik'::text; end if;
  if l.isu <> v_isu then berubah := berubah || 'isu'::text; end if;
  if cardinality(berubah) = 0 then return jsonb_build_object('ok', true, 'id', l.tempat_id, 'mesej', 'Tiada perubahan'); end if;

  update laporan_kelas set guru = gr, topik = v_tp, isu = v_isu where id = l.id;
  update kehadiran set guru = gr where tempat_id = l.tempat_id and tarikh = l.tarikh;
  perform _log(u, 'Guru', l.tempat_id, 'Laporan kelas ' || to_char(d, 'DD/MM/YYYY') || ' diedit: ' || array_to_string(berubah, ', '));
  return jsonb_build_object('ok', true, 'id', l.tempat_id, 'mesej', 'Laporan ' || to_char(d, 'DD/MM/YYYY') || ' dikemas kini');
end $$;

revoke all on function kemaskini_laporan(jsonb) from public, anon;
grant execute on function kemaskini_laporan(jsonb) to authenticated;

-- ---------------------------------------------------------------- pembetulan sekali: HQ GNG 21/11/2026
do $$
declare n int;
begin
  update laporan_kelas set guru = 'Ustaz Farish'
   where tempat_id = 'HYB-T04' and tarikh = date '2026-11-21' and _norm_nama(guru) = 'athirah';
  get diagnostics n = row_count;
  if n > 0 then
    update kehadiran set guru = 'Ustaz Farish'
     where tempat_id = 'HYB-T04' and tarikh = date '2026-11-21' and _norm_nama(guru) = 'athirah';
    insert into log (masa, jenis, ref, interaksi, oleh)
    values (now(), 'Guru', 'HYB-T04', 'Laporan kelas 21/11/2026 dibetulkan: guru Ustazah Athirah → Ustaz Farish (guru ganti). Arahan Manager 03/12/2026.', 'Pembetulan data (migrasi 14)');
  end if;
  raise notice 'Pembetulan HQ GNG 21/11/2026: % laporan dikemas kini', n;
end $$;

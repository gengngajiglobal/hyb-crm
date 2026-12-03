-- 03/12/2026: Pembetulan sekali. Laporan Masjid Al-Hidayah Sentul Pasar (HYB-T08) 21/11/2026 tersalah atas nama Ustaz Farish.
-- Guru sebenar ialah guru tetap tempat itu, Ustaz Afiq (HYB-G03). Hanya baris yang masih atas nama Farish diubah (selamat dijalankan semula).
-- Laporan HQ GNG (HYB-T04) 21/11/2026 kekal atas nama Ustaz Farish (migrasi 14).
do $$
declare n int;
begin
  update laporan_kelas set guru = 'Ustaz Afiq'
   where tempat_id = 'HYB-T08' and tarikh = date '2026-11-21' and _norm_nama(guru) = 'farish';
  get diagnostics n = row_count;
  if n > 0 then
    update kehadiran set guru = 'Ustaz Afiq'
     where tempat_id = 'HYB-T08' and tarikh = date '2026-11-21' and _norm_nama(guru) = 'farish';
    insert into log (masa, jenis, ref, interaksi, oleh)
    values (now(), 'Guru', 'HYB-T08', 'Laporan kelas 21/11/2026 dibetulkan: guru Ustaz Farish → Ustaz Afiq. Arahan Manager 03/12/2026.', 'Pembetulan data (migrasi 15)');
  end if;
  raise notice 'Pembetulan HYB-T08 21/11/2026: % laporan dikemas kini', n;
end $$;

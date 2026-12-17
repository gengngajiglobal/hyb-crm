-- Pejabat AI GNG (repo gengngajiglobal/pejabat-ai): data untuk agent HYB yang berjalan melalui
-- Edge Function agent-api. Baca sahaja. Tiada nama, telefon atau data kesihatan pelajar dipulangkan;
-- hanya ID, status, tarikh dan amaun yang perlu untuk kira kutipan (sama dengan kira() dalam app.js).
-- Dipanggil dengan publishable key; rahsia disemak dengan hash SHA-256 (nilai rahsia tiada dalam repo).

create or replace function public.ai_semak_rahsia(p text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if p is null or encode(digest(p, 'sha256'), 'hex') <> '24f3fb2665fbcc5d63078c8f7d746ae95dc981d4c3b98f87ddd0bff0d3a32ce8' then
    raise exception 'tidak dibenarkan' using errcode = '42501';
  end if;
end $$;
revoke all on function public.ai_semak_rahsia(text) from public, anon, authenticated;

-- p_bulan: 'Yuran Nov 2026'; null = tetapan.bulan_dipantau
create or replace function public.ai_hyb_data(p_rahsia text, p_bulan text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare b text; hasil jsonb;
begin
  perform ai_semak_rahsia(p_rahsia);
  b := coalesce(nullif(trim(p_bulan), ''), (select bulan_dipantau from tetapan where id = 1));
  select jsonb_build_object(
    'masa', to_char(now() at time zone 'Asia/Kuala_Lumpur', 'DD/MM/YYYY HH24:MI'),
    'bulan', b,
    'bulan_ada', (select coalesce(jsonb_agg(nama order by susunan), '[]'::jsonb) from bulan_yuran),
    'tetapan', (select jsonb_build_object('target', target, 'yuran_standard', yuran_standard, 'bulan_dipantau', bulan_dipantau,
                                          'kapasiti', kapasiti, 'min_buka', min_buka) from tetapan where id = 1),
    'tempat', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'nama', nama, 'kawasan', kawasan, 'status', status,
                                          'yuran', yuran, 'tarikh_mula', tarikh_mula) order by id), '[]'::jsonb) from tempat),
    'pelajar', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'status', status, 'tempat_id', tempat_id,
                                          'tarikh_daftar', tarikh_daftar, 'tarikh_berhenti', tarikh_berhenti,
                                          'sebab_berhenti', left(sebab_berhenti, 80))), '[]'::jsonb) from pelajar),
    'yuran', (select coalesce(jsonb_agg(jsonb_build_object('pelajar_id', pelajar_id, 'status', status, 'dikemas', dikemas)), '[]'::jsonb)
              from yuran where bulan = b),
    'lejar', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'masa', masa, 'ref_id', ref_id, 'tempat_id', tempat_id,
                                        'bulan', bulan, 'amaun', amaun)), '[]'::jsonb)
              from rekod_bayaran where bulan in (b, 'Yuran pendaftaran') and amaun <> 0 and sumber <> 'Baki awal'),
    'penaja', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'tempat_id', tempat_id, 'aktif', aktif)), '[]'::jsonb) from penaja),
    'laporan_kelas_30_hari', (select coalesce(jsonb_agg(x), '[]'::jsonb) from (
        select tempat_id, count(*) bil_kelas, round(avg(hadir), 1) purata_hadir,
               count(*) filter (where coalesce(isu, '') <> '') bil_isu
        from laporan_kelas where tarikh >= (now() at time zone 'Asia/Kuala_Lumpur')::date - 30 group by tempat_id) x)
  ) into hasil;
  return hasil;
end $$;

revoke all on function public.ai_hyb_data(text, text) from public, authenticated;
grant execute on function public.ai_hyb_data(text, text) to anon, service_role;

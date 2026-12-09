-- =====================================================================
-- 96_hapus_data_demo.sql  -  Menghapus HANYA data demo dari 95_data_demo.sql (D-55)
--
-- Dihapus : program dengan penanda 'Data Demo' (beserta baris kebutuhannya), RAB Gabungan demo, RAB Gabungan
--           yang menjadi kosong karena isinya hanya program demo, saran yang diabaikan oleh demo, serta riwayat
--           revisi, notifikasi, dan catatan Log yang berkaitan dengan data demo.
-- TETAP   : PIN, divisi, kategori, pengaturan, dan program/RAB Gabungan yang dibuat orang (bukan demo).
--
-- Catatan: program yang DIBUAT SENDIRI saat mencoba web (bukan dari skrip demo) TIDAK ikut terhapus.
--          Bila semua isi database memang hanya data uji coba, pakai 97_reset_pengajuan.sql (semua pengajuan kosong, PIN tetap).
-- PENGAMAN: tidak melakukan apa pun sampai kata 'TIDAK' di baris "konfirmasi" diganti 'YA'.
-- =====================================================================

do $$
declare
  konfirmasi text := 'TIDAK';   -- <== ganti menjadi 'YA' untuk menghapus data demo
  v_old_prog text[];
  v_old_grp  text[];
  v_touched  bigint[];
  n_prog int; n_grp int;
begin
  if konfirmasi <> 'YA' then
    raise exception 'Belum dikonfirmasi. Ganti ''TIDAK'' menjadi ''YA'' di baris konfirmasi bila yakin ingin menghapus data demo.';
  end if;

  -- Program demo, termasuk yang sudah dihapus di skenario demo (dikenali dari Log)
  select coalesce(array_agg(distinct x.id), '{}') into v_old_prog
  from (select id::text as id from public.programs where created_by_name = 'Data Demo'
        union
        select entity_id from public.audit_log where actor_name = 'Data Demo' and entity_type = 'program' and entity_id is not null) x;
  select count(*) into n_prog from public.programs where created_by_name = 'Data Demo';

  if to_regclass('public.consolidation_groups') is not null then
    -- RAB Gabungan buatan orang yang berisi program demo: dihapus juga bila nanti kosong
    select coalesce(array_agg(distinct m.group_id), '{}') into v_touched
    from public.consolidation_members m join public.programs p on p.id = m.program_id
    where p.created_by_name = 'Data Demo';
    select coalesce(array_agg(id::text), '{}') into v_old_grp from public.consolidation_groups where note like 'Data demo%';
    if to_regclass('public.consolidation_dismissed') is not null then
      delete from public.consolidation_dismissed d
       where exists (select 1 from public.audit_log a where a.actor_name = 'Data Demo' and a.action = 'consolidation_dismiss'
                       and a.new_data ->> 'signature' = d.signature);
    end if;
    delete from public.consolidation_groups where note like 'Data demo%';
  end if;

  delete from public.programs where created_by_name = 'Data Demo';   -- baris kebutuhan ikut terhapus (cascade)

  if to_regclass('public.consolidation_groups') is not null then
    select v_old_grp || coalesce(array_agg(g.id::text), '{}') into v_old_grp
    from public.consolidation_groups g
    where g.id = any (v_touched) and not exists (select 1 from public.consolidation_members m where m.group_id = g.id);
    delete from public.consolidation_groups g
     where g.id = any (v_touched) and not exists (select 1 from public.consolidation_members m where m.group_id = g.id);
  end if;
  n_grp := coalesce(cardinality(v_old_grp), 0);

  delete from public.program_item_history where program_id::text = any (v_old_prog);
  delete from public.notifications where program_id::text = any (v_old_prog);
  delete from public.audit_log
   where actor_name = 'Data Demo'
      or (entity_type = 'program' and entity_id = any (v_old_prog))
      or (entity_type = 'consolidation' and entity_id = any (v_old_grp));
  delete from public.sessions where actor_name = 'Data Demo';

  raise notice 'Data demo dihapus: % program, % RAB Gabungan.', n_prog, n_grp;
end;
$$;

-- Hasil: kolom data_demo harus 0; PIN & kategori tetap ada
select (select count(*) from public.programs where created_by_name = 'Data Demo') as data_demo,
       (select count(*) from public.programs)                                     as program_tersisa,
       (select count(*) from public.divisions where pin_hash is not null)         as divisi_ber_pin,
       (select count(*) from public.program_categories)                           as kategori_program,
       (select count(*) from public.item_categories)                              as kategori_kebutuhan;

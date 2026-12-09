-- =====================================================================
-- tests/sql/run_all.sql  -  Uji otomatis keamanan (S), fungsi DB (D), dan rekonsiliasi Overview (O)
--
-- JALANKAN HANYA DI DATABASE UJI (lokal atau Supabase DEV) yang SUDAH berisi 99_test_seed.sql.
-- Skrip ini mengubah data (membuat/menghapus program uji, mengganti PIN ke nilai uji).
--
-- Lokal:  psql -U postgres -d anggaran_test -v ON_ERROR_STOP=1 -f tests/sql/run_all.sql
-- Hasil:  setiap tes mencetak "LULUS <ID>". Bila ada yang gagal, skrip berhenti dengan "GAGAL <ID>: ...".
-- =====================================================================

\set ON_ERROR_STOP 1
set client_min_messages = notice;

-- ---------- Alat bantu uji (schema "test", dihapus di akhir) ----------
drop schema if exists test cascade;
create schema test;
grant usage on schema test to anon;

create function test.ok(p_cond boolean, p_id text, p_detail text default '')
returns void language plpgsql as $$
begin
  if p_cond is distinct from true then
    raise exception 'GAGAL %: %', p_id, p_detail;
  end if;
  raise notice 'LULUS %', p_id;
end $$;

-- Jalankan p_sql; harus gagal dengan pesan yang diawali p_expected
create function test.expect_error(p_sql text, p_expected text, p_id text)
returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm like p_expected || '%' then
      raise notice 'LULUS % (%)', p_id, sqlerrm;
      return;
    end if;
    raise exception 'GAGAL %: error berbeda: % (diharapkan %)', p_id, sqlerrm, p_expected;
  end;
  raise exception 'GAGAL %: tidak ada error (diharapkan %)', p_id, p_expected;
end $$;

-- Harus ditolak karena tidak punya hak (permission denied)
create function test.expect_denied(p_sql text, p_id text)
returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when insufficient_privilege then
    raise notice 'LULUS %', p_id;
    return;
  end;
  raise exception 'GAGAL %: perintah berhasil padahal harus ditolak: %', p_id, p_sql;
end $$;

grant execute on all functions in schema test to anon;

-- Cadangkan PIN yang ada (dikembalikan di akhir), lalu pakai PIN uji sementara
drop table if exists _pin_backup;
drop table if exists _master_backup;
create temporary table _pin_backup as select id, pin_hash, pin_updated_at from divisions;
create temporary table _master_backup as select value from app_settings where key = 'finance_pin_hash';
-- PIN uji UNIK per divisi (login PIN langsung, D-38): HR-PD 100001, HR-EB 100002, HR-TA 100003, HR-OPS 100005, ...; Finance 999999
update divisions set pin_hash = extensions.crypt(lpad((100000 + sort_order)::text, 6, '0'), extensions.gen_salt('bf', 4));
insert into app_settings (key, value) values ('finance_pin_hash', extensions.crypt('999999', extensions.gen_salt('bf', 4)))
on conflict (key) do update set value = excluded.value;
delete from sessions;

-- =====================================================================
-- S: KEAMANAN (dijalankan sebagai "anon" = browser dengan anon key)
-- =====================================================================
set role anon;

-- S-01 / S-03: anon tidak bisa membaca tabel apa pun (termasuk pin_hash dan app_settings)
do $$
declare t text;
begin
  foreach t in array array['app_settings','division_groups','divisions','program_categories','item_categories',
                           'programs','program_items','sessions','login_attempts','audit_log'] loop
    perform test.expect_denied(format('select * from public.%I limit 1', t), 'S-01 baca ' || t);
  end loop;
  perform test.expect_denied('select pin_hash from public.divisions', 'S-03 pin_hash');
end $$;

-- S-02: anon tidak bisa menulis
select test.expect_denied($q$insert into public.programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (1,'Hack',1,1,'XX')$q$, 'S-02 insert programs');
select test.expect_denied($q$update public.divisions set name = 'x'$q$, 'S-02 update divisions');
select test.expect_denied($q$delete from public.app_settings$q$, 'S-02 delete app_settings');
select test.expect_denied($q$delete from public.programs$q$, 'S-02 delete programs');

-- Fungsi pembantu internal tidak bisa dipanggil browser
select test.expect_denied($q$select public._program_json(gen_random_uuid())$q$, 'S-04b _program_json');
select test.expect_denied($q$select public._require_session('x')$q$, 'S-04b _require_session');
select test.expect_denied($q$select public._overview(null::smallint, 10)$q$, 'S-04b _overview');
select test.expect_denied($q$select public._random_digits(6)$q$, 'S-04b _random_digits');
select test.expect_denied($q$select * from public._pin_owners('123456')$q$, 'S-04b _pin_owners (tidak bisa dipakai menebak PIN)');
select test.expect_denied($q$select public._new_unique_pins(1, false)$q$, 'S-04b _new_unique_pins');

-- S-05: tanpa token / token acak ditolak
select test.expect_error($q$select rpc_list_programs('', 'hr-pd')$q$, 'AUTH_REQUIRED', 'S-05 token kosong');
select test.expect_error($q$select rpc_list_programs(null, 'hr-pd')$q$, 'AUTH_REQUIRED', 'S-05 token null');
select test.expect_error($q$select rpc_list_programs(repeat('ab', 32), 'hr-pd')$q$, 'AUTH_EXPIRED', 'S-05 token acak');
select test.expect_error($q$select rpc_f_overview('tebakan')$q$, 'AUTH_EXPIRED', 'S-05 finance token acak');

-- Login PIN langsung (D-38): PIN menentukan akun
select test.ok((rpc_login_pin('000000', 'Penyusup') ->> 'error') = 'PIN_WRONG', 'S-login PIN salah');
select test.ok((rpc_login_pin('12345', null) ->> 'error') = 'PIN_WRONG', 'S-login PIN 5 digit ditolak');
select test.ok((rpc_login_pin('1000011', null) ->> 'error') = 'PIN_WRONG', 'S-login PIN 7 digit ditolak');
select test.ok((rpc_login_pin('100002', null) -> 'division' ->> 'code') = 'hr-eb', 'D-38 PIN HR-EB langsung masuk ke HR-EB');
select test.ok((rpc_login_pin('100012', null) -> 'division' ->> 'code') = 'physiotherapist', 'D-38 PIN Physiotherapist langsung masuk ke Physiotherapist');
select test.ok((rpc_login_pin('999999', null) ->> 'role') = 'finance', 'D-38 PIN Finance (6 digit) masuk sebagai Finance');
select set_config('test.tok_pd', rpc_login_pin('100001', 'Tester PD') ->> 'token', false);
select set_config('test.tok_eb', rpc_login_pin('100002', 'Tester EB') ->> 'token', false);
select set_config('test.tok_ta', rpc_login_pin('100003', 'Tester TA') ->> 'token', false);
select set_config('test.tok_fin', rpc_login_pin('999999', 'Tester Finance') ->> 'token', false);
select test.ok(length(current_setting('test.tok_pd')) = 64, 'S-login token 64 hex');
-- Login lama per divisi tetap berfungsi (cadangan bila web dikembalikan ke versi sebelumnya)
select test.ok((rpc_login('hr-pd', '100001', null) ->> 'ok')::boolean, 'Kompatibilitas rpc_login lama');
select test.ok((rpc_login('hr-pd', '100002', null) ->> 'error') = 'PIN_WRONG', 'Kompatibilitas rpc_login: PIN divisi lain ditolak');

-- D-28: tidak ada lockout. 5x salah lalu PIN benar tetap bisa masuk.
do $$
begin
  for i in 1..5 loop
    perform rpc_login_pin('999998', null);
  end loop;
  perform test.ok((rpc_login_pin('100005', null) -> 'division' ->> 'code') = 'hr-ops', 'S-08 (D-28) tanpa lockout: PIN benar tetap diterima');
end $$;

-- S-06: isolasi antar divisi
do $$
declare
  v_eb_prog text := (select (p ->> 'id') from jsonb_array_elements(
                      rpc_list_programs(current_setting('test.tok_eb'), 'hr-eb') -> 'programs') p limit 1);
begin
  perform test.ok(v_eb_prog is not null, 'S-06 persiapan: HR-EB punya program');
  perform test.expect_error(format('select rpc_get_program(%L, %L)', current_setting('test.tok_pd'), v_eb_prog), 'NOT_FOUND', 'S-06 baca program divisi lain');
  perform test.expect_error(format('select rpc_list_programs(%L, %L)', current_setting('test.tok_pd'), 'hr-eb'), 'FORBIDDEN', 'S-06 daftar divisi lain');
  perform test.expect_error(format('select rpc_overview_division(%L, %L)', current_setting('test.tok_pd'), 'hr-eb'), 'FORBIDDEN', 'S-06 overview divisi lain');
  perform test.expect_error(format('select rpc_delete_program(%L, %L, null)', current_setting('test.tok_pd'), v_eb_prog), 'NOT_FOUND', 'S-06 hapus program divisi lain');
  perform test.expect_error(format($f$select rpc_save_program(%L, jsonb_build_object('id', %L, 'nama_program', 'Ambil alih', 'program_category_id', 1, 'periode_bulan', 1, 'pic_nama', 'XX', 'items', '[]'::jsonb))$f$,
                            current_setting('test.tok_pd'), v_eb_prog), 'NOT_FOUND', 'S-06 edit program divisi lain');
  -- Tanpa kode divisi: sesi divisi tetap hanya melihat miliknya
  perform test.ok((rpc_list_programs(current_setting('test.tok_pd'), null) -> 'division' ->> 'code') = 'hr-pd', 'S-06 tanpa kode = divisi sendiri');
end $$;

-- S-07: token divisi tidak bisa memakai fungsi finance
select test.expect_error(format('select rpc_f_overview(%L)', current_setting('test.tok_pd')), 'FORBIDDEN', 'S-07 rpc_f_overview');
select test.expect_error(format('select rpc_f_overview_detail(%L)', current_setting('test.tok_pd')), 'FORBIDDEN', 'D-42 sesi divisi tidak bisa membuka rincian Overview Finance');
select test.expect_error($q$select rpc_f_overview_detail('tebakan')$q$, 'AUTH_EXPIRED', 'D-42 token acak ditolak');
select test.expect_error(format('select rpc_f_set_division_pin(%L, 1, %L)', current_setting('test.tok_pd'), '222222'), 'FORBIDDEN', 'S-07 rpc_f_set_division_pin');
select test.expect_error(format('select rpc_f_export(%L, %L)', current_setting('test.tok_pd'), '{}'), 'FORBIDDEN', 'S-07 rpc_f_export');
select test.expect_error(format('select rpc_f_audit_log(%L, %L)', current_setting('test.tok_pd'), '{}'), 'FORBIDDEN', 'S-07 rpc_f_audit_log');

-- S-09: SQL injection tersimpan sebagai teks biasa
do $$
declare v jsonb;
begin
  v := rpc_save_program(current_setting('test.tok_pd'), jsonb_build_object(
         'nama_program', $s$'; drop table programs;--$s$, 'program_category_id', 1, 'periode_bulan', 2,
         'pic_nama', $s$Robert'); --$s$, 'items', '[]'::jsonb, 'submit', false));
  perform test.ok(v ->> 'nama_program' = $s$'; drop table programs;--$s$, 'S-09 nama berisi SQL tersimpan sebagai teks');
  perform test.ok((rpc_login_pin($s$' or '1'='1$s$, null) ->> 'error') = 'PIN_WRONG', 'S-09 PIN berisi SQL ditolak');
  perform rpc_delete_program(current_setting('test.tok_pd'), v ->> 'id', null);
end $$;

-- =====================================================================
-- D: FUNGSI DATABASE
-- =====================================================================

-- D-01: validasi panjang/rentang
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"AB","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:nama_program', 'D-01 nama 2 huruf');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":13,"pic_nama":"Budi","items":[]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:periode_bulan', 'D-01 bulan 13');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":1,"pic_nama":"B","items":[]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:pic_nama', 'D-01 PIC 1 huruf');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":999,"periode_bulan":1,"pic_nama":"Budi","items":[]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:program_category_id', 'D-01 kategori tidak ada');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[{"uraian":"Kopi","item_category_id":2,"qty":0,"satuan":"pcs","harga_satuan":1000}]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:items.1.qty', 'D-01 qty 0');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[{"uraian":"Kopi","item_category_id":2,"qty":1,"satuan":"pcs","harga_satuan":-5}]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:items.1.harga_satuan', 'D-01 harga negatif');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[{"uraian":"Kopi","qty":100001}]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:items.1.qty', 'D-01 (T-02) qty > 100.000');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[{"uraian":"Kopi","qty":1.255}]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:items.1.qty', 'D-01 qty 3 desimal');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[{"uraian":"Kopi","qty":"abc"}]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:items.1.qty', 'D-01 qty bukan angka');
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program A","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[{"uraian":"Kopi","harga_satuan":1000000000001}]}')$f$, current_setting('test.tok_pd')), 'VALIDATION:items.1.harga_satuan', 'D-01 harga > 1 triliun');

-- D-02: submit tanpa baris
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program Kosong","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[],"submit":true}')$f$, current_setting('test.tok_pd')), 'VALIDATION:items', 'D-02 submit tanpa baris');

-- D-03, D-04, D-06, T-01, D-30, D-11, D-07: satu alur program
do $$
declare
  tok  text := current_setting('test.tok_pd');
  v    jsonb;
  v2   jsonb;
  vid  text;
  n_before int;
begin
  -- T-01: draft boleh berisi baris belum lengkap (uraian kosong, tanpa kategori)
  v := rpc_save_program(tok, jsonb_build_object(
         'nama_program', 'Gathering Uji Alur', 'program_category_id', 1, 'periode_bulan', 3, 'pic_nama', 'Budi',
         'submit', false,
         'items', jsonb_build_array(
            jsonb_build_object('uraian', '', 'qty', 2, 'harga_satuan', 1000),
            jsonb_build_object('uraian', 'Sewa aula', 'item_category_id', null, 'qty', 1, 'satuan', 'hari', 'harga_satuan', 5000000),
            jsonb_build_object())));
  vid := v ->> 'id';
  perform test.ok(v ->> 'status' = 'draft' and jsonb_array_length(v -> 'items') = 2, 'T-01 draft dengan baris belum lengkap tersimpan (baris kosong dibuang)');
  perform test.ok(v ->> 'tanggal_pengajuan' is null, 'D-07a draft belum punya tanggal pengajuan');

  -- D-03: submit dengan baris tanpa kategori ditolak, status tidak berubah
  perform test.expect_error(format('select rpc_save_program(%L, %L::jsonb)', tok, jsonb_build_object(
      'id', vid, 'expected_updated_at', v ->> 'updated_at', 'submit', true,
      'nama_program', 'Gathering Uji Alur', 'program_category_id', 1, 'periode_bulan', 3, 'pic_nama', 'Budi',
      'items', jsonb_build_array(jsonb_build_object('uraian', 'Sewa aula', 'qty', 1, 'satuan', 'hari', 'harga_satuan', 5000000)))),
    'VALIDATION:items.1.item_category_id', 'D-03 submit baris tanpa kategori');
  perform test.ok((rpc_get_program(tok, vid) ->> 'status') = 'draft', 'D-03 status tetap draft');

  -- D-04 + D-06: subtotal dihitung DB; total/subtotal palsu dari klien diabaikan; submit berhasil
  v := rpc_save_program(tok, jsonb_build_object(
      'id', vid, 'expected_updated_at', v ->> 'updated_at', 'submit', true, 'total', 999,
      'nama_program', 'Gathering Uji Alur', 'program_category_id', 1, 'periode_bulan', 3, 'pic_nama', 'Budi',
      'items', jsonb_build_array(
         jsonb_build_object('uraian', 'Snack peserta', 'item_category_id', 2, 'qty', 2.5, 'satuan', 'paket', 'harga_satuan', 100000, 'subtotal', 1),
         jsonb_build_object('uraian', 'Sewa aula', 'item_category_id', 8, 'qty', 1, 'satuan', 'hari', 'harga_satuan', 5000000))));
  perform test.ok((v -> 'items' -> 0 ->> 'subtotal')::bigint = 250000, 'D-04 subtotal 2,5 x 100.000 = 250.000');
  perform test.ok((v ->> 'total')::bigint = 5250000, 'D-06 total dihitung ulang (bukan 999)');
  perform test.ok(v ->> 'status' = 'diajukan', 'F-07 submit -> Diajukan');
  perform test.ok((v ->> 'tanggal_pengajuan')::date = (now() at time zone 'Asia/Jakarta')::date, 'D-05 tanggal pengajuan = hari ini WIB');

  -- D-30 + F-12: edit program Diajukan; status & tanggal tetap; draft tidak bisa
  v2 := rpc_save_program(tok, jsonb_build_object(
      'id', vid, 'expected_updated_at', v ->> 'updated_at', 'submit', false,
      'nama_program', 'Gathering Uji Alur (revisi)', 'program_category_id', 1, 'periode_bulan', 3, 'pic_nama', 'Budi',
      'items', v -> 'items'));
  perform test.ok(v2 ->> 'status' = 'diajukan' and v2 ->> 'tanggal_pengajuan' = v ->> 'tanggal_pengajuan', 'D-30 edit Diajukan: status & tanggal pengajuan tetap');
  perform test.expect_error(format('select rpc_save_program(%L, %L::jsonb)', tok, jsonb_build_object(
      'id', vid, 'expected_updated_at', v2 ->> 'updated_at', 'submit', false,
      'nama_program', 'Gathering Uji Alur (revisi)', 'program_category_id', 1, 'periode_bulan', 3, 'pic_nama', 'Budi',
      'items', jsonb_build_array(jsonb_build_object('uraian', 'Belum lengkap')))),
    'VALIDATION:items.1', 'D-30 program Diajukan tetap divalidasi penuh');

  -- D-11: simpan dengan expected_updated_at lama -> CONFLICT
  perform test.expect_error(format('select rpc_save_program(%L, %L::jsonb)', tok, jsonb_build_object(
      'id', vid, 'expected_updated_at', v ->> 'updated_at', 'submit', false,
      'nama_program', 'Tab lain', 'program_category_id', 1, 'periode_bulan', 3, 'pic_nama', 'Budi', 'items', v -> 'items')),
    'CONFLICT', 'D-11 optimistic locking');

  -- D-08: atomik - payload dengan baris invalid di tengah tidak menyimpan apa pun
  n_before := jsonb_array_length(rpc_list_programs(tok, null) -> 'programs');
  perform test.expect_error(format('select rpc_save_program(%L, %L::jsonb)', tok, jsonb_build_object(
      'nama_program', 'Program Atomik', 'program_category_id', 1, 'periode_bulan', 4, 'pic_nama', 'Budi', 'submit', true,
      'items', jsonb_build_array(
         jsonb_build_object('uraian', 'Baris satu', 'item_category_id', 1, 'qty', 1, 'satuan', 'pcs', 'harga_satuan', 1000),
         jsonb_build_object('uraian', 'Baris dua', 'item_category_id', 1, 'qty', -1, 'satuan', 'pcs', 'harga_satuan', 1000),
         jsonb_build_object('uraian', 'Baris tiga', 'item_category_id', 1, 'qty', 1, 'satuan', 'pcs', 'harga_satuan', 1000)))),
    'VALIDATION:items.2.qty', 'D-08 baris invalid di tengah');
  perform test.ok(jsonb_array_length(rpc_list_programs(tok, null) -> 'programs') = n_before, 'D-08 tidak ada yang tersimpan setengah');
  perform set_config('test.prog_alur', vid, false);
end $$;

-- D-10: alert program mirip
select test.ok(jsonb_array_length(rpc_check_similar(current_setting('test.tok_ta'), 'Job Fair Kampus Fisioterapi 2027', 3, null)) >= 1, 'D-10 "Job Fair Kampus Fisioterapi 2027" mirip "Job Fair Kampus Fisioterapi"');
select test.ok((rpc_check_similar(current_setting('test.tok_ta'), 'Job Fair Kampus Fisioterapi 2027', 3, null) -> 0 ->> 'same_month')::boolean, 'D-10 bulan sama ditandai');
select test.ok(jsonb_array_length(rpc_check_similar(current_setting('test.tok_ta'), 'Pengadaan Laptop Kantor', 1, null)) = 0, 'D-10 nama jauh berbeda tidak terdeteksi');
select test.ok(jsonb_array_length(rpc_check_similar(current_setting('test.tok_pd'), 'Job Fair Kampus Fisioterapi', 3, null)) = 0, 'D-10 tidak membocorkan nama program divisi lain');

-- D-32: Finance tidak bisa menambah/mengedit program, tetapi bisa melihat
select test.expect_error(format($f$select rpc_save_program(%L, '{"nama_program":"Program Finance","program_category_id":1,"periode_bulan":1,"pic_nama":"Budi","items":[]}')$f$, current_setting('test.tok_fin')), 'FORBIDDEN', 'D-32 Finance tidak bisa membuat program');
select test.ok((rpc_get_program(current_setting('test.tok_fin'), current_setting('test.prog_alur')) ->> 'division_code') = 'hr-pd', 'D-32 Finance bisa melihat program divisi');
select test.ok((rpc_list_programs(current_setting('test.tok_fin'), 'hr-pd') ->> 'read_only')::boolean, 'D-32 Finance di area divisi = read_only');

-- D-09: kategori nonaktif tidak bisa dipakai untuk baris baru; data lama tetap bisa disimpan
do $$
declare
  fin  text := current_setting('test.tok_fin');
  tok  text := current_setting('test.tok_pd');
  vid  text := current_setting('test.prog_alur');
  v    jsonb := rpc_get_program(tok, vid);
  v_cat int := (v -> 'items' -> 1 ->> 'item_category_id')::int;
  v_cat_name text := v -> 'items' -> 1 ->> 'item_category_name';
begin
  perform rpc_f_upsert_category(fin, 'item', v_cat, null, false);  -- nonaktifkan kategori yang dipakai program ini
  perform test.ok(not exists (select 1 from jsonb_array_elements(rpc_get_master() -> 'item_categories') c
                              where (c ->> 'id')::int = v_cat and (c ->> 'is_active')::boolean), 'D-09 kategori nonaktif ditandai di master');
  v := rpc_save_program(tok, jsonb_build_object('id', vid, 'expected_updated_at', v ->> 'updated_at', 'submit', false,
         'nama_program', v ->> 'nama_program', 'program_category_id', 1, 'periode_bulan', 3, 'pic_nama', 'Budi', 'items', v -> 'items'));
  perform test.ok((v -> 'items' -> 1 ->> 'item_category_name') = v_cat_name, 'D-09 data lama dengan kategori nonaktif tetap tampil & bisa disimpan');
  perform test.expect_error(format('select rpc_save_program(%L, %L::jsonb)', tok, jsonb_build_object(
      'nama_program', 'Program Baru Kategori Nonaktif', 'program_category_id', 1, 'periode_bulan', 5, 'pic_nama', 'Budi',
      'items', jsonb_build_array(jsonb_build_object('uraian', 'Sewa', 'item_category_id', v_cat)))),
    'VALIDATION:items.1.item_category_id', 'D-09 kategori nonaktif ditolak untuk baris baru');
  perform rpc_f_upsert_category(fin, 'item', v_cat, null, true);
end $$;

-- Kategori: tidak ada "Lain-lain", tidak ada duplikat (D-14, D-31)
select test.expect_error(format('select rpc_f_upsert_category(%L, %L, null, %L, true)', current_setting('test.tok_fin'), 'item', 'Lain-lain'), 'VALIDATION:name', 'D-14 kategori "Lain-lain" ditolak');
select test.expect_error(format('select rpc_f_upsert_category(%L, %L, null, %L, true)', current_setting('test.tok_fin'), 'program', 'lainnya'), 'VALIDATION:name', 'D-14 kategori "lainnya" ditolak');
select test.expect_error(format('select rpc_f_upsert_category(%L, %L, null, %L, true)', current_setting('test.tok_fin'), 'item', 'konsumsi'), 'VALIDATION:name', 'D-31 nama kategori kembar ditolak');
select test.ok((rpc_f_upsert_category(current_setting('test.tok_fin'), 'program', 2, 'Nama Baru', true) ->> 'name') = 'Training', 'D-31 ganti nama kategori tidak mungkin');

-- D-07 + F-13 + F-14: hapus (divisi tanpa alasan, finance wajib alasan) + snapshot log
select test.expect_error(format('select rpc_delete_program(%L, %L, %L)', current_setting('test.tok_fin'), current_setting('test.prog_alur'), 'pendek'), 'VALIDATION:reason', 'F-14 hapus Finance alasan < 10 karakter ditolak');
select test.ok((rpc_delete_program(current_setting('test.tok_fin'), current_setting('test.prog_alur'), 'Duplikat dengan program lain') ->> 'ok')::boolean, 'F-14 hapus Finance dengan alasan berhasil');
select test.expect_error(format('select rpc_get_program(%L, %L)', current_setting('test.tok_pd'), current_setting('test.prog_alur')), 'NOT_FOUND', 'D-07 program terhapus tidak bisa dibuka');
do $$
declare
  v_log jsonb := (select l from jsonb_array_elements(rpc_f_audit_log(current_setting('test.tok_fin'), '{"action":"delete"}')) l
                  where l ->> 'entity_id' = current_setting('test.prog_alur') limit 1);
begin
  perform test.ok(v_log is not null and v_log ->> 'reason' = 'Duplikat dengan program lain', 'D-07 log delete berisi alasan');
  perform test.ok(jsonb_array_length(v_log -> 'old_data' -> 'items') = 2 and v_log -> 'old_data' ->> 'nama_program' is not null, 'D-07 snapshot header + semua baris di log');
  perform test.ok(v_log ->> 'actor_role' = 'finance', 'F-24 log mencatat aktor finance');
end $$;

-- F-22 + S-13: atur PIN divisi mencabut sesi lama
select test.ok((rpc_f_set_division_pin(current_setting('test.tok_fin'), (select (d ->> 'id')::int from jsonb_array_elements(rpc_f_list_divisions(current_setting('test.tok_fin'))) d where d ->> 'code' = 'hr-pd'), '654321') ->> 'ok')::boolean, 'F-22 atur PIN divisi');
select test.expect_error(format('select rpc_list_programs(%L, null)', current_setting('test.tok_pd')), 'AUTH_EXPIRED', 'S-13 token lama ditolak setelah PIN diganti');
select test.ok((rpc_login_pin('100001', null) ->> 'error') = 'PIN_WRONG', 'F-22 PIN lama tidak berlaku');
select test.ok((rpc_login_pin('654321', null) -> 'division' ->> 'code') = 'hr-pd', 'F-22 PIN baru berlaku (masuk ke HR-PD)');
select test.expect_error(format('select rpc_f_set_division_pin(%L, 1, %L)', current_setting('test.tok_fin'), '12345'), 'VALIDATION:pin', 'F-22 PIN 5 digit ditolak');
-- D-38: PIN wajib unik
select test.expect_error(format('select rpc_f_set_division_pin(%L, 1, %L)', current_setting('test.tok_fin'), '100002'), 'VALIDATION:pin', 'D-38 PIN milik divisi lain ditolak');
select test.expect_error(format('select rpc_f_set_division_pin(%L, 1, %L)', current_setting('test.tok_fin'), '999999'), 'VALIDATION:pin', 'D-38 PIN milik Finance ditolak untuk divisi');
select test.ok((rpc_f_set_division_pin(current_setting('test.tok_fin'), 1, '654321') ->> 'ok')::boolean, 'D-38 PIN sama dengan PIN divisi itu sendiri boleh');

-- Ganti PIN Finance (6 digit, unik)
select test.expect_error(format('select rpc_f_set_master_pin(%L, %L, %L)', current_setting('test.tok_fin'), '000000', '888888'), 'VALIDATION:old_pin', 'F-master PIN lama salah ditolak');
select test.expect_error(format('select rpc_f_set_master_pin(%L, %L, %L)', current_setting('test.tok_fin'), '999999', '88888888'), 'VALIDATION:new_pin', 'F-master PIN baru 8 digit ditolak (harus 6)');
select test.expect_error(format('select rpc_f_set_master_pin(%L, %L, %L)', current_setting('test.tok_fin'), '999999', '100003'), 'VALIDATION:new_pin', 'D-38 PIN Finance tidak boleh sama dengan PIN divisi');
select test.ok((rpc_f_set_master_pin(current_setting('test.tok_fin'), '999999', '888888') ->> 'ok')::boolean, 'F-master ganti PIN Finance');
select test.ok((rpc_login_pin('888888', null) ->> 'role') = 'finance', 'F-master PIN Finance baru berlaku');
select rpc_f_set_master_pin(current_setting('test.tok_fin'), '888888', '999999');

-- Logout menghapus sesi
select set_config('test.tok_tmp', rpc_login_pin('100002', null) ->> 'token', false);
select rpc_logout(current_setting('test.tok_tmp'));
select test.expect_error(format('select rpc_list_programs(%L, null)', current_setting('test.tok_tmp')), 'AUTH_EXPIRED', 'S-logout token tidak berlaku lagi');

-- Data publik Home tanpa angka (F-01)
select test.ok(jsonb_array_length(rpc_list_divisions()) = 8, 'F-01 8 grup (termasuk Project Expansion, D-40)');
select test.ok((select sum(jsonb_array_length(g -> 'divisions')) from jsonb_array_elements(rpc_list_divisions()) g) = 13, 'F-01 13 divisi');
select test.ok(rpc_list_divisions()::text !~ '[0-9]{4,}', 'F-01 Home tanpa angka/data program');
select test.ok(not exists (select 1 from jsonb_array_elements(rpc_get_master() -> 'item_categories') c where lower(c ->> 'name') like 'lain%'), 'F-16 tidak ada kategori Lain-lain');

-- =====================================================================
-- O: REKONSILIASI OVERVIEW (dibandingkan dengan query mentah sebagai postgres)
-- =====================================================================
select set_config('test.ov_fin', rpc_f_overview(current_setting('test.tok_fin'))::text, false);

-- D-42: rincian pop-up = dasar angka Overview (hanya Diajukan; total & jumlah sama persis)
select set_config('test.ov_det', rpc_f_overview_detail(current_setting('test.tok_fin'))::text, false);
select test.ok((select coalesce(sum((p ->> 'total')::numeric), 0) from jsonb_array_elements(current_setting('test.ov_det')::jsonb -> 'programs') p)
               = (current_setting('test.ov_fin')::jsonb ->> 'total')::numeric, 'D-42 jumlah total program rincian = total Overview');
select test.ok((select coalesce(sum((i ->> 'subtotal')::numeric), 0) from jsonb_array_elements(current_setting('test.ov_det')::jsonb -> 'items') i)
               = (current_setting('test.ov_fin')::jsonb ->> 'total')::numeric, 'D-42 jumlah subtotal baris rincian = total Overview');
select test.ok(jsonb_array_length(current_setting('test.ov_det')::jsonb -> 'programs') = (current_setting('test.ov_fin')::jsonb ->> 'program_count')::int, 'D-42 jumlah program rincian = jumlah program Overview');
reset role;
select test.ok(not exists (select 1 from jsonb_array_elements(current_setting('test.ov_det')::jsonb -> 'programs') x join programs p on p.id = (x ->> 'id')::uuid where p.status <> 'diajukan'), 'D-42 rincian tidak memuat draft');
select test.ok(not has_function_privilege('anon', 'public._ov_programs(smallint)', 'execute'), 'D-42 pembantu internal tetap tertutup');
set role anon;
select set_config('test.ov_eb', rpc_overview_division(current_setting('test.tok_eb'), 'hr-eb')::text, false);

-- D-45: rincian pop-up Overview divisi = hanya divisi sendiri, angka sama persis dengan Overview divisi
select set_config('test.ov_eb_det', rpc_overview_division_detail(current_setting('test.tok_eb'), 'hr-eb')::text, false);
select test.ok((select coalesce(sum((p ->> 'total')::numeric), 0) from jsonb_array_elements(current_setting('test.ov_eb_det')::jsonb -> 'programs') p)
               = (current_setting('test.ov_eb')::jsonb ->> 'total')::numeric, 'D-45 total program rincian = total Overview divisi');
select test.ok((select coalesce(sum((i ->> 'subtotal')::numeric), 0) from jsonb_array_elements(current_setting('test.ov_eb_det')::jsonb -> 'items') i)
               = (current_setting('test.ov_eb')::jsonb ->> 'total')::numeric, 'D-45 subtotal baris rincian = total Overview divisi');
select test.ok(jsonb_array_length(current_setting('test.ov_eb_det')::jsonb -> 'programs') = (current_setting('test.ov_eb')::jsonb ->> 'program_count')::int, 'D-45 jumlah program rincian = Overview divisi');
select test.ok(jsonb_array_length(current_setting('test.ov_eb_det')::jsonb -> 'programs') > 0, 'D-45 persiapan: HR-EB punya program Diajukan');
select test.ok(not exists (select 1 from jsonb_array_elements(current_setting('test.ov_eb_det')::jsonb -> 'programs') p where p ->> 'division_code' <> 'hr-eb'), 'D-45 rincian hanya berisi program divisi sendiri');
select test.ok((select bool_and((i ->> 'program_id') in (select p ->> 'id' from jsonb_array_elements(current_setting('test.ov_eb_det')::jsonb -> 'programs') p))
                from jsonb_array_elements(current_setting('test.ov_eb_det')::jsonb -> 'items') i), 'D-45 semua baris kebutuhan milik program divisi sendiri');
select test.ok(rpc_overview_division_detail(current_setting('test.tok_eb'), null) = current_setting('test.ov_eb_det')::jsonb, 'D-45 tanpa kode = divisi sendiri');
select test.expect_error(format('select rpc_overview_division_detail(%L, %L)', current_setting('test.tok_eb'), 'hr-pd'), 'FORBIDDEN', 'D-45 sesi divisi tidak bisa membuka rincian divisi lain');
select test.expect_error($q$select rpc_overview_division_detail('tebakan', 'hr-eb')$q$, 'AUTH_EXPIRED', 'D-45 token acak ditolak');
select test.ok(rpc_overview_division_detail(current_setting('test.tok_fin'), 'hr-eb') = current_setting('test.ov_eb_det')::jsonb, 'D-45 Finance boleh membuka rincian divisi pilihan (isi sama)');
select test.expect_error(format('select rpc_overview_division_detail(%L, %L)', current_setting('test.tok_fin'), 'tidak-ada'), 'NOT_FOUND', 'D-45 kode divisi tidak dikenal');
reset role;
select test.ok(not has_function_privilege('anon', 'public._overview_detail(smallint)', 'execute'), 'D-45 pembantu _overview_detail tertutup');
set role anon;
select set_config('test.export_all', rpc_f_export(current_setting('test.tok_fin'), '{"status":"all"}')::text, false);

reset role;

do $$
declare
  ov  jsonb := current_setting('test.ov_fin')::jsonb;
  ove jsonb := current_setting('test.ov_eb')::jsonb;
  ex  jsonb := current_setting('test.export_all')::jsonb;
  raw_total numeric;
  raw_eb    numeric;
  ok_bulan  boolean;
  ok_q      boolean;
begin
  select coalesce(sum(i.subtotal), 0) into raw_total
    from programs p join program_items i on i.program_id = p.id where p.status = 'diajukan';
  perform test.ok((ov ->> 'total')::numeric = raw_total, 'O-01 total setahun = query mentah', (ov ->> 'total') || ' vs ' || raw_total);
  perform test.ok((ov ->> 'program_count')::int = (select count(*) from programs where status = 'diajukan'), 'O-01 jumlah program diajukan');

  select bool_and((b ->> 'total')::numeric = coalesce(r.tot, 0) and (b ->> 'count')::int = coalesce(r.cnt, 0)) into ok_bulan
    from jsonb_array_elements(ov -> 'per_bulan') b
    left join (select p.periode_bulan, count(distinct p.id) cnt, sum(i.subtotal) tot
               from programs p left join program_items i on i.program_id = p.id
               where p.status = 'diajukan' group by 1) r on r.periode_bulan = (b ->> 'bulan')::int;
  perform test.ok(ok_bulan and jsonb_array_length(ov -> 'per_bulan') = 12, 'O-02 per bulan 12 baris cocok');

  select bool_and((q ->> 'total')::numeric = (select coalesce(sum((b ->> 'total')::numeric), 0)
                                              from jsonb_array_elements(ov -> 'per_bulan') b
                                              where ((b ->> 'bulan')::int - 1) / 3 + 1 = (q ->> 'kuartal')::int)) into ok_q
    from jsonb_array_elements(ov -> 'per_kuartal') q;
  perform test.ok(ok_q, 'O-03 per kuartal = jumlah 3 bulan');

  perform test.ok((select sum((c ->> 'total')::numeric) from jsonb_array_elements(ov -> 'per_kategori_program') c) = raw_total, 'O-04 per kategori program = total');
  perform test.ok((select sum((c ->> 'total')::numeric) from jsonb_array_elements(ov -> 'per_kategori_baris') c) = raw_total, 'O-04 per kategori baris = total');
  perform test.ok((ov ->> 'draft_count')::int = (select count(*) from programs where status = 'draft'), 'O-05 jumlah draft benar dan terpisah');

  perform test.ok((select sum((d ->> 'total')::numeric) from jsonb_array_elements(ov -> 'per_divisi') d) = raw_total, 'O-06 per divisi = total');
  perform test.ok((select (g ->> 'total')::numeric from jsonb_array_elements(ov -> 'per_grup') g where g ->> 'name' = 'Human Resource')
                  = (select sum((d ->> 'total')::numeric) from jsonb_array_elements(ov -> 'per_divisi') d where d ->> 'group_name' = 'Human Resource'),
                  'O-06 rollup Human Resource = 5 sub-divisi');
  perform test.ok((select count(*) from jsonb_array_elements(ov -> 'per_grup') g where g ->> 'name' = 'Human Resource' and (g ->> 'division_count')::int = 5) = 1, 'O-06 HR berisi 5 divisi');
  perform test.ok(jsonb_array_length(ov -> 'belum_mengisi') = (select count(*) from divisions d where not exists (select 1 from programs p where p.division_id = d.id and p.status = 'diajukan')), 'O-06 daftar belum mengisi benar');

  perform test.ok((ov -> 'top_month' ->> 'total')::numeric = (select max((b ->> 'total')::numeric) from jsonb_array_elements(ov -> 'per_bulan') b), 'O-07 bulan terbesar benar');
  perform test.ok((ov -> 'top_program' ->> 'total')::numeric = (select max(t) from (select sum(i.subtotal) t from programs p join program_items i on i.program_id = p.id where p.status = 'diajukan' group by p.id) x), 'O-07 program terbesar benar');
  perform test.ok(jsonb_array_length(ov -> 'top_programs') = 10, 'O-07 top 10 program');

  select coalesce(sum(i.subtotal), 0) into raw_eb
    from programs p join program_items i on i.program_id = p.id join divisions d on d.id = p.division_id
    where p.status = 'diajukan' and d.code = 'hr-eb';
  perform test.ok((ove ->> 'total')::numeric = raw_eb, 'O-08 overview divisi = query mentah divisi itu');
  perform test.ok(not exists (select 1 from jsonb_array_elements(ove -> 'top_programs') t where t ->> 'division_code' <> 'hr-eb'), 'O-08 overview divisi hanya berisi datanya');
  perform test.ok(jsonb_array_length(ove -> 'top_programs') <= 5, 'O-08 top 5 program divisi');

  perform test.ok(jsonb_array_length(ex) = (select count(*) from programs p left join program_items i on i.program_id = p.id), 'F-25 export: jumlah baris = query mentah');
  perform test.ok((select sum(coalesce((r ->> 'subtotal')::numeric, 0)) from jsonb_array_elements(ex) r)
                  = (select coalesce(sum(subtotal), 0) from program_items), 'F-25 export: total subtotal = query mentah');
end $$;

-- S-04: RLS aktif di semua tabel public
select test.ok(not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                           where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity), 'S-04 RLS aktif di semua tabel');
-- Hanya fungsi rpc_* yang bisa dijalankan anon; authenticated tidak bisa apa pun
select test.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname not like 'rpc\_%'
                             and has_function_privilege('anon', p.oid, 'execute')), 'S-04 anon hanya bisa menjalankan rpc_*');
select test.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and has_function_privilege('authenticated', p.oid, 'execute')), 'S-04 authenticated tidak bisa menjalankan fungsi apa pun');
select test.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname like 'rpc\_%' and not p.prosecdef), 'S-04 semua rpc_* SECURITY DEFINER');
select test.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.prosecdef
                             and not exists (select 1 from unnest(p.proconfig) c where c like 'search_path=%')), 'S-04 semua SECURITY DEFINER punya search_path tetap');

-- S-15: token tidak tersimpan mentah
select test.ok(not exists (select 1 from sessions where token_hash = current_setting('test.tok_eb')), 'S-15 token mentah tidak ada di tabel sessions');
select test.ok(exists (select 1 from sessions where token_hash = encode(extensions.digest(current_setting('test.tok_eb'), 'sha256'), 'hex')), 'S-15 hanya hash SHA-256 yang disimpan');

-- S-12: token kedaluwarsa
update sessions set expires_at = now() - interval '1 minute'
 where token_hash = encode(extensions.digest(current_setting('test.tok_eb'), 'sha256'), 'hex');
set role anon;
select test.expect_error(format('select rpc_list_programs(%L, null)', current_setting('test.tok_eb')), 'AUTH_EXPIRED', 'S-12 token kedaluwarsa ditolak');
reset role;

-- D-38: PIN kembar (mis. terjadi sebelum aturan PIN unik) -> login ditolak, tidak pernah salah masuk divisi
update divisions set pin_hash = extensions.crypt('100002', extensions.gen_salt('bf', 4)) where code = 'hr-ops';
set role anon;
select test.ok((rpc_login_pin('100002', null) ->> 'error') = 'PIN_DUPLICATE', 'D-38 PIN kembar ditolak (tidak salah masuk divisi)');
reset role;
update divisions set pin_hash = extensions.crypt('100005', extensions.gen_salt('bf', 4)) where code = 'hr-ops';

-- D-38: pembuat PIN acak menghasilkan PIN unik dan tidak bentrok dengan PIN yang sudah ada
select test.ok((select count(distinct p) = 13 and bool_and(p ~ '^[0-9]{6}$') and bool_and(not exists (select 1 from public._pin_owners(p)))
                from unnest(public._new_unique_pins(13, true)) p), 'D-38 13 PIN acak unik, 6 digit, tidak bentrok');

-- D-05: tanggal WIB (bukan UTC) pada batas tengah malam
select test.ok((timestamptz '2027-01-14 16:30:00+00' at time zone 'Asia/Jakarta')::date = date '2027-01-14', 'D-05 23:30 WIB tetap tanggal yang sama');
select test.ok((timestamptz '2027-01-14 17:30:00+00' at time zone 'Asia/Jakarta')::date = date '2027-01-15', 'D-05 00:30 WIB = tanggal berikutnya (UTC masih kemarin)');

-- Login gagal tetap tercatat (T-05)
select test.ok(exists (select 1 from login_attempts where scope = 'hr-pd' and not succeeded), 'T-05 percobaan PIN salah tercatat');

-- =====================================================================
-- D-43: revisi Finance per item, riwayat per item, notifikasi
-- =====================================================================
reset role;
select set_config('test.tok_eb2', rpc_login_pin('100002', null) ->> 'token', false);
select set_config('test.tok_pd2', rpc_login_pin('654321', null) ->> 'token', false);  -- PIN hr-pd diganti tes F-22
select set_config('test.tok_fin2', rpc_login_pin('999999', null) ->> 'token', false);
select test.ok(length(current_setting('test.tok_pd2')) = 64 and length(current_setting('test.tok_fin2')) = 64 and length(current_setting('test.tok_eb2')) = 64, 'D-43 login uji');

create function test.it(p_uraian text, p_qty numeric, p_harga bigint, p_id text default null)
returns jsonb language sql as $$
  select jsonb_build_object('id', p_id, 'uraian', p_uraian, 'item_category_id', 2, 'qty', p_qty, 'satuan', 'pcs', 'harga_satuan', p_harga, 'catatan', '')
$$;
create function test.prog(p_id uuid, p_items jsonb, p_expected text, p_submit boolean default false, p_nama text default 'Uji Riwayat Item')
returns jsonb language sql as $$
  select jsonb_build_object('id', p_id, 'expected_updated_at', p_expected, 'nama_program', p_nama, 'program_category_id', 1,
                            'periode_bulan', 5, 'pic_nama', 'Budi', 'submit', p_submit, 'items', p_items)
$$;
create function test.hist(p_program uuid, p_type text default null, p_role text default null)
returns int language sql as $$
  select count(*)::int from program_item_history h
  where h.program_id = p_program and (p_type is null or h.change_type = p_type) and (p_role is null or h.actor_role = p_role)
$$;
create function test.notif(p_program uuid, p_role text)
returns int language sql as $$
  select count(*)::int from notifications n where n.program_id = p_program and n.recipient_role = p_role
$$;

do $$
declare
  pd   text := current_setting('test.tok_pd2');
  fin  text := current_setting('test.tok_fin2');
  eb   text := current_setting('test.tok_eb2');
  v    jsonb;
  v2   jsonb;
  pid  uuid;
  a    text; b text; c text; d text;
  tgl  text;
  ch   jsonb;
  n    int;
  nid  bigint;
  h1   jsonb;
begin
  -- Draft: tidak dicatat
  v := rpc_save_program(pd, test.prog(null, jsonb_build_array(test.it('Item Satu', 2, 1000), test.it('Item Dua', 3, 2000), test.it('Item Tiga', 1, 5000)), null));
  pid := (v ->> 'id')::uuid;
  a := v -> 'items' -> 0 ->> 'id'; b := v -> 'items' -> 1 ->> 'id'; c := v -> 'items' -> 2 ->> 'id';
  perform test.ok(test.hist(pid) = 0, 'D-43 draft baru tidak masuk riwayat');
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 9, 1000, a), test.it('Item Dua', 3, 2000, b), test.it('Item Tiga', 1, 5000, c)), v ->> 'updated_at'));
  perform test.ok(test.hist(pid) = 0, 'D-43 edit draft tidak masuk riwayat');
  perform test.ok(v -> 'items' -> 0 ->> 'id' = a and v -> 'items' -> 2 ->> 'id' = c, 'D-43 simpan: identitas item tetap');
  perform test.ok((v ->> 'total')::numeric = 9000 + 6000 + 5000, 'D-43 simpan: total tetap benar');

  -- Submit: titik awal, belum ada riwayat/notifikasi
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1000, a), test.it('Item Dua', 3, 2000, b), test.it('Item Tiga', 1, 5000, c)), v ->> 'updated_at', true));
  tgl := v ->> 'tanggal_pengajuan';
  perform test.ok(test.hist(pid) = 0 and test.notif(pid, 'finance') = 0, 'D-43 submit pertama tanpa riwayat & notifikasi');

  -- Divisi mengubah satu item: hanya item itu yang tercatat, tanpa alasan
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1500, a), test.it('Item Dua', 3, 2000, b), test.it('Item Tiga', 1, 5000, c)), v ->> 'updated_at'));
  perform test.ok(test.hist(pid) = 1 and test.hist(pid, 'ubah', 'division') = 1, 'D-43 divisi ubah 1 item = 1 riwayat');
  select to_jsonb(h) into h1 from program_item_history h where h.program_id = pid;
  perform test.ok(h1 ->> 'item_id' = a and (h1 -> 'old_data' ->> 'harga_satuan')::int = 1000 and (h1 -> 'new_data' ->> 'harga_satuan')::int = 1500, 'D-43 riwayat menyimpan nilai lama dan baru');
  perform test.ok((h1 -> 'old_data' ->> 'subtotal')::int = 2000 and (h1 -> 'new_data' ->> 'subtotal')::int = 3000, 'D-43 riwayat menyimpan subtotal lama dan baru');
  perform test.ok(h1 ->> 'reason' is null, 'D-43 divisi tidak wajib alasan');
  perform test.ok(test.notif(pid, 'finance') = 1 and test.notif(pid, 'division') = 0, 'D-43 Finance mendapat notifikasi, divisi tidak');
  perform test.ok((select item_count from notifications where program_id = pid) = 1, 'D-43 notifikasi menyebut 1 item');

  -- Simpan tanpa perubahan / hanya pindah urutan: tidak dicatat
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1500, a), test.it('Item Dua', 3, 2000, b), test.it('Item Tiga', 1, 5000, c)), v ->> 'updated_at'));
  perform test.ok(test.hist(pid) = 1 and test.notif(pid, 'finance') = 1, 'D-43 simpan tanpa perubahan tidak dicatat');
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Dua', 3, 2000, b), test.it('Item Satu', 2, 1500, a), test.it('Item Tiga', 1, 5000, c)), v ->> 'updated_at'));
  perform test.ok(test.hist(pid) = 1, 'D-43 pindah urutan tidak dicatat');
  perform test.ok(v -> 'items' -> 0 ->> 'id' = b, 'D-43 urutan baru tersimpan');

  -- Info program saja: notifikasi tanpa riwayat item
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1500, a), test.it('Item Dua', 3, 2000, b), test.it('Item Tiga', 1, 5000, c)), v ->> 'updated_at', false, 'Uji Riwayat Item Baru'));
  perform test.ok(test.hist(pid) = 1 and test.notif(pid, 'finance') = 2, 'D-43 ubah info program: notifikasi tanpa riwayat item');
  perform test.ok((select info_changed and item_count = 0 from notifications where program_id = pid order by id desc limit 1), 'D-43 notifikasi menandai info program berubah');

  -- Hapus + tambah oleh divisi
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1500, a), test.it('Item Dua', 3, 2000, b), test.it('Item Baru', 4, 100)), v ->> 'updated_at', false, 'Uji Riwayat Item Baru'));
  perform test.ok(test.hist(pid, 'hapus', 'division') = 1 and test.hist(pid, 'tambah', 'division') = 1, 'D-43 divisi hapus & tambah tercatat');
  perform test.ok((select old_data ->> 'uraian' from program_item_history where program_id = pid and change_type = 'hapus') = 'Item Tiga', 'D-43 isi item terhapus tetap tersimpan');
  c := v -> 'items' -> 2 ->> 'id';
  perform test.ok(exists (select 1 from program_item_history where program_id = pid and change_type = 'tambah' and item_id::text = c), 'D-43 riwayat tambah menunjuk item yang benar');

  -- Id asing dan id dobel diperlakukan sebagai item baru; item program lain tidak tersentuh
  v2 := rpc_save_program(pd, test.prog(null, jsonb_build_array(test.it('Program Lain', 1, 100)), null, false, 'Uji Riwayat Lain'));
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1500, a), test.it('Item Dua', 3, 2000, b), test.it('Item Baru', 4, 100, c),
         test.it('Id Asing', 1, 10, v2 -> 'items' -> 0 ->> 'id'), test.it('Id Dobel', 1, 20, a)), v ->> 'updated_at', false, 'Uji Riwayat Item Baru'));
  perform test.ok(jsonb_array_length(v -> 'items') = 5, 'D-43 id asing/dobel menjadi item baru');
  perform test.ok((select uraian from program_items where id = (v2 -> 'items' -> 0 ->> 'id')::uuid) = 'Program Lain', 'D-43 item program lain tidak tersentuh');
  perform test.ok((select count(distinct id) from program_items where program_id = pid) = 5, 'D-43 id item tetap unik');
  perform rpc_delete_program(pd, v2 ->> 'id', null);
  perform test.ok(not exists (select 1 from notifications where program_name = 'Uji Riwayat Lain'), 'D-43 hapus draft oleh divisi tanpa notifikasi');

  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1500, a), test.it('Item Dua', 3, 2000, b), test.it('Item Baru', 4, 100, c)), v ->> 'updated_at', false, 'Uji Riwayat Item Baru'));

  -- Penolakan revisi Finance
  ch := jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', a, 'reason', 'Harga disesuaikan kontrak', 'item', test.it('Item Satu', 4, 1500)));
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', pd, pid, v ->> 'updated_at', ch), 'FORBIDDEN', 'D-43 sesi divisi tidak bisa merevisi');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', 'tebakan', pid, v ->> 'updated_at', ch), 'AUTH_EXPIRED', 'D-43 token acak ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, '2020-01-01T00:00:00Z', ch), 'CONFLICT', 'D-43 versi lama ditolak (konflik)');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, gen_random_uuid(), v ->> 'updated_at', ch), 'NOT_FOUND', 'D-43 program tidak ada');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at', '[]'), 'VALIDATION:changes', 'D-43 tanpa perubahan ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', a, 'item', test.it('Item Satu', 4, 1500)))), 'VALIDATION:changes.1.reason', 'D-43 tanpa alasan ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', a, 'reason', '   pendek  ', 'item', test.it('Item Satu', 4, 1500)))), 'VALIDATION:changes.1.reason', 'D-43 alasan < 10 karakter ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', a, 'reason', repeat('x', 501), 'item', test.it('Item Satu', 4, 1500)))), 'VALIDATION:changes.1.reason', 'D-43 alasan > 500 karakter ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', gen_random_uuid(), 'reason', 'Alasan yang cukup panjang', 'item', test.it('Item Satu', 4, 1500)))), 'VALIDATION:changes.1.id', 'D-43 item bukan milik program ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', a, 'reason', 'Alasan yang cukup panjang', 'item', test.it('Item Satu', 2, 1500)))), 'VALIDATION:changes.1.item', 'D-43 item tidak berubah ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', a, 'reason', 'Alasan yang cukup panjang', 'item', test.it('Item Satu', 0, 1500)))), 'VALIDATION:changes.1.qty', 'D-43 qty 0 ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'hapus', 'id', a, 'reason', 'Alasan yang cukup panjang'), jsonb_build_object('op', 'ubah', 'id', a, 'reason', 'Alasan yang cukup panjang', 'item', test.it('Item Satu', 4, 1500)))), 'VALIDATION:changes.2.id', 'D-43 item sama dua kali ditolak');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'hapus', 'id', a, 'reason', 'Alasan yang cukup panjang'), jsonb_build_object('op', 'hapus', 'id', b, 'reason', 'Alasan yang cukup panjang'), jsonb_build_object('op', 'hapus', 'id', c, 'reason', 'Alasan yang cukup panjang'))), 'VALIDATION:changes', 'D-43 tidak boleh menghapus semua item');
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ganti', 'id', a, 'reason', 'Alasan yang cukup panjang'))), 'VALIDATION:changes.1.op', 'D-43 jenis perubahan tidak dikenal ditolak');

  -- Semua atau tidak sama sekali
  n := test.hist(pid);
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, pid, v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'ubah', 'id', a, 'reason', 'Alasan yang cukup panjang', 'item', test.it('Item Satu', 4, 1500)),
                      jsonb_build_object('op', 'tambah', 'reason', 'Alasan yang cukup panjang', 'item', test.it('Xy', 1, 100)))), 'VALIDATION:changes.2.uraian', 'D-43 satu item salah = seluruh revisi ditolak');
  perform test.ok((select qty from program_items where id = a::uuid) = 2 and test.hist(pid) = n, 'D-43 revisi gagal tidak mengubah apa pun');

  -- Revisi berhasil: ubah + hapus + tambah sekaligus
  ch := jsonb_build_array(
    jsonb_build_object('op', 'ubah', 'id', a, 'reason', 'Qty disesuaikan kebutuhan', 'item', test.it('Item Satu', 4, 1500)),
    jsonb_build_object('op', 'tambah', 'reason', 'Tambahan dari hasil review', 'item', test.it('Item Finance', 5, 300)),
    jsonb_build_object('op', 'hapus', 'id', b, 'reason', 'Tidak masuk prioritas 2027'));
  v2 := rpc_f_revise_items(fin, pid::text, v ->> 'updated_at', ch);
  perform test.ok((v2 ->> 'total')::numeric = 6000 + 400 + 1500, 'D-43 total setelah revisi benar');
  perform test.ok((v2 ->> 'total')::numeric = (select sum(subtotal) from program_items where program_id = pid), 'D-43 total = jumlah item di database');
  perform test.ok(v2 ->> 'status' = 'diajukan' and v2 ->> 'tanggal_pengajuan' = tgl, 'D-43 status & tanggal pengajuan tidak berubah');
  perform test.ok((v2 ->> 'updated_at') <> (v ->> 'updated_at'), 'D-43 versi program berganti');
  perform test.ok(v2 ->> 'updated_by_name' = 'Finance', 'D-43 terakhir diubah oleh Finance');
  perform test.ok((select array_agg(urutan order by urutan) from program_items where program_id = pid) = array[1,2,3]::smallint[], 'D-43 urutan item rapat');
  perform test.ok(test.hist(pid, 'ubah', 'finance') = 1 and test.hist(pid, 'tambah', 'finance') = 1 and test.hist(pid, 'hapus', 'finance') = 1, 'D-43 tiap perubahan Finance tercatat');
  perform test.ok((select reason from program_item_history where program_id = pid and actor_role = 'finance' and change_type = 'hapus') = 'Tidak masuk prioritas 2027', 'D-43 alasan tersimpan per item');
  perform test.ok(exists (select 1 from audit_log where action = 'revise' and entity_id = pid::text and actor_role = 'finance' and actor_name is null), 'D-43 Log Riwayat mencatat revisi sebagai Finance');
  perform test.ok((select item_count from notifications where program_id = pid and recipient_role = 'division' and kind = 'revisi_finance') = 3, 'D-43 divisi mendapat notifikasi 3 item');
  perform test.ok((select (p ->> 'revised_by_finance')::boolean from jsonb_array_elements(rpc_list_programs(pd, null) -> 'programs') p where p ->> 'id' = pid::text), 'D-43 penanda di daftar program divisi');
  perform test.ok((select (p ->> 'revised_by_finance')::boolean from jsonb_array_elements(rpc_f_list_programs(fin)) p where p ->> 'id' = pid::text), 'D-43 penanda di daftar program Finance');

  -- Versi lama setelah revisi: divisi yang formnya masih terbuka tidak bisa menimpa
  perform test.expect_error(format('select rpc_save_program(%L, %L)', pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 2, 1500, a)), v ->> 'updated_at', false, 'Uji Riwayat Item Baru')), 'CONFLICT', 'D-43 revisi Finance tidak tertimpa form lama');

  -- Divisi mengubah lagi item yang sudah direvisi Finance: riwayatnya menyambung
  c := (select id::text from program_items where program_id = pid and urutan = 2);
  d := (select id::text from program_items where program_id = pid and urutan = 3);
  v := rpc_save_program(pd, test.prog(pid, jsonb_build_array(test.it('Item Satu', 4, 1750, a), test.it('Item Baru', 4, 100, c), test.it('Item Finance', 5, 300, d)), v2 ->> 'updated_at', false, 'Uji Riwayat Item Baru'));
  perform test.ok((select count(*) from program_item_history where program_id = pid and item_id = a::uuid) = 3, 'D-43 riwayat item menyambung (divisi, Finance, divisi)');
  h1 := rpc_program_item_history(pd, pid::text);
  perform test.ok(h1 -> 0 ->> 'actor_role' = 'division' and h1 -> 0 ->> 'item_id' = a, 'D-43 riwayat terbaru lebih dulu');
  perform test.ok((select count(*) from jsonb_array_elements(h1) x where x ->> 'actor_label' = 'Finance') = 3, 'D-43 pelaku tertulis Finance');
  perform test.ok((select bool_and(x ->> 'actor_label' = (select name from divisions where code = 'hr-pd')) from jsonb_array_elements(h1) x where x ->> 'actor_role' = 'division'), 'D-43 pelaku divisi tertulis nama divisi');
  perform test.ok(jsonb_array_length(rpc_program_item_history(fin, pid::text)) = jsonb_array_length(h1), 'D-43 Finance melihat riwayat yang sama');
  perform test.expect_error(format('select rpc_program_item_history(%L, %L)', eb, pid), 'NOT_FOUND', 'D-43 divisi lain tidak bisa melihat riwayat');
  perform test.expect_error(format('select rpc_program_item_history(%L, %L)', 'tebakan', pid), 'AUTH_EXPIRED', 'D-43 riwayat dengan token acak ditolak');

  -- Notifikasi hanya untuk pemiliknya
  perform test.ok(not exists (select 1 from jsonb_array_elements(rpc_notifications(eb) -> 'items') x where x ->> 'program_id' = pid::text), 'D-43 divisi lain tidak melihat notifikasi');
  perform test.ok(exists (select 1 from jsonb_array_elements(rpc_notifications(pd) -> 'items') x where x ->> 'program_id' = pid::text and x ->> 'kind' = 'revisi_finance'), 'D-43 divisi pemilik melihat notifikasi');
  perform test.ok(exists (select 1 from jsonb_array_elements(rpc_notifications(fin) -> 'items') x where x ->> 'program_id' = pid::text and x ->> 'kind' = 'ubah_divisi'), 'D-43 Finance melihat notifikasi');
  perform test.ok(not exists (select 1 from jsonb_array_elements(rpc_notifications(fin) -> 'items') x where x ->> 'kind' = 'revisi_finance'), 'D-43 Finance tidak menerima notifikasi revisinya sendiri');
  select id into nid from notifications where program_id = pid and recipient_role = 'division' limit 1;
  perform rpc_notifications_read(eb, nid);
  perform test.ok((select read_at is null from notifications where id = nid), 'D-43 divisi lain tidak bisa menandai dibaca');
  n := (rpc_notifications(pd) ->> 'unread')::int;
  perform rpc_notifications_read(pd, nid);
  perform test.ok((rpc_notifications(pd) ->> 'unread')::int = n - 1, 'D-43 tandai dibaca mengurangi angka');
  perform test.expect_error(format('select rpc_notifications(%L)', 'tebakan'), 'AUTH_EXPIRED', 'D-43 notifikasi dengan token acak ditolak');
  perform rpc_notifications_read(fin, null);
  perform test.ok((rpc_notifications(fin) ->> 'unread')::int = 0, 'D-43 tandai semua dibaca');
  perform test.ok((rpc_notifications(pd) ->> 'unread')::int = n - 1, 'D-43 tandai semua Finance tidak menyentuh akun divisi');

  -- Program dihapus Finance: divisi diberi tahu, riwayat tetap tersimpan
  n := test.hist(pid);
  perform rpc_delete_program(fin, pid::text, 'Program dibatalkan manajemen');
  perform test.ok(exists (select 1 from notifications where program_id = pid and recipient_role = 'division' and kind = 'hapus_program'), 'D-43 divisi diberi tahu saat Finance menghapus program');
  perform test.ok(test.hist(pid) = n and n > 0, 'D-43 riwayat tetap tersimpan setelah program dihapus');
  perform test.expect_error(format('select rpc_program_item_history(%L, %L)', fin, pid), 'NOT_FOUND', 'D-43 riwayat program terhapus tidak bisa dibuka');

  -- Program Diajukan dihapus divisi: Finance diberi tahu. Draft tidak bisa direvisi Finance.
  v := rpc_save_program(pd, test.prog(null, jsonb_build_array(test.it('Item Satu', 1, 100)), null, true, 'Uji Riwayat Hapus'));
  perform rpc_delete_program(pd, v ->> 'id', null);
  perform test.ok(exists (select 1 from notifications where program_name = 'Uji Riwayat Hapus' and recipient_role = 'finance' and kind = 'hapus_program'), 'D-43 Finance diberi tahu saat divisi menghapus program Diajukan');
  v := rpc_save_program(pd, test.prog(null, jsonb_build_array(test.it('Item Satu', 1, 100)), null, false, 'Uji Riwayat Draft'));
  perform test.expect_error(format('select rpc_f_revise_items(%L, %L, %L, %L)', fin, v ->> 'id', v ->> 'updated_at',
    jsonb_build_array(jsonb_build_object('op', 'hapus', 'id', v -> 'items' -> 0 ->> 'id', 'reason', 'Alasan yang cukup panjang'))), 'VALIDATION:program', 'D-43 draft tidak bisa direvisi Finance');
  perform rpc_delete_program(pd, v ->> 'id', null);

  delete from notifications where program_name like 'Uji Riwayat%';
  delete from program_item_history where program_id = pid;
end $$;

select test.ok(not has_function_privilege('anon', 'public._parse_item(jsonb, text, boolean, smallint[])', 'execute')
           and not has_function_privilege('anon', 'public._item_snapshot(uuid)', 'execute')
           and not has_function_privilege('anon', 'public._item_history(uuid, uuid, smallint, text, text, jsonb, jsonb, text)', 'execute')
           and not has_function_privilege('anon', 'public._notify(text, smallint, smallint, uuid, text, text, integer, boolean)', 'execute')
           and not has_function_privilege('anon', 'public._renumber_items(uuid)', 'execute'), 'D-43 pembantu internal tertutup');
select test.ok(not has_table_privilege('anon', 'public.program_item_history', 'select')
           and not has_table_privilege('anon', 'public.program_item_history', 'insert')
           and not has_table_privilege('anon', 'public.notifications', 'select')
           and not has_table_privilege('anon', 'public.notifications', 'update'), 'D-43 tabel riwayat & notifikasi tertutup');
select test.ok((select bool_and(relrowsecurity) from pg_class where oid in ('public.program_item_history'::regclass, 'public.notifications'::regclass)), 'D-43 RLS aktif di tabel baru');

-- =====================================================================
-- D-52: RAB Gabungan (Finance mengelompokkan program lintas/satu divisi)
-- =====================================================================
select set_config('test.tok_pd52', rpc_login_pin('100003', null) ->> 'token', false);  -- HR-TA (PIN HR-PD sudah diganti oleh tes F-22)
select set_config('test.tok_fin52', rpc_login_pin('999999', null) ->> 'token', false);
set role anon;
select test.expect_denied('select * from public.consolidation_groups limit 1', 'D-52 tabel RAB Gabungan tertutup (baca)');
select test.expect_denied('select * from public.consolidation_members limit 1', 'D-52 tabel anggota tertutup (baca)');
select test.expect_denied('select * from public.consolidation_exclusions limit 1', 'D-52 tabel dikeluarkan tertutup (baca)');
select test.expect_denied($q$insert into public.consolidation_groups (name) values ('Hack')$q$, 'D-52 tabel RAB Gabungan tertutup (tulis)');
select test.expect_denied($q$select public._rab_summary(1)$q$, 'D-52 pembantu _rab_summary tertutup');
select test.expect_denied($q$select * from public._rab_programs(1)$q$, 'D-52 pembantu _rab_programs tertutup');
select test.expect_denied($q$select public._rab_clean_name('abc', null)$q$, 'D-52 pembantu _rab_clean_name tertutup');
select test.expect_error($q$select rpc_f_rab_list('tebakan')$q$, 'AUTH_EXPIRED', 'D-52 token acak ditolak');
select test.expect_error(format('select rpc_f_rab_list(%L)', current_setting('test.tok_pd52')), 'FORBIDDEN', 'D-52 sesi divisi tidak bisa membuka daftar');
select test.expect_error(format('select rpc_f_rab_map(%L)', current_setting('test.tok_pd52')), 'FORBIDDEN', 'D-52 sesi divisi tidak bisa membaca penanda');
select test.expect_error(format('select rpc_f_rab_save(%L, null, %L, null)', current_setting('test.tok_pd52'), 'Gabungan Divisi'), 'FORBIDDEN', 'D-52 sesi divisi tidak bisa membuat');
reset role;
select test.ok((select bool_and(relrowsecurity) from pg_class where oid in ('public.consolidation_groups'::regclass, 'public.consolidation_members'::regclass, 'public.consolidation_exclusions'::regclass)), 'D-52 RLS aktif di tabel baru');

do $$
declare
  fin  text := current_setting('test.tok_fin52');
  pd   text := current_setting('test.tok_pd52');
  dash jsonb := public._overview_finance();
  n_prog int := (select count(*) from programs);
  a uuid; b uuid; c uuid; d uuid;   -- a,b Diajukan (divisi berbeda), c Draft, d Diajukan (untuk gabungan kedua)
  g1 bigint; g2 bigint;
  v jsonb;
  t_expect numeric;
begin
  select id into a from programs p where status = 'diajukan' and division_id = (select id from divisions where code = 'business-development') order by id limit 1;
  select id into b from programs p where status = 'diajukan' and division_id = (select id from divisions where code = 'hr-eb') order by id limit 1;
  select id into c from programs p where status = 'draft' order by id limit 1;
  select id into d from programs p where status = 'diajukan' and id not in (a, b) order by id limit 1;
  perform test.ok(a is not null and b is not null and c is not null and d is not null, 'D-52 persiapan: ada program Diajukan & Draft');

  -- Buat & validasi nama
  g1 := (rpc_f_rab_save(fin, null, '  Uji   JAKIM 2027 ', 'Kunjungan JAKIM') ->> 'id')::bigint;
  perform test.ok((select name from consolidation_groups where id = g1) = 'Uji JAKIM 2027', 'D-52 buat RAB Gabungan (spasi dirapikan)');
  perform test.ok(exists (select 1 from audit_log where action = 'consolidation_create' and entity_id = g1::text), 'D-52 buat tercatat di Log');
  perform test.expect_error(format('select rpc_f_rab_save(%L, null, %L, null)', fin, 'uji jakim 2027'), 'VALIDATION:name', 'D-52 nama kembar (beda huruf besar/kecil) ditolak');
  perform test.expect_error(format('select rpc_f_rab_save(%L, null, %L, null)', fin, 'ab'), 'VALIDATION:name', 'D-52 nama < 3 karakter ditolak');
  perform test.expect_error(format('select rpc_f_rab_save(%L, null, %L, null)', fin, repeat('x', 81)), 'VALIDATION:name', 'D-52 nama > 80 karakter ditolak');
  perform test.expect_error(format('select rpc_f_rab_save(%L, null, %L, %L)', fin, 'Catatan Panjang', repeat('x', 201)), 'VALIDATION:note', 'D-52 catatan > 200 karakter ditolak');
  perform test.expect_error(format('select rpc_f_rab_detail(%L, %s, false)', fin, -1), 'NOT_FOUND', 'D-52 gabungan tidak ada');

  -- Tambah anggota (2 Diajukan dari 2 divisi + 1 Draft)
  v := rpc_f_rab_add(fin, g1, jsonb_build_array(a, b, c, a));
  perform test.ok((v ->> 'added')::int = 3, 'D-52 tambah 3 program (id dobel diabaikan)');
  perform test.ok(exists (select 1 from audit_log where action = 'consolidation_add' and entity_id = g1::text), 'D-52 tambah tercatat di Log');
  perform test.expect_error(format('select rpc_f_rab_add(%L, %s, %L)', fin, g1, '["bukan-uuid"]'), 'VALIDATION:programs', 'D-52 id tidak valid ditolak');
  perform test.expect_error(format('select rpc_f_rab_add(%L, %s, %L)', fin, g1, '[]'), 'VALIDATION:programs', 'D-52 tanpa program ditolak');

  v := rpc_f_rab_detail(fin, g1, false);
  select coalesce(sum(i.subtotal), 0) into t_expect from program_items i where i.program_id in (a, b);
  perform test.ok((v ->> 'total')::numeric = t_expect, 'D-52 total = jumlah subtotal program Diajukan (Draft tidak dihitung)', (v ->> 'total') || ' vs ' || t_expect);
  perform test.ok((v ->> 'program_count')::int = 2 and (v ->> 'draft_count')::int = 1 and (v ->> 'member_count')::int = 3, 'D-52 jumlah program Diajukan/Draft');
  perform test.ok((select sum((x ->> 'total')::numeric) from jsonb_array_elements(v -> 'per_divisi') x) = t_expect, 'D-52 jumlah per divisi = total');
  perform test.ok((select sum((x ->> 'total')::numeric) from jsonb_array_elements(v -> 'per_kategori_baris') x) = t_expect, 'D-52 jumlah per kategori kebutuhan = total');
  perform test.ok((select sum((x ->> 'total')::numeric) from jsonb_array_elements(v -> 'programs') x where x ->> 'status' = 'diajukan') = t_expect, 'D-52 jumlah total program = total');
  perform test.ok(jsonb_array_length(v -> 'items') = (select count(*) from program_items where program_id in (a, b, c)), 'D-52 rincian item = semua item anggota');
  perform test.ok(jsonb_array_length(v -> 'per_divisi') = (select count(distinct division_id) from programs where id in (a, b, c)), 'D-52 per divisi lengkap');
  perform test.ok((select bool_and((x ->> 'total')::numeric = (select coalesce(sum(subtotal), 0) from program_items where program_id = (x ->> 'id')::uuid)) from jsonb_array_elements(v -> 'programs') x), 'D-52 total setiap program = jumlah subtotalnya');
  perform test.ok((rpc_f_rab_list(fin) -> 'groups' -> 0 ->> 'total')::numeric = t_expect or exists (select 1 from jsonb_array_elements(rpc_f_rab_list(fin) -> 'groups') x where (x ->> 'id')::bigint = g1 and (x ->> 'total')::numeric = t_expect), 'D-52 daftar menampilkan total yang sama');
  perform test.ok((rpc_f_rab_map(fin) -> a::text ->> 'id')::bigint = g1 and (rpc_f_rab_map(fin) -> c::text ->> 'name') = 'Uji JAKIM 2027', 'D-52 penanda Konsolidasi untuk anggota');

  -- Dashboard & data program tidak berubah
  perform test.ok(public._overview_finance() = dash, 'D-52 angka Dashboard Finance tidak berubah');
  perform test.ok((select count(*) from programs) = n_prog, 'D-52 tidak ada program yang bertambah/berkurang');

  -- Satu program hanya satu gabungan
  g2 := (rpc_f_rab_save(fin, null, 'Uji Seragam 2027', null) ->> 'id')::bigint;
  perform test.expect_error(format('select rpc_f_rab_add(%L, %s, %L)', fin, g2, jsonb_build_array(d, a)), 'VALIDATION:programs:Program sudah masuk RAB Gabungan lain', 'D-52 program yang sudah di gabungan lain ditolak');
  perform test.ok(not exists (select 1 from consolidation_members where group_id = g2), 'D-52 penolakan tidak menambah apa pun (semua atau tidak sama sekali)');
  perform rpc_f_rab_add(fin, g2, jsonb_build_array(d));
  perform test.ok(exists (select 1 from jsonb_array_elements(rpc_f_rab_candidates(fin, g2)) x where (x ->> 'id')::uuid = a and (x -> 'other_group' ->> 'id')::bigint = g1), 'D-52 pop-up menandai program milik gabungan lain');
  perform test.ok(not exists (select 1 from jsonb_array_elements(rpc_f_rab_candidates(fin, g2)) x where (x ->> 'id')::uuid = d), 'D-52 pop-up tidak memuat anggota sendiri');
  perform test.ok(jsonb_array_length(rpc_f_rab_candidates(fin, g2)) = n_prog - 1, 'D-52 pop-up memuat semua program lain');

  -- Keluarkan & masukkan lagi
  perform rpc_f_rab_remove(fin, g1, b::text);
  v := rpc_f_rab_detail(fin, g1, false);
  perform test.ok((v ->> 'program_count')::int = 1 and exists (select 1 from jsonb_array_elements(v -> 'excluded') x where (x ->> 'id')::uuid = b), 'D-52 keluarkan: pindah ke "bukan bagian gabungan ini"');
  perform test.ok(exists (select 1 from programs where id = b), 'D-52 program yang dikeluarkan tidak dihapus');
  perform test.ok((v ->> 'total')::numeric = (select coalesce(sum(subtotal), 0) from program_items where program_id = a), 'D-52 total menyesuaikan setelah dikeluarkan');
  perform test.ok(exists (select 1 from audit_log where action = 'consolidation_remove' and entity_id = g1::text and actor_role = 'finance'), 'D-52 keluarkan tercatat di Log');
  perform test.ok((select (x ->> 'excluded')::boolean from jsonb_array_elements(rpc_f_rab_candidates(fin, g1)) x where (x ->> 'id')::uuid = b), 'D-52 pop-up menandai "pernah dikeluarkan"');
  perform test.expect_error(format('select rpc_f_rab_remove(%L, %s, %L)', fin, g1, b), 'NOT_FOUND', 'D-52 keluarkan program yang bukan anggota ditolak');
  perform rpc_f_rab_add(fin, g1, jsonb_build_array(b));
  perform test.ok(not exists (select 1 from consolidation_exclusions where group_id = g1 and program_id = b) and (rpc_f_rab_detail(fin, g1, false) ->> 'total')::numeric = t_expect, 'D-52 masukkan lagi: total kembali');
  perform test.ok(public._overview_finance() = dash, 'D-52 Dashboard tetap sama setelah keluarkan/masukkan');

  -- Ubah nama, export
  perform rpc_f_rab_save(fin, g1, 'Uji JAKIM 2027 (Maret)', 'Kunjungan JAKIM, Maret');
  perform test.ok(exists (select 1 from audit_log where action = 'consolidation_update' and entity_id = g1::text and (old_data ->> 'group_name') = 'Uji JAKIM 2027'), 'D-52 ubah nama tercatat (nama lama tersimpan)');
  perform test.expect_error(format('select rpc_f_rab_save(%L, %s, %L, null)', fin, g1, 'UJI SERAGAM 2027'), 'VALIDATION:name', 'D-52 ubah nama ke nama gabungan lain ditolak');
  perform rpc_f_rab_detail(fin, g1, true);
  perform test.ok(exists (select 1 from audit_log where action = 'export' and entity_type = 'consolidation' and entity_id = g1::text), 'D-52 unduh Excel tercatat di Log');

  -- Program anggota dihapus -> otomatis keluar + Log sistem
  v := rpc_save_program(pd, test.prog(null, jsonb_build_array(test.it('Item Gabungan', 2, 1000)), null, true, 'Uji Anggota Dihapus'));
  perform rpc_f_rab_add(fin, g1, jsonb_build_array(v ->> 'id'));
  perform rpc_delete_program(pd, v ->> 'id', null);
  perform test.ok(not exists (select 1 from consolidation_members where program_id = (v ->> 'id')::uuid), 'D-52 program dihapus otomatis keluar dari gabungan');
  perform test.ok(exists (select 1 from audit_log where action = 'consolidation_remove' and actor_role = 'system' and old_data ->> 'nama_program' = 'Uji Anggota Dihapus'), 'D-52 penghapusan anggota tercatat di Log');
  perform test.ok((rpc_f_rab_detail(fin, g1, false) ->> 'total')::numeric = t_expect, 'D-52 total kembali setelah anggota dihapus');

  -- Hapus gabungan: program tetap ada
  perform rpc_f_rab_delete(fin, g1);
  perform test.ok(not exists (select 1 from consolidation_groups where id = g1) and not exists (select 1 from consolidation_members where group_id = g1), 'D-52 hapus RAB Gabungan');
  perform test.ok(exists (select 1 from programs where id = a) and exists (select 1 from programs where id = b) and exists (select 1 from programs where id = c), 'D-52 hapus RAB Gabungan tidak menghapus program');
  perform test.ok(exists (select 1 from audit_log where action = 'consolidation_delete' and entity_id = g1::text and jsonb_array_length(old_data -> 'programs') = 3), 'D-52 hapus tercatat beserta daftar programnya');
  perform test.expect_error(format('select rpc_f_rab_delete(%L, %s)', fin, g1), 'NOT_FOUND', 'D-52 hapus gabungan yang sudah tidak ada');
  perform rpc_f_rab_delete(fin, g2);
  perform test.ok(public._overview_finance() = dash, 'D-52 Dashboard tetap sama di akhir');

  delete from audit_log where entity_type = 'consolidation' or (action = 'delete' and old_data ->> 'nama_program' = 'Uji Anggota Dihapus');
  delete from notifications where program_name = 'Uji Anggota Dihapus';
end $$;

-- =====================================================================
-- D-53: RAB Gabungan tahap 2 - saran otomatis
-- =====================================================================
set role anon;
select test.expect_denied('select * from public.consolidation_dismissed limit 1', 'D-53 tabel saran diabaikan tertutup');
select test.expect_denied($q$select public._rab_suggest()$q$, 'D-53 pembantu _rab_suggest tertutup');
select test.expect_denied($q$select * from public._rab_tokens('x')$q$, 'D-53 pembantu _rab_tokens tertutup');
select test.expect_error($q$select rpc_f_rab_suggestions('tebakan')$q$, 'AUTH_EXPIRED', 'D-53 saran dengan token acak ditolak');
select test.expect_error(format('select rpc_f_rab_suggestions(%L)', current_setting('test.tok_pd52')), 'FORBIDDEN', 'D-53 sesi divisi tidak bisa membaca saran');
select test.expect_error(format('select rpc_f_rab_dismiss(%L, %L, %L)', current_setting('test.tok_pd52'), 'jakim', 'JAKIM'), 'FORBIDDEN', 'D-53 sesi divisi tidak bisa mengabaikan saran');
reset role;

-- Kata khas: kata umum, bulan, angka, dan kata < 3 huruf dibuang; huruf-angka menempel dipisah
select test.ok((select string_agg(word, ' ' order by pos) from public._rab_tokens('Pengajuan Seragam Januari 2027 (Batch 1)')) = 'seragam', 'D-53 kata umum, bulan, angka dibuang');
select test.ok((select string_agg(word, ' ' order by pos) from public._rab_tokens('WM X JAKIM2027 & Training Tim Baru')) = 'jakim', 'D-53 huruf-angka menempel dipisah, kata generik dibuang');
select test.ok(public._rab_similar('seragam', 'seragamm') and public._rab_similar('jakim', 'jakkim') and not public._rab_similar('terapis', 'fisioterapi') and not public._rab_similar('tim', 'tum'), 'D-53 toleransi salah ketik ringan (bukan kata pendek/berbeda)');

do $$
declare
  fin text := current_setting('test.tok_fin52');
  dash jsonb;
  d1 smallint := (select id from divisions where code = 'business-development');
  d2 smallint := (select id from divisions where code = 'hr-pd');
  d3 smallint := (select id from divisions where code = 'brand-communication');
  d4 smallint := (select id from divisions where code = 'hr-ga-purchasing');
  c smallint := (select min(id) from program_categories);
  j1 uuid; j2 uuid; j3 uuid; s1 uuid; s2 uuid; s3 uuid; k1 uuid; k2 uuid; jb uuid; jc uuid;
  v jsonb; f jsonb; g bigint; n_groups int;
begin
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d1, 'Event JAKIM 2027', c, 3, 'Uji Saran') returning id into j1;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d2, 'WM X JAKIM 2027', c, 3, 'Uji Saran') returning id into j2;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama, status, tanggal_pengajuan) values (d3, 'JAKIM 2027', c, 3, 'Uji Saran', 'diajukan', current_date) returning id into j3;
  insert into program_items (program_id, urutan, uraian, qty, satuan, harga_satuan) values (j3, 1, 'Media', 2, 'paket', 1500000);
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d4, 'Pengajuan Seragam Zulu Januari 2027', c, 1, 'Uji Saran') returning id into s1;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d4, 'Pengajuan Seragam Zulu Februari 2027', c, 2, 'Uji Saran') returning id into s2;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d4, 'Pengajuan Seragamm Zulu Maret 2027', c, 3, 'Uji Saran') returning id into s3;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d2, 'Bingkisan Qwerty Karyawan', c, 4, 'Uji Saran') returning id into k1;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d4, 'Vaksinasi Asdfgh Karyawan', c, 5, 'Uji Saran') returning id into k2;
  dash := public._overview_finance();   -- sesudah program uji dibuat: setelah ini RAB Gabungan tidak boleh mengubah Dashboard

  v := rpc_f_rab_suggestions(fin);
  select x into f from jsonb_array_elements(v -> 'fresh') x where x -> 'programs' @> jsonb_build_array(jsonb_build_object('id', j1));
  perform test.ok(f is not null and (f ->> 'name') = 'JAKIM 2027' and jsonb_array_length(f -> 'programs') = 3
                  and f -> 'programs' @> jsonb_build_array(jsonb_build_object('id', j2), jsonb_build_object('id', j3)), 'D-53 saran JAKIM: 3 program lintas divisi, nama "JAKIM 2027"', coalesce(f::text, 'tidak ada'));
  perform test.ok((f ->> 'total')::numeric = 3000000 and (f ->> 'division_count')::int = 3, 'D-53 total saran hanya program Diajukan (3 divisi)');
  select x into f from jsonb_array_elements(v -> 'fresh') x where x -> 'programs' @> jsonb_build_array(jsonb_build_object('id', s1));
  perform test.ok(f is not null and jsonb_array_length(f -> 'programs') = 3 and f -> 'programs' @> jsonb_build_array(jsonb_build_object('id', s3)) and (f ->> 'name') like 'Seragam Zulu%',
                  'D-53 saran Seragam: 3 bulan, termasuk salah ketik "Seragamm"', coalesce(f::text, 'tidak ada'));
  perform test.ok(not exists (select 1 from jsonb_array_elements(v -> 'fresh') x
                              where x -> 'programs' @> jsonb_build_array(jsonb_build_object('id', k1), jsonb_build_object('id', k2))),
                  'D-53 hanya satu kata biasa yang sama (Karyawan) tidak disarankan');
  perform test.ok((select count(*) = count(distinct p ->> 'id') from jsonb_array_elements(v -> 'fresh') x, jsonb_array_elements(x -> 'programs') p),
                  'D-53 satu program hanya muncul di satu saran');
  perform test.ok((v ->> 'count')::int = jsonb_array_length(v -> 'fresh') + coalesce((select sum(jsonb_array_length(x -> 'programs')) from jsonb_array_elements(v -> 'for_group') x), 0)
                  and rpc_f_rab_suggest_count(fin) = (v ->> 'count')::int, 'D-53 angka di menu = jumlah saran');

  -- Abaikan & kembalikan
  perform rpc_f_rab_dismiss(fin, 'jakim', 'JAKIM 2027');
  v := rpc_f_rab_suggestions(fin);
  perform test.ok(not exists (select 1 from jsonb_array_elements(v -> 'fresh') x where x -> 'programs' @> jsonb_build_array(jsonb_build_object('id', j1)))
                  and v -> 'dismissed' @> '[{"signature":"jakim","label":"JAKIM 2027"}]', 'D-53 abaikan: saran hilang & masuk daftar diabaikan');
  perform test.expect_error(format('select rpc_f_rab_dismiss(%L, %L, %L)', fin, 'a;drop', 'x'), 'VALIDATION:signature', 'D-53 kunci saran tidak valid ditolak');
  perform rpc_f_rab_undismiss(fin, 'jakim');
  perform test.ok(exists (select 1 from jsonb_array_elements(rpc_f_rab_suggestions(fin) -> 'fresh') x where x -> 'programs' @> jsonb_build_array(jsonb_build_object('id', j1))), 'D-53 kembalikan: saran muncul lagi');
  perform test.ok((select count(*) from audit_log where action in ('consolidation_dismiss', 'consolidation_undismiss') and new_data ->> 'signature' = 'jakim') = 2, 'D-53 abaikan/kembalikan tercatat di Log');
  perform test.expect_error(format('select rpc_f_rab_undismiss(%L, %L)', fin, 'jakim'), 'NOT_FOUND', 'D-53 kembalikan yang tidak diabaikan ditolak');

  -- Terima saran A (satu transaksi)
  n_groups := (select count(*) from consolidation_groups);
  g := (rpc_f_rab_save(fin, null, 'Uji Gabungan Lain', null) ->> 'id')::bigint;
  perform rpc_f_rab_add(fin, g, jsonb_build_array(s1));
  perform test.expect_error(format('select rpc_f_rab_create_from_suggestion(%L, %L, null, %L)', fin, 'Uji Seragam Gagal', jsonb_build_array(s1, s2)), 'VALIDATION:programs', 'D-53 terima saran berisi program milik gabungan lain ditolak');
  perform test.ok(not exists (select 1 from consolidation_groups where name = 'Uji Seragam Gagal'), 'D-53 penolakan: gabungan tidak ikut terbuat (semua atau tidak sama sekali)');
  perform rpc_f_rab_delete(fin, g);
  v := rpc_f_rab_create_from_suggestion(fin, 'JAKIM 2027', 'Kunjungan JAKIM', jsonb_build_array(j1, j2, j3));
  g := (v ->> 'id')::bigint;
  perform test.ok((select count(*) from consolidation_members where group_id = g) = 3, 'D-53 terima saran: RAB Gabungan dibuat berisi 3 program');
  perform test.ok((select count(*) from audit_log where entity_id = g::text and action in ('consolidation_create', 'consolidation_add') and new_data ->> 'via' = 'saran otomatis') = 2, 'D-53 Log mencatat "dari saran otomatis"');
  perform test.ok(not exists (select 1 from jsonb_array_elements(rpc_f_rab_suggestions(fin) -> 'fresh') x where x -> 'programs' @> jsonb_build_array(jsonb_build_object('id', j1))), 'D-53 saran yang sudah diterima tidak muncul lagi');

  -- Saran B: program baru yang cocok dengan gabungan yang ada
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d1, 'Dokumentasi JAKIM 2027', c, 3, 'Uji Saran') returning id into jb;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d2, 'Transport Jakim Delegasi', c, 3, 'Uji Saran') returning id into jc;
  dash := public._overview_finance();   -- 2 program uji baru (draft) mengubah jumlah draft; sesudah ini tidak boleh berubah lagi
  v := rpc_f_rab_suggestions(fin);
  select x into f from jsonb_array_elements(v -> 'for_group') x where (x ->> 'group_id')::bigint = g;
  perform test.ok(f is not null and jsonb_array_length(f -> 'programs') = 2 and f -> 'programs' @> jsonb_build_array(jsonb_build_object('id', jb, 'why', jsonb_build_array('JAKIM'))), 'D-53 saran tambahan untuk JAKIM 2027 (dengan alasan)', coalesce(f::text, 'tidak ada'));
  perform test.ok(not exists (select 1 from jsonb_array_elements(v -> 'fresh') x, jsonb_array_elements(x -> 'programs') p where (p ->> 'id')::uuid in (jb, jc)), 'D-53 saran tambahan tidak muncul lagi sebagai saran baru');
  perform rpc_f_rab_reject(fin, g, jc::text);
  perform test.ok(exists (select 1 from consolidation_exclusions where group_id = g and program_id = jc)
                  and not (rpc_f_rab_suggestions(fin) -> 'for_group' @> jsonb_build_array(jsonb_build_object('programs', jsonb_build_array(jsonb_build_object('id', jc))))), 'D-53 tolak: masuk "bukan bagian" & tidak disarankan lagi');
  perform test.ok(exists (select 1 from audit_log where action = 'consolidation_reject' and entity_id = g::text), 'D-53 tolak tercatat di Log');
  perform test.expect_error(format('select rpc_f_rab_reject(%L, %s, %L)', fin, g, j1), 'VALIDATION:program', 'D-53 tolak program yang sudah anggota ditolak');
  perform rpc_f_rab_add_suggested(fin, g, jsonb_build_array(jb));
  perform test.ok(exists (select 1 from consolidation_members where group_id = g and program_id = jb)
                  and exists (select 1 from audit_log where action = 'consolidation_add' and entity_id = g::text and new_data ->> 'via' = 'saran otomatis' and new_data -> 'programs' @> jsonb_build_array(jsonb_build_object('id', jb))), 'D-53 tambahkan dari saran: masuk & tercatat');

  perform test.ok(public._overview_finance() = dash, 'D-53 angka Dashboard tidak berubah');

  -- Bersihkan
  perform rpc_f_rab_delete(fin, g);
  delete from programs where pic_nama = 'Uji Saran';
  delete from consolidation_dismissed;
  delete from audit_log where entity_type = 'consolidation';
end $$;

-- D-53a: saran tambahan diperketat (satu kata milik satu anggota saja tidak cukup)
do $$
declare
  fin text := current_setting('test.tok_fin52');
  d1 smallint := (select id from divisions where code = 'business-development');
  d2 smallint := (select id from divisions where code = 'hr-pd');
  c smallint := (select min(id) from program_categories);
  m1 uuid; m2 uuid; x1 uuid; x2 uuid; w1 uuid; w2 uuid; y1 uuid; y2 uuid; g1 bigint; g2 bigint; v jsonb; f1 jsonb; f2 jsonb;
begin
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d1, 'Plokmn Alfa Terapis', c, 1, 'Uji Saran53a') returning id into m1;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d2, 'Plokmn Beta Gudang', c, 2, 'Uji Saran53a') returning id into m2;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d2, 'Rekrutmen Terapis Zxcvbn', c, 3, 'Uji Saran53a') returning id into x1;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d1, 'Logistik Plokmn Delegasi', c, 4, 'Uji Saran53a') returning id into x2;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d1, 'Wqazx Hjklm Survei', c, 5, 'Uji Saran53a') returning id into w1;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d2, 'Wqazx Hjklm Desain', c, 6, 'Uji Saran53a') returning id into w2;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d1, 'Wqazx Hjklm Promosi', c, 7, 'Uji Saran53a') returning id into y1;
  insert into programs (division_id, nama_program, program_category_id, periode_bulan, pic_nama) values (d2, 'Wqazx Lorem Satuan', c, 8, 'Uji Saran53a') returning id into y2;
  g1 := (rpc_f_rab_save(fin, null, 'Plokmn 2027', null) ->> 'id')::bigint;
  perform rpc_f_rab_add(fin, g1, jsonb_build_array(m1, m2));
  g2 := (rpc_f_rab_save(fin, null, 'Proyek Uji Gabungan', null) ->> 'id')::bigint;
  perform rpc_f_rab_add(fin, g2, jsonb_build_array(w1, w2));

  v := rpc_f_rab_suggestions(fin);
  select x -> 'programs' into f1 from jsonb_array_elements(v -> 'for_group') x where (x ->> 'group_id')::bigint = g1;
  select x -> 'programs' into f2 from jsonb_array_elements(v -> 'for_group') x where (x ->> 'group_id')::bigint = g2;
  perform test.ok(coalesce(f1 @> jsonb_build_array(jsonb_build_object('id', x2, 'why', jsonb_build_array('Plokmn'))), false),
                  'D-53a program yang memuat kata nama gabungan disarankan', coalesce(f1::text, 'tidak ada'));
  perform test.ok(not coalesce(f1 @> jsonb_build_array(jsonb_build_object('id', x1)), false),
                  'D-53a kata milik SATU anggota saja (Terapis) tidak cukup untuk disarankan', coalesce(f1::text, 'tidak ada'));
  perform test.ok(coalesce(f2 @> jsonb_build_array(jsonb_build_object('id', y1)), false),
                  'D-53a berbagi 2 kata inti anggota disarankan walau nama gabungan berbeda', coalesce(f2::text, 'tidak ada'));
  perform test.ok(not coalesce(f2 @> jsonb_build_array(jsonb_build_object('id', y2)), false),
                  'D-53a hanya 1 kata inti biasa tidak disarankan', coalesce(f2::text, 'tidak ada'));

  perform rpc_f_rab_delete(fin, g1);
  perform rpc_f_rab_delete(fin, g2);
  delete from programs where pic_nama = 'Uji Saran53a';
  delete from audit_log where entity_type = 'consolidation';
end $$;

-- Bersihkan alat uji dan kembalikan PIN seperti sebelum tes
update divisions d set pin_hash = b.pin_hash, pin_updated_at = b.pin_updated_at from _pin_backup b where b.id = d.id;
delete from app_settings where key = 'finance_pin_hash' and not exists (select 1 from _master_backup);
update app_settings set value = (select value from _master_backup) where key = 'finance_pin_hash' and exists (select 1 from _master_backup);
delete from sessions;
drop schema test cascade;

\echo '=============================================='
\echo ' SEMUA TES SQL LULUS'
\echo '=============================================='

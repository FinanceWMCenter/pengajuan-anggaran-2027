-- =====================================================================
-- 95_data_demo.sql  -  DATA DEMO LENGKAP satu tahun (Januari-Desember) untuk uji coba fitur & presentasi (D-55)
--
-- Isi (semua nama orang FIKTIF, semua angka contoh):
--  * Program SEMUA divisi di SETIAP bulan, sesuai pekerjaan divisinya, sebagian masih Draft.
--  * Dibuat lewat fungsi aplikasi yang sama dengan yang dipakai divisi & Finance, sehingga Log, notifikasi,
--    riwayat revisi, dan aturan validasi ikut terisi seperti pemakaian asli:
--      - divisi mengubah program yang sudah Diajukan (Finance dapat notifikasi),
--      - Draft yang kemudian diajukan,
--      - revisi Finance (ubah / hapus / tambah item, dengan alasan; divisi dapat notifikasi),
--      - program yang dihapus divisi dan yang dihapus Finance (dengan alasan).
--  * RAB Gabungan: beberapa gabungan lintas divisi, satu dibuat dari saran otomatis, satu program dikeluarkan,
--    satu saran ditolak, satu saran diabaikan, dan beberapa saran baru (mis. JAKIM) menunggu ditinjau Finance.
--  * Tanggal Log & tanggal pengajuan disebar sejak 18 November 2026 (jam kerja WIB) sampai kemarin.
--  * Penanda: program created_by_name = 'Data Demo', catatan RAB Gabungan diawali 'Data demo', pelaku di Log 'Data Demo'.
--
-- TIDAK mengubah PIN, divisi, kategori, atau pengaturan.
-- PENGAMAN:
--  * Tidak melakukan apa pun sampai kata 'TIDAK' di baris "konfirmasi" diganti 'YA'.
--  * Berhenti bila sudah ada program yang BUKAN data demo (data asli tidak akan tercampur).
--  * Berhenti bila ada kategori yang dipakai data demo tetapi tidak ada / nonaktif di Master Kategori.
--  * Satu blok: gagal satu langkah, batal semua (database kembali seperti sebelum dijalankan).
-- Aman dijalankan ulang: data demo lama dihapus lalu dibuat ulang.
-- Menghapus data demo saja: 96_hapus_data_demo.sql. Mengosongkan semua pengajuan (PIN tetap): 97_reset_pengajuan.sql.
-- Butuh: 01-05, 05b_rab_gabungan.sql, 05c_rab_saran.sql.
-- =====================================================================

do $$
declare
  konfirmasi text := 'TIDAK';   -- <== ganti menjadi 'YA' untuk membuat data demo
  v_data     jsonb;
  v_missing  text;
  v_tok      jsonb := '{}'::jsonb;   -- kode divisi -> token sesi demo
  v_fin      text := 'demo-finance-' || encode(extensions.gen_random_bytes(16), 'hex');
  v_t        text;
  v_ids      jsonb := '{}'::jsonb;   -- "kode|nama|bulan" -> id program
  v_log0     bigint := coalesce((select max(id) from public.audit_log), 0);
  v_notif0   bigint := coalesce((select max(id) from public.notifications), 0);
  v_hist0    bigint := coalesce((select max(id) from public.program_item_history), 0);
  v_old_prog text[];
  v_old_grp  text[];
  v_p        jsonb;
  v_items    jsonb;
  v_g        bigint;
  v_f        jsonb;
  v_day0     date := date '2026-11-18';
  v_days     int;
  r          record;
  n_prog     int; n_draft int; n_grp int; n_sug int;
begin
  if konfirmasi <> 'YA' then
    raise exception 'Belum dikonfirmasi. Ganti ''TIDAK'' menjadi ''YA'' di baris konfirmasi bila yakin ingin membuat data demo.';
  end if;
  if to_regclass('public.consolidation_groups') is null or to_regclass('public.consolidation_dismissed') is null then
    raise exception 'Fitur RAB Gabungan belum terpasang. Jalankan 05b_rab_gabungan.sql dan 05c_rab_saran.sql dulu.';
  end if;
  if exists (select 1 from public.programs where created_by_name is distinct from 'Data Demo') then
    raise exception 'Sudah ada program yang BUKAN data demo. Data demo TIDAK dibuat agar tidak tercampur data asli. Bila semua isinya memang data uji, kosongkan dulu dengan 97_reset_pengajuan.sql.';
  end if;
  if exists (select 1 from public.consolidation_groups where note is null or note not like 'Data demo%') then
    raise exception 'Sudah ada RAB Gabungan yang bukan data demo. Data demo TIDAK dibuat. Kosongkan dulu dengan 97_reset_pengajuan.sql bila itu data uji.';
  end if;

  -- ------------------------------------------------------------------
  -- 0) Hapus data demo lama (sama dengan 96_hapus_data_demo.sql)
  -- ------------------------------------------------------------------
  select coalesce(array_agg(distinct x.id), '{}') into v_old_prog
  from (select id::text as id from public.programs where created_by_name = 'Data Demo'
        union
        select entity_id from public.audit_log where actor_name = 'Data Demo' and entity_type = 'program' and entity_id is not null) x;
  select coalesce(array_agg(id::text), '{}') into v_old_grp from public.consolidation_groups where note like 'Data demo%';
  delete from public.consolidation_dismissed d
   where exists (select 1 from public.audit_log a where a.actor_name = 'Data Demo' and a.action = 'consolidation_dismiss'
                   and a.new_data ->> 'signature' = d.signature);
  delete from public.consolidation_groups where note like 'Data demo%';
  delete from public.programs where created_by_name = 'Data Demo';
  delete from public.program_item_history where program_id::text = any (v_old_prog);
  delete from public.notifications where program_id::text = any (v_old_prog);
  delete from public.audit_log
   where actor_name = 'Data Demo'
      or (entity_type = 'program' and entity_id = any (v_old_prog))
      or (entity_type = 'consolidation' and entity_id = any (v_old_grp));
  delete from public.sessions where actor_name = 'Data Demo';
  v_log0   := coalesce((select max(id) from public.audit_log), 0);
  v_notif0 := coalesce((select max(id) from public.notifications), 0);
  v_hist0  := coalesce((select max(id) from public.program_item_history), 0);

  -- ------------------------------------------------------------------
  -- 1) Daftar program demo
  --    Format kebutuhan: ["uraian", "kategori baris", qty, "satuan", harga_satuan, "catatan" | null]
  -- ------------------------------------------------------------------
  with
  demo_khusus (div, nama, kat, bulan, pic, status, items) as (values
  -- HR-PD
  ('hr-pd', 'Training Service Excellence Batch 1', 'Training', 2, 'Dewi Lestari', 'diajukan', '[
    ["Honor trainer eksternal", "Honorarium / Narasumber", 2, "hari", 4500000, null],
    ["Sewa ruang meeting hotel", "Sewa (venue, alat)", 2, "hari", 3500000, null],
    ["Snack dan makan siang peserta", "Konsumsi", 60, "porsi", 85000, "30 peserta x 2 hari"],
    ["Modul dan sertifikat", "ATK & Cetak", 30, "set", 45000, null],
    ["Transport trainer", "Transport", 2, "kali", 350000, null]]'),
  ('hr-pd', 'Training Service Excellence Batch 2', 'Training', 7, 'Dewi Lestari', 'diajukan', '[
    ["Honor trainer eksternal", "Honorarium / Narasumber", 2, "hari", 4500000, null],
    ["Sewa ruang meeting hotel", "Sewa (venue, alat)", 2, "hari", 3500000, null],
    ["Snack dan makan siang peserta", "Konsumsi", 60, "porsi", 85000, "30 peserta x 2 hari"],
    ["Modul dan sertifikat", "ATK & Cetak", 30, "set", 45000, null]]'),
  ('hr-pd', 'Leadership Program Supervisor Klinik', 'Training', 4, 'Andi Pratama', 'diajukan', '[
    ["Fasilitator leadership", "Honorarium / Narasumber", 3, "hari", 6000000, null],
    ["Paket meeting fullboard", "Sewa (venue, alat)", 3, "hari", 9500000, "termasuk makan"],
    ["Hotel peserta luar kota", "Akomodasi", 8, "orang", 1650000, "2 malam"],
    ["Tiket pesawat peserta cabang", "Transport", 8, "orang", 1800000, null],
    ["Buku dan assessment DISC", "ATK & Cetak", 20, "set", 275000, null]]'),
  ('hr-pd', 'Onboarding Karyawan Baru Q1', 'Training', 3, 'Andi Pratama', 'diajukan', '[
    ["Welcome kit karyawan baru", "Merchandise", 25, "paket", 175000, null],
    ["Konsumsi sesi onboarding", "Konsumsi", 25, "porsi", 60000, null],
    ["Cetak buku panduan karyawan", "ATK & Cetak", 25, "pcs", 40000, null]]'),
  ('hr-pd', 'Langganan Platform E-Learning', 'Pengembangan Sistem / IT', 1, 'Dewi Lestari', 'diajukan', '[
    ["Lisensi LMS tahunan", "Software & Langganan", 1, "paket", 18000000, "150 pengguna"],
    ["Produksi video materi internal", "Jasa", 6, "kali", 1500000, null]]'),
  ('hr-pd', 'Workshop Public Speaking', 'Training', 9, 'Andi Pratama', 'draft', '[
    ["Honor narasumber", "Honorarium / Narasumber", 1, "hari", 3000000, null],
    ["Snack peserta", "Konsumsi", 25, "porsi", 35000, null],
    ["Sertifikat peserta", null, 25, "lembar", null, "harga belum dicek"]]'),
  -- HR-EB
  ('hr-eb', 'Medical Check Up Tahunan Karyawan', 'Kesejahteraan Karyawan', 3, 'Rina Marlina', 'diajukan', '[
    ["Paket MCU basic", "Jasa", 180, "orang", 450000, null],
    ["Paket MCU eksekutif (manajer)", "Jasa", 15, "orang", 1250000, null],
    ["Transport tim MCU ke cabang", "Transport", 6, "kali", 500000, null]]'),
  ('hr-eb', 'Family Gathering 2027', 'Event', 6, 'Rina Marlina', 'diajukan', '[
    ["Sewa venue outdoor", "Sewa (venue, alat)", 1, "hari", 25000000, null],
    ["Konsumsi karyawan dan keluarga", "Konsumsi", 450, "porsi", 95000, null],
    ["Bus pariwisata", "Transport", 8, "unit", 3200000, null],
    ["Event organizer dan MC", "Jasa", 1, "paket", 18000000, null],
    ["Doorprize", "Merchandise", 1, "paket", 15000000, null],
    ["Kaos seragam acara", "Merchandise", 450, "pcs", 65000, null]]'),
  ('hr-eb', 'Perlengkapan Program Wellness Karyawan', 'Kesejahteraan Karyawan', 2, 'Rina Marlina', 'diajukan', '[
    ["Matras yoga dan perlengkapan", "Peralatan / Aset", 30, "pcs", 150000, null],
    ["Speaker portable untuk senam", "Peralatan / Aset", 2, "unit", 1750000, null]]'),
  ('hr-eb', 'Bingkisan Hari Raya Karyawan', 'Kesejahteraan Karyawan', 3, 'Fitri Handayani', 'diajukan', '[
    ["Parcel lebaran", "Merchandise", 210, "paket", 250000, null],
    ["Ongkos kirim ke cabang", "Transport", 12, "kali", 300000, null]]'),
  ('hr-eb', 'Apresiasi Karyawan Berprestasi', 'Kesejahteraan Karyawan', 12, 'Fitri Handayani', 'diajukan', '[
    ["Plakat dan sertifikat", "ATK & Cetak", 15, "pcs", 350000, null],
    ["Voucher hadiah", "Merchandise", 15, "pcs", 1000000, null],
    ["Gala dinner", "Konsumsi", 60, "porsi", 250000, null]]'),
  ('hr-eb', 'Vaksinasi Influenza Karyawan', 'Kesejahteraan Karyawan', 10, 'Rina Marlina', 'draft', '[
    ["Vaksin influenza", "Jasa", 200, "orang", 225000, null]]'),
  -- HR-TA
  ('hr-ta', 'Job Fair Kampus Fisioterapi', 'Rekrutmen', 3, 'Bayu Setiawan', 'diajukan', '[
    ["Sewa booth job fair", "Sewa (venue, alat)", 3, "kali", 3500000, "3 kampus"],
    ["Banner dan brosur rekrutmen", "ATK & Cetak", 3, "paket", 1200000, null],
    ["Transport dan uang makan tim", "Transport", 3, "kali", 750000, null],
    ["Merchandise untuk kandidat", "Merchandise", 150, "pcs", 30000, null]]'),
  ('hr-ta', 'Iklan Lowongan Job Portal', 'Rekrutmen', 1, 'Bayu Setiawan', 'diajukan', '[
    ["Paket iklan premium job portal", "Software & Langganan", 12, "bulan", 2500000, null],
    ["Boost iklan media sosial", "Promosi / Iklan", 6, "kali", 1000000, null]]'),
  ('hr-ta', 'Iklan Lowongan Job Portal - salah input', 'Rekrutmen', 2, 'Bayu Setiawan', 'draft', '[
    ["Paket iklan premium job portal", "Software & Langganan", 12, "bulan", 2500000, null]]'),
  ('hr-ta', 'Psikotes & Assessment Kandidat', 'Rekrutmen', 4, 'Bayu Setiawan', 'diajukan', '[
    ["Psikotes online", "Jasa", 120, "orang", 150000, null],
    ["Assessment center kandidat supervisor", "Jasa", 8, "orang", 1750000, null]]'),
  ('hr-ta', 'Rekrutmen Fisioterapis Cabang Baru', 'Rekrutmen', 8, 'Lia Kurniasih', 'diajukan', '[
    ["Iklan lowongan lokal", "Promosi / Iklan", 2, "paket", 1500000, null],
    ["Tiket dan hotel interview luar kota", "Transport", 2, "kali", 3500000, null],
    ["Medical check up pra-kerja", "Jasa", 10, "orang", 450000, null]]'),
  ('hr-ta', 'Employer Branding Konten Karier', 'Kampanye & Promosi', 10, 'Lia Kurniasih', 'draft', '[
    ["Produksi video Kerja di WM Center", "Jasa", 1, "paket", 12000000, null]]'),
  -- HR-GA / Purchasing
  ('hr-ga-purchasing', 'Pengadaan Bed Terapi Elektrik', 'Pengadaan Barang & Aset', 2, 'Hendra Wijaya', 'diajukan', '[
    ["Bed terapi elektrik 3 section", "Peralatan / Aset", 6, "unit", 14500000, null],
    ["Ongkos kirim dan instalasi", "Transport", 1, "paket", 2500000, null]]'),
  ('hr-ga-purchasing', 'Renovasi Ruang Tunggu Cabang', 'Renovasi & Pemeliharaan', 5, 'Hendra Wijaya', 'diajukan', '[
    ["Jasa renovasi interior", "Jasa", 1, "paket", 45000000, null],
    ["Sofa ruang tunggu", "Peralatan / Aset", 4, "set", 4500000, null],
    ["Pengecatan ulang dinding", "Jasa", 127.5, "m2", 55000, null]]'),
  ('hr-ga-purchasing', 'Servis AC Berkala Semua Cabang', 'Renovasi & Pemeliharaan', 1, 'Joko Susilo', 'diajukan', '[
    ["Servis dan cuci AC", "Jasa", 48, "unit", 175000, "4 cabang x 12 unit"],
    ["Freon dan sparepart", "Operasional", 1, "paket", 3500000, null]]'),
  ('hr-ga-purchasing', 'Servis AC Berkala Semua Cabang', 'Renovasi & Pemeliharaan', 7, 'Joko Susilo', 'diajukan', '[
    ["Servis dan cuci AC", "Jasa", 48, "unit", 175000, "4 cabang x 12 unit"],
    ["Freon dan sparepart", "Operasional", 1, "paket", 3500000, null]]'),
  ('hr-ga-purchasing', 'ATK & Perlengkapan Kantor Semester 1', 'Pengadaan Barang & Aset', 1, 'Joko Susilo', 'diajukan', '[
    ["Kertas A4", "ATK & Cetak", 60, "rim", 52000, null],
    ["Toner printer", "ATK & Cetak", 12, "pcs", 650000, null],
    ["Alat tulis kantor", "ATK & Cetak", 1, "paket", 4500000, null],
    ["Tinta isi ulang printer", "ATK & Cetak", 2.5, "botol", 33333, null]]'),
  ('hr-ga-purchasing', 'Seragam Terapis & Staf', 'Pengadaan Barang & Aset', 4, 'Hendra Wijaya', 'diajukan', '[
    ["Seragam terapis (2 stel per orang)", "Perlengkapan", 160, "pcs", 185000, null],
    ["Seragam staf front office", "Perlengkapan", 40, "pcs", 210000, null]]'),
  ('hr-ga-purchasing', 'Transportasi & Logistik Family Gathering 2027', 'Event', 6, 'Joko Susilo', 'diajukan', '[
    ["Truk perlengkapan acara", "Transport", 2, "unit", 1500000, null],
    ["Tenda dan kursi tambahan", "Sewa (venue, alat)", 1, "paket", 7500000, null]]'),
  ('hr-ga-purchasing', 'Akomodasi & Transport Tim JAKIM', 'Event', 9, 'Hendra Wijaya', 'diajukan', '[
    ["Hotel delegasi", "Akomodasi", 8, "kamar", 1450000, "2 malam"],
    ["Sewa mobil dan sopir", "Transport", 3, "hari", 1200000, null]]'),
  ('hr-ga-purchasing', 'Perpanjangan Asuransi Aset Klinik', 'Perizinan, Legal & Kepatuhan', 11, 'Hendra Wijaya', 'draft', '[
    ["Premi asuransi properti dan alat", "Jasa", 1, "paket", 28000000, null]]'),
  -- HR-OPS
  ('hr-ops', 'Kalibrasi Alat Fisioterapi', 'Renovasi & Pemeliharaan', 3, 'Siti Rahmawati', 'diajukan', '[
    ["Kalibrasi alat elektroterapi", "Jasa", 24, "unit", 650000, null],
    ["Sertifikat kalibrasi", "Perizinan & Legal", 24, "pcs", 100000, null]]'),
  ('hr-ops', 'Audit SOP Operasional Cabang', 'Riset & Pengembangan Layanan', 6, 'Siti Rahmawati', 'diajukan', '[
    ["Transport dan akomodasi tim audit", "Transport", 4, "kali", 2500000, null],
    ["Uang harian auditor", "Operasional", 12, "hari", 300000, null]]'),
  ('hr-ops', 'Pelatihan K3 & APAR', 'Training', 8, 'Teguh Prasetyo', 'diajukan', '[
    ["Trainer K3 bersertifikat", "Honorarium / Narasumber", 1, "hari", 5000000, null],
    ["Refill APAR", "Operasional", 20, "unit", 175000, null],
    ["Konsumsi peserta", "Konsumsi", 40, "porsi", 50000, null]]'),
  ('hr-ops', 'Sistem Absensi Karyawan', 'Pengembangan Sistem / IT', 2, 'Teguh Prasetyo', 'diajukan', '[
    ["Mesin absensi face recognition", "Peralatan / Aset", 6, "unit", 3200000, null],
    ["Langganan aplikasi absensi", "Software & Langganan", 12, "bulan", 1500000, null]]'),
  -- Business Development
  ('business-development', 'Studi Kelayakan Cabang Baru Bekasi', 'Riset & Pengembangan Layanan', 2, 'Rudi Hartono', 'diajukan', '[
    ["Konsultan studi kelayakan", "Jasa", 1, "paket", 35000000, null],
    ["Survei lokasi", "Transport", 6, "kali", 400000, null]]'),
  ('business-development', 'Kerja Sama Corporate Wellness', 'Kampanye & Promosi', 4, 'Rudi Hartono', 'diajukan', '[
    ["Company profile dan proposal cetak", "ATK & Cetak", 50, "pcs", 75000, null],
    ["Jamuan meeting klien", "Konsumsi", 12, "kali", 750000, null],
    ["Demo terapi di kantor klien", "Operasional", 6, "kali", 1200000, null]]'),
  ('business-development', 'Partnership Asuransi Kesehatan', 'Perizinan, Legal & Kepatuhan', 6, 'Melinda Sari', 'diajukan', '[
    ["Review kontrak oleh konsultan hukum", "Jasa", 3, "kali", 5000000, null],
    ["Perjalanan dinas negosiasi", "Transport", 4, "kali", 1500000, null]]'),
  ('business-development', 'Pameran Health Expo 2027', 'Event', 9, 'Melinda Sari', 'diajukan', '[
    ["Sewa booth 3x3 m", "Sewa (venue, alat)", 1, "paket", 22000000, null],
    ["Desain dan produksi booth", "Jasa", 1, "paket", 15000000, null],
    ["Brosur dan flyer", "ATK & Cetak", 2000, "lembar", 1500, null],
    ["Konsumsi tim jaga booth", "Konsumsi", 24, "porsi", 50000, null]]'),
  ('business-development', 'Jamuan Delegasi JAKIM', 'Event', 9, 'Melinda Sari', 'diajukan', '[
    ["Jamuan makan malam delegasi", "Konsumsi", 20, "porsi", 350000, null],
    ["Cenderamata delegasi", "Merchandise", 8, "pcs", 750000, null]]'),
  ('business-development', 'Riset Pasar Layanan Home Visit', 'Riset & Pengembangan Layanan', 11, 'Rudi Hartono', 'draft', '[
    ["Survei online responden", "Jasa", 400, "orang", 25000, null]]'),
  -- Operation
  ('operation', 'Pembukaan Cabang Baru Bekasi', 'Event', 10, 'Agus Salim', 'diajukan', '[
    ["Alat fisioterapi set lengkap", "Peralatan / Aset", 1, "set", 185000000, null],
    ["Perizinan klinik dan PBG", "Perizinan & Legal", 1, "paket", 25000000, null],
    ["Acara grand opening", "Jasa", 1, "paket", 20000000, null]]'),
  ('operation', 'Pengadaan Alat Traksi Lumbal', 'Pengadaan Barang & Aset', 3, 'Agus Salim', 'diajukan', '[
    ["Alat traksi lumbal dan servikal", "Peralatan / Aset", 2, "unit", 38000000, null],
    ["Pelatihan penggunaan alat dari vendor", "Jasa", 1, "kali", 2500000, null]]'),
  ('operation', 'Seragam Front Office Cabang', 'Pengadaan Barang & Aset', 4, 'Wahyu Hidayat', 'diajukan', '[
    ["Seragam front office (2 stel)", "Perlengkapan", 24, "pcs", 210000, null],
    ["Name tag dan pin", "Perlengkapan", 12, "pcs", 35000, null]]'),
  ('operation', 'Maintenance Alat Terapi', 'Renovasi & Pemeliharaan', 6, 'Wahyu Hidayat', 'diajukan', '[
    ["Servis alat shockwave", "Jasa", 4, "unit", 2500000, null],
    ["Penggantian elektroda dan kabel", "Operasional", 1, "paket", 7500000, null],
    ["Solar genset cadangan", "Operasional", 37.75, "liter", 12333, "harga per liter"]]'),
  -- Brand and Communication
  ('brand-communication', 'Kampanye Hari Fisioterapi Sedunia', 'Kampanye & Promosi', 9, 'Nadia Putri', 'diajukan', '[
    ["Iklan digital Meta dan Google", "Promosi / Iklan", 1, "paket", 25000000, null],
    ["Sewa spot free screening postur di mal", "Sewa (venue, alat)", 2, "hari", 7500000, null],
    ["Merchandise kampanye", "Merchandise", 500, "pcs", 25000, null]]'),
  ('brand-communication', 'Kerja Sama KOL Kesehatan', 'Kampanye & Promosi', 3, 'Gilang Ramadhan', 'diajukan', '[
    ["Fee KOL kesehatan", "Jasa", 4, "orang", 7500000, null]]'),
  ('brand-communication', 'Press Release & Media Gathering', 'Event', 5, 'Gilang Ramadhan', 'diajukan', '[
    ["Sewa restoran untuk media", "Sewa (venue, alat)", 1, "kali", 8000000, null],
    ["Goodie bag media", "Merchandise", 30, "paket", 200000, null],
    ["Distribusi press release", "Jasa", 1, "paket", 5000000, null]]'),
  ('brand-communication', 'Merchandise Family Gathering 2027', 'Event', 6, 'Gilang Ramadhan', 'diajukan', '[
    ["Tumbler logo WM Center", "Merchandise", 450, "pcs", 45000, null],
    ["Banner dan backdrop acara", "ATK & Cetak", 1, "paket", 3500000, null]]'),
  ('brand-communication', 'Publikasi Grand Opening Tangerang Selatan', 'Kampanye & Promosi', 9, 'Nadia Putri', 'diajukan', '[
    ["Iklan media lokal", "Promosi / Iklan", 1, "paket", 12000000, null],
    ["Press release portal berita", "Jasa", 3, "kali", 2500000, null]]'),
  ('brand-communication', 'Rebranding Signage Cabang', 'Renovasi & Pemeliharaan', 8, 'Nadia Putri', 'draft', '[
    ["Signage neon box", "Peralatan / Aset", 4, "unit", 12000000, null]]'),
  -- Creative
  ('creative', 'Produksi Konten Edukasi Video', 'Kampanye & Promosi', 2, 'Kevin Tanjaya', 'diajukan', '[
    ["Videografer dan editor", "Jasa", 12, "kali", 2500000, null],
    ["Talent atau model", "Honorarium / Narasumber", 6, "orang", 1000000, null]]'),
  ('creative', 'Langganan Tools Desain', 'Pengembangan Sistem / IT', 1, 'Kevin Tanjaya', 'diajukan', '[
    ["Adobe Creative Cloud tim", "Software & Langganan", 3, "lisensi", 9000000, "per tahun"],
    ["Canva Pro Teams", "Software & Langganan", 1, "paket", 3500000, null],
    ["Stok foto dan musik", "Software & Langganan", 12, "bulan", 450000, null]]'),
  ('creative', 'Langganan Canva Pro Tim Kreatif', 'Pengembangan Sistem / IT', 1, 'Putri Ayu', 'diajukan', '[
    ["Canva Pro Teams", "Software & Langganan", 1, "paket", 3500000, null]]'),
  ('creative', 'Pengadaan Kamera & Lighting', 'Pengadaan Barang & Aset', 3, 'Putri Ayu', 'diajukan', '[
    ["Kamera mirrorless dan lensa", "Peralatan / Aset", 1, "unit", 28000000, null],
    ["Lighting kit LED", "Peralatan / Aset", 2, "set", 3500000, null],
    ["Mikrofon wireless", "Peralatan / Aset", 2, "unit", 2800000, null]]'),
  ('creative', 'Desain Materi Cetak Promosi', 'Kampanye & Promosi', 6, 'Putri Ayu', 'diajukan', '[
    ["Cetak brosur layanan", "ATK & Cetak", 5000, "lembar", 1200, null],
    ["Cetak banner roll up", "ATK & Cetak", 12, "pcs", 350000, null]]'),
  ('creative', 'Dokumentasi Family Gathering 2027', 'Event', 6, 'Kevin Tanjaya', 'diajukan', '[
    ["Fotografer dan videografer acara", "Jasa", 1, "paket", 6500000, null],
    ["Drone dokumentasi", "Sewa (venue, alat)", 1, "hari", 2500000, null],
    ["Cetak photobooth", "ATK & Cetak", 300, "lembar", 8000, null]]'),
  ('creative', 'Konten Video Hari Fisioterapi Sedunia', 'Kampanye & Promosi', 9, 'Kevin Tanjaya', 'diajukan', '[
    ["Produksi video kampanye", "Jasa", 1, "paket", 9500000, null],
    ["Talent video", "Honorarium / Narasumber", 3, "orang", 1000000, null]]'),
  ('creative', 'Dokumentasi Grand Opening Tangerang Selatan', 'Kampanye & Promosi', 9, 'Kevin Tanjaya', 'diajukan', '[
    ["Fotografer dan videografer", "Jasa", 1, "paket", 7500000, null],
    ["Live streaming media sosial", "Jasa", 1, "paket", 3500000, null]]'),
  ('creative', 'Dokumentasi Kunjungan JAKIM', 'Kampanye & Promosi', 9, 'Putri Ayu', 'draft', '[
    ["Fotografer acara", "Jasa", 1, "hari", 3500000, null],
    ["Video highlight kunjungan", "Jasa", 1, "paket", null, "menunggu penawaran"]]'),
  -- Legal and Compliance
  ('legal-compliance', 'Perpanjangan Izin Operasional Klinik', 'Perizinan, Legal & Kepatuhan', 3, 'Yohana Simanjuntak', 'draft', '[
    ["Biaya perpanjangan izin klinik", "Perizinan & Legal", 4, "paket", 3500000, null],
    ["Jasa pengurusan dokumen", "Jasa", 4, "kali", 1500000, null]]'),
  ('legal-compliance', 'Pendaftaran Merek Dagang', 'Perizinan, Legal & Kepatuhan', 5, 'Yohana Simanjuntak', 'diajukan', '[
    ["Biaya pendaftaran merek DJKI", "Perizinan & Legal", 3, "kelas", 1800000, null],
    ["Konsultan HKI", "Jasa", 1, "paket", 6000000, null]]'),
  ('legal-compliance', 'Persiapan Audit Sertifikasi JAKIM', 'Perizinan, Legal & Kepatuhan', 8, 'Yohana Simanjuntak', 'diajukan', '[
    ["Konsultan pendamping sertifikasi", "Jasa", 1, "paket", 15000000, null],
    ["Penerjemahan dokumen", "Jasa", 40, "halaman", 125000, null]]'),
  -- Finance & Data Analyst
  ('finance-data-analyst', 'Audit Laporan Keuangan Tahunan', 'Perizinan, Legal & Kepatuhan', 3, 'Fajar Nugroho', 'diajukan', '[
    ["Jasa audit kantor akuntan publik", "Jasa", 1, "paket", 65000000, null]]'),
  ('finance-data-analyst', 'Langganan Software Akuntansi & BI', 'Pengembangan Sistem / IT', 1, 'Fajar Nugroho', 'diajukan', '[
    ["Lisensi software akuntansi", "Software & Langganan", 12, "bulan", 1750000, null],
    ["Lisensi dashboard BI", "Software & Langganan", 5, "lisensi", 2400000, null]]'),
  ('finance-data-analyst', 'Pelatihan Perpajakan Tim Finance', 'Training', 7, 'Anisa Rahma', 'diajukan', '[
    ["Seminar perpajakan", "Honorarium / Narasumber", 4, "orang", 2500000, null],
    ["Brevet pajak A dan B", "Jasa", 1, "orang", 4500000, null]]'),
  ('finance-data-analyst', 'Stock Opname & Audit Internal Cabang', 'Perizinan, Legal & Kepatuhan', 12, 'Anisa Rahma', 'diajukan', '[
    ["Transport tim stock opname", "Transport", 4, "kali", 800000, null],
    ["Uang harian", "Operasional", 8, "hari", 300000, null]]'),
  -- Physiotherapist
  ('physiotherapist', 'Pelatihan Manual Therapy Bersertifikat', 'Training', 4, 'Maya Anggraini, S.Ft', 'diajukan', '[
    ["Biaya pelatihan dan sertifikasi", "Jasa", 6, "orang", 7500000, null],
    ["Hotel peserta", "Akomodasi", 6, "orang", 1500000, null],
    ["Transport peserta", "Transport", 6, "orang", 900000, null]]'),
  ('physiotherapist', 'Seragam Terapis Home Visit', 'Pengadaan Barang & Aset', 5, 'Maya Anggraini, S.Ft', 'diajukan', '[
    ["Polo shirt terapis home visit", "Perlengkapan", 30, "pcs", 165000, null],
    ["Jaket terapis", "Perlengkapan", 15, "pcs", 250000, null]]'),
  ('physiotherapist', 'Seminar Ilmiah Fisioterapi Internal', 'Event', 8, 'Maya Anggraini, S.Ft', 'diajukan', '[
    ["Narasumber pakar", "Honorarium / Narasumber", 2, "orang", 5000000, null],
    ["Sewa auditorium", "Sewa (venue, alat)", 1, "hari", 6000000, null],
    ["Konsumsi peserta", "Konsumsi", 80, "porsi", 75000, null],
    ["Sertifikat SKP", "ATK & Cetak", 80, "pcs", 15000, null]]'),
  ('physiotherapist', 'Free Screening Hari Fisioterapi Sedunia', 'Event', 9, 'Maya Anggraini, S.Ft', 'diajukan', '[
    ["Alat ukur postur portable", "Peralatan / Aset", 2, "unit", 2750000, null],
    ["Konsumsi terapis bertugas", "Konsumsi", 40, "porsi", 50000, null]]'),
  ('physiotherapist', 'Alat Radial Shockwave Therapy', 'Pengadaan Barang & Aset', 2, 'Maya Anggraini, S.Ft', 'diajukan', '[
    ["Alat radial shockwave therapy", "Peralatan / Aset", 1, "unit", 165000000, null]]'),
  ('physiotherapist', 'Langganan Jurnal & Referensi Klinis', 'Riset & Pengembangan Layanan', 1, 'Maya Anggraini, S.Ft', 'diajukan', '[
    ["Akses jurnal online", "Software & Langganan", 1, "paket", 8500000, null],
    ["Buku referensi klinis", "ATK & Cetak", 10, "pcs", 650000, null]]'),
  ('physiotherapist', 'Perpanjangan STR & SIP Terapis', 'Perizinan, Legal & Kepatuhan', 10, 'Maya Anggraini, S.Ft', 'draft', '[
    ["Biaya perpanjangan STR dan SIP", "Perizinan & Legal", 20, "orang", 350000, null]]'),
  -- Project Expansion: cabang baru Tangerang Selatan
  ('project-expansion', 'Survei Lokasi Cabang Baru Tangerang Selatan', 'Riset & Pengembangan Layanan', 1, 'Rizky Maulana', 'diajukan', '[
    ["Konsultan riset lokasi dan demografi", "Jasa", 1, "paket", 28000000, null],
    ["Transport survei lapangan", "Transport", 10, "kali", 350000, "5 kandidat lokasi x 2 kunjungan"],
    ["Konsumsi tim survei", "Konsumsi", 20, "porsi", 45000, null]]'),
  ('project-expansion', 'Sewa Ruko Cabang Tangerang Selatan', 'Pengadaan Barang & Aset', 3, 'Rizky Maulana', 'diajukan', '[
    ["Sewa ruko 2 lantai (tahun pertama)", "Sewa (venue, alat)", 1, "paket", 180000000, null],
    ["Biaya notaris perjanjian sewa", "Perizinan & Legal", 1, "paket", 4500000, null]]'),
  ('project-expansion', 'Desain & Renovasi Interior Cabang Baru', 'Renovasi & Pemeliharaan', 4, 'Intan Permatasari', 'diajukan', '[
    ["Jasa desain interior klinik", "Jasa", 1, "paket", 25000000, null],
    ["Renovasi interior dan instalasi", "Jasa", 185.5, "m2", 1250000, "luas bangunan"],
    ["Signage dan papan nama", "Peralatan / Aset", 1, "set", 15000000, null]]'),
  ('project-expansion', 'Perizinan Klinik & PBG Cabang Baru', 'Perizinan, Legal & Kepatuhan', 5, 'Intan Permatasari', 'diajukan', '[
    ["Pengurusan PBG dan SLF", "Perizinan & Legal", 1, "paket", 22000000, null],
    ["Izin operasional klinik", "Perizinan & Legal", 1, "paket", 12500000, null]]'),
  ('project-expansion', 'Pengadaan Alat Fisioterapi Cabang Baru', 'Pengadaan Barang & Aset', 6, 'Rizky Maulana', 'diajukan', '[
    ["Bed terapi elektrik", "Peralatan / Aset", 6, "unit", 14500000, null],
    ["Alat elektroterapi (TENS/US)", "Peralatan / Aset", 4, "unit", 18000000, null],
    ["Alat latihan dan matras", "Peralatan / Aset", 1, "paket", 22500000, null]]'),
  ('project-expansion', 'Rekrutmen Tim Cabang Baru', 'Rekrutmen', 7, 'Intan Permatasari', 'diajukan', '[
    ["Iklan lowongan terapis dan front office", "Promosi / Iklan", 2, "paket", 1500000, null],
    ["Psikotes kandidat", "Jasa", 40, "orang", 150000, null],
    ["Medical check up pra-kerja", "Jasa", 12, "orang", 450000, null]]'),
  ('project-expansion', 'Seragam Tim Cabang Tangerang Selatan', 'Pengadaan Barang & Aset', 7, 'Intan Permatasari', 'diajukan', '[
    ["Seragam terapis cabang baru", "Perlengkapan", 24, "pcs", 185000, null],
    ["Seragam front office cabang baru", "Perlengkapan", 8, "pcs", 210000, null]]'),
  ('project-expansion', 'Promosi Pra-Pembukaan Cabang Baru', 'Kampanye & Promosi', 8, 'Rizky Maulana', 'diajukan', '[
    ["Iklan digital area Tangerang Selatan", "Promosi / Iklan", 2, "bulan", 7500000, null],
    ["Brosur dan spanduk", "ATK & Cetak", 1, "paket", 4500000, null],
    ["Free screening postur di perumahan", "Operasional", 4, "kali", 2500000, null]]'),
  ('project-expansion', 'Grand Opening Cabang Tangerang Selatan', 'Event', 9, 'Intan Permatasari', 'diajukan', '[
    ["Event organizer grand opening", "Jasa", 1, "paket", 25000000, null],
    ["Konsumsi tamu undangan", "Konsumsi", 200, "porsi", 75000, null],
    ["Souvenir pengunjung", "Merchandise", 300, "pcs", 35000, null]]'),
  ('project-expansion', 'Studi Kelayakan Cabang Ketiga (2028)', 'Riset & Pengembangan Layanan', 11, 'Rizky Maulana', 'draft', '[
    ["Konsultan studi kelayakan", "Jasa", 1, "paket", 35000000, null],
    ["Survei kandidat lokasi", "Transport", 8, "kali", 400000, null]]')
  ),
  -- Program rutin per divisi agar SETIAP divisi punya program di SETIAP bulan.
  -- mode 'kosong' = hanya bulan yang belum ada program khususnya; 'semua' = setiap bulan.
  tpl_raw (div, nama, kat, pic, mode, items) as (values
  ('hr-pd', 'Training Internal Terapis ({bulan})', 'Training', 'Andi Pratama', 'kosong', '[
    ["Honor trainer internal", "Honorarium / Narasumber", 1, "hari", 1500000, null],
    ["Konsumsi peserta", "Konsumsi", 30, "porsi", 45000, null],
    ["Modul pelatihan", "ATK & Cetak", 30, "set", 20000, null]]'),
  ('hr-eb', 'Program Wellness Bulanan ({bulan})', 'Kesejahteraan Karyawan', 'Rina Marlina', 'kosong', '[
    ["Instruktur senam dan yoga", "Honorarium / Narasumber", 2, "kali", 400000, null],
    ["Buah dan air mineral peserta", "Konsumsi", 1, "paket", 750000, null]]'),
  ('hr-ta', 'Rekrutmen Rutin Terapis & Staf ({bulan})', 'Rekrutmen', 'Lia Kurniasih', 'semua', '[
    ["Iklan lowongan", "Promosi / Iklan", 1, "paket", 1500000, null],
    ["Psikotes online kandidat", "Jasa", 15, "orang", 150000, null],
    ["Medical check up pra-kerja", "Jasa", 4, "orang", 450000, null]]'),
  ('hr-ga-purchasing', 'Kebersihan & Perbaikan Kecil Gedung ({bulan})', 'Renovasi & Pemeliharaan', 'Joko Susilo', 'kosong', '[
    ["Jasa kebersihan cabang", "Jasa", 4, "cabang", 3500000, null],
    ["Perbaikan kecil gedung", "Jasa", 1, "paket", 2000000, null],
    ["Perlengkapan kebersihan", "Operasional", 1, "paket", 1500000, null]]'),
  ('hr-ops', 'Kunjungan Supervisi Cabang ({bulan})', 'Riset & Pengembangan Layanan', 'Teguh Prasetyo', 'kosong', '[
    ["Transport kunjungan supervisor", "Transport", 8, "kali", 250000, null],
    ["Konsumsi briefing bulanan", "Konsumsi", 40, "porsi", 30000, null]]'),
  ('business-development', 'Prospek Mitra Korporat ({bulan})', 'Kampanye & Promosi', 'Melinda Sari', 'kosong', '[
    ["Jamuan meeting prospek", "Konsumsi", 4, "kali", 600000, null],
    ["Transport kunjungan klien", "Transport", 8, "kali", 200000, null],
    ["Cetak materi presentasi", "ATK & Cetak", 20, "pcs", 50000, null]]'),
  ('operation', 'Bahan Habis Pakai Klinik ({bulan})', 'Pengadaan Barang & Aset', 'Agus Salim', 'semua', '[
    ["Gel ultrasound 5 liter", "Operasional", 14, "pcs", 175000, null],
    ["Kinesio tape", "Operasional", 40, "pcs", 95000, null],
    ["Tissue dan handuk sekali pakai", "Operasional", 1, "paket", 2200000, null]]'),
  ('brand-communication', 'Iklan Digital ({bulan})', 'Kampanye & Promosi', 'Nadia Putri', 'semua', '[
    ["Budget Meta Ads", "Promosi / Iklan", 1, "bulan", 8000000, null],
    ["Budget Google Ads", "Promosi / Iklan", 1, "bulan", 6000000, null]]'),
  ('creative', 'Konten Media Sosial ({bulan})', 'Kampanye & Promosi', 'Putri Ayu', 'kosong', '[
    ["Produksi foto dan video konten", "Jasa", 8, "kali", 750000, null],
    ["Talent konten", "Honorarium / Narasumber", 2, "orang", 750000, null]]'),
  ('legal-compliance', 'Legalisasi & Konsultasi Hukum ({bulan})', 'Perizinan, Legal & Kepatuhan', 'Yohana Simanjuntak', 'kosong', '[
    ["Legalisasi dokumen dan notaris", "Perizinan & Legal", 2, "kali", 1500000, null],
    ["Konsultasi hukum", "Jasa", 1, "kali", 2500000, null]]'),
  ('finance-data-analyst', 'Closing Bulanan & Kiriman Dokumen ({bulan})', 'Perizinan, Legal & Kepatuhan', 'Fajar Nugroho', 'kosong', '[
    ["Materai", "Perizinan & Legal", 100, "pcs", 10000, null],
    ["Kurir dokumen ke cabang", "Transport", 4, "kali", 150000, null],
    ["Konsumsi lembur closing", "Konsumsi", 12, "porsi", 40000, null]]'),
  ('physiotherapist', 'Diskusi Kasus Klinis ({bulan})', 'Riset & Pengembangan Layanan', 'Maya Anggraini, S.Ft', 'kosong', '[
    ["Narasumber tamu", "Honorarium / Narasumber", 1, "orang", 1500000, null],
    ["Konsumsi diskusi", "Konsumsi", 25, "porsi", 40000, null],
    ["Cetak materi kasus", "ATK & Cetak", 25, "pcs", 10000, null]]'),
  ('project-expansion', 'Monitoring Proyek Ekspansi ({bulan})', 'Riset & Pengembangan Layanan', 'Rizky Maulana', 'kosong', '[
    ["Transport kunjungan lokasi proyek", "Transport", 6, "kali", 300000, null],
    ["Konsumsi rapat progres proyek", "Konsumsi", 15, "porsi", 45000, null],
    ["Cetak laporan progres", "ATK & Cetak", 10, "pcs", 25000, null]]')
  ),
  tpl as (select row_number() over () as no, t.* from tpl_raw t),
  bulan (b, nama_bulan) as (values (1, 'Januari'), (2, 'Februari'), (3, 'Maret'), (4, 'April'), (5, 'Mei'), (6, 'Juni'),
                                   (7, 'Juli'), (8, 'Agustus'), (9, 'September'), (10, 'Oktober'), (11, 'November'), (12, 'Desember')),
  khusus as (select row_number() over () as ord, k.* from demo_khusus k),
  rutin as (
    select t.no * 100 + m.b as ord, t.div, replace(t.nama, '{bulan}', m.nama_bulan) as nama, t.kat, m.b as bulan, t.pic,
           case when (m.b * 5 + t.no) % 11 = 0 then 'draft' else 'diajukan' end as status,
           (select jsonb_agg(case when (e.val ->> 2)::numeric >= 4
                                  then jsonb_set(e.val, '{2}', to_jsonb((e.val ->> 2)::numeric + (m.b % 3) * ceil((e.val ->> 2)::numeric * 0.1)))
                                  else e.val end order by e.ord)
              from jsonb_array_elements(t.items::jsonb) with ordinality as e(val, ord)) as items
    from tpl t cross join bulan m
    where t.mode = 'semua' or not exists (select 1 from demo_khusus x where x.div = t.div and x.bulan = m.b)
  )
  select jsonb_agg(jsonb_build_object('div', u.div, 'nama', u.nama, 'kat', u.kat, 'bulan', u.bulan, 'pic', u.pic,
                                      'status', u.status, 'items', u.items) order by u.bulan, u.src, u.ord)
    into v_data
  from (select 1 as src, ord, div, nama, kat, bulan, pic, status, items::jsonb as items from khusus
        union all
        select 2, ord, div, nama, kat, bulan, pic, status, items from rutin) u;

  -- ------------------------------------------------------------------
  -- 2) Cek master: divisi & kategori yang dipakai harus ada dan aktif
  -- ------------------------------------------------------------------
  select string_agg(distinct x.div, ', ') into v_missing
  from jsonb_to_recordset(v_data) x(div text)
  where not exists (select 1 from public.divisions d where d.code = x.div and d.is_active);
  if v_missing is not null then
    raise exception 'Divisi tidak ditemukan / nonaktif: %. Data demo TIDAK dibuat.', v_missing;
  end if;
  select string_agg(distinct x.kat, ', ') into v_missing
  from jsonb_to_recordset(v_data) x(kat text)
  where not exists (select 1 from public.program_categories c where c.name = x.kat and c.is_active);
  if v_missing is not null then
    raise exception 'Kategori program tidak ada / nonaktif di Master Kategori: %. Data demo TIDAK dibuat.', v_missing;
  end if;
  select string_agg(distinct e.val ->> 1, ', ') into v_missing
  from jsonb_array_elements(v_data) p, jsonb_array_elements(p.value -> 'items') e(val)
  where e.val ->> 1 is not null
    and not exists (select 1 from public.item_categories c where c.name = e.val ->> 1 and c.is_active);
  if v_missing is not null then
    raise exception 'Kategori kebutuhan tidak ada / nonaktif di Master Kategori: %. Data demo TIDAK dibuat.', v_missing;
  end if;

  -- ------------------------------------------------------------------
  -- 3) Sesi sementara (dihapus lagi di akhir). Pelaku di Log: "Data Demo".
  -- ------------------------------------------------------------------
  for r in select id, code from public.divisions where is_active loop
    v_t := 'demo-' || r.code || '-' || encode(extensions.gen_random_bytes(16), 'hex');
    insert into public.sessions (token_hash, role, division_id, actor_name, expires_at)
    values (public._hash_token(v_t), 'division', r.id, 'Data Demo', now() + interval '1 hour');
    v_tok := v_tok || jsonb_build_object(r.code, v_t);
  end loop;
  insert into public.sessions (token_hash, role, division_id, actor_name, expires_at)
  values (public._hash_token(v_fin), 'finance', null, 'Data Demo', now() + interval '1 hour');

  -- ------------------------------------------------------------------
  -- 4) Divisi mengisi & mengajukan program (fungsi yang sama dengan form di web)
  -- ------------------------------------------------------------------
  for r in select x.value as p from jsonb_array_elements(v_data) x loop
    select coalesce(jsonb_agg(jsonb_build_object('uraian', e.val ->> 0, 'item_category_id', ic.id, 'qty', e.val -> 2,
                                                 'satuan', e.val ->> 3, 'harga_satuan', e.val -> 4, 'catatan', e.val ->> 5)
                              order by e.ord), '[]'::jsonb)
      into v_items
    from jsonb_array_elements(r.p -> 'items') with ordinality e(val, ord)
    left join public.item_categories ic on ic.name = e.val ->> 1;
    v_p := public.rpc_save_program(v_tok ->> (r.p ->> 'div'), jsonb_build_object(
      'nama_program', r.p ->> 'nama', 'periode_bulan', (r.p ->> 'bulan')::int, 'pic_nama', r.p ->> 'pic',
      'program_category_id', (select c.id from public.program_categories c where c.name = r.p ->> 'kat'),
      'items', v_items, 'submit', r.p ->> 'status' = 'diajukan'));
    v_ids := v_ids || jsonb_build_object((r.p ->> 'div') || '|' || (r.p ->> 'nama') || '|' || (r.p ->> 'bulan'), v_p ->> 'id');
  end loop;

  -- ------------------------------------------------------------------
  -- 5) Kejadian setelah pengajuan (mengisi Log, riwayat, dan notifikasi)
  -- ------------------------------------------------------------------
  -- 5a) HR-EB menambah peserta MCU pada program yang sudah Diajukan -> Finance dapat notifikasi
  v_p := public._program_json((v_ids ->> 'hr-eb|Medical Check Up Tahunan Karyawan|3')::uuid);
  select jsonb_agg(case when i ->> 'uraian' = 'Paket MCU basic' then jsonb_set(i, '{qty}', '195') else i end order by (i ->> 'urutan')::int)
    into v_items from jsonb_array_elements(v_p -> 'items') i;
  perform public.rpc_save_program(v_tok ->> 'hr-eb', jsonb_build_object(
    'id', v_p ->> 'id', 'expected_updated_at', v_p ->> 'updated_at', 'nama_program', v_p ->> 'nama_program',
    'program_category_id', v_p -> 'program_category_id', 'periode_bulan', v_p -> 'periode_bulan', 'pic_nama', v_p ->> 'pic_nama',
    'items', v_items, 'submit', false));

  -- 5b) Brand & Communication menambah biaya produksi konten KOL -> Finance dapat notifikasi
  v_p := public._program_json((v_ids ->> 'brand-communication|Kerja Sama KOL Kesehatan|3')::uuid);
  v_items := (v_p -> 'items') || jsonb_build_array(jsonb_build_object('uraian', 'Biaya produksi konten KOL',
    'item_category_id', (select id from public.item_categories where name = 'Jasa'), 'qty', 4, 'satuan', 'konten', 'harga_satuan', 1500000));
  perform public.rpc_save_program(v_tok ->> 'brand-communication', jsonb_build_object(
    'id', v_p ->> 'id', 'expected_updated_at', v_p ->> 'updated_at', 'nama_program', v_p ->> 'nama_program',
    'program_category_id', v_p -> 'program_category_id', 'periode_bulan', v_p -> 'periode_bulan', 'pic_nama', v_p ->> 'pic_nama',
    'items', v_items, 'submit', false));

  -- 5c) HR-EB mengajukan Draft vaksinasi yang tadinya disimpan
  v_p := public._program_json((v_ids ->> 'hr-eb|Vaksinasi Influenza Karyawan|10')::uuid);
  perform public.rpc_save_program(v_tok ->> 'hr-eb', jsonb_build_object(
    'id', v_p ->> 'id', 'expected_updated_at', v_p ->> 'updated_at', 'nama_program', v_p ->> 'nama_program',
    'program_category_id', v_p -> 'program_category_id', 'periode_bulan', v_p -> 'periode_bulan', 'pic_nama', v_p ->> 'pic_nama',
    'items', v_p -> 'items', 'submit', true));

  -- 5d) HR-TA menghapus Draft yang salah input
  perform public.rpc_delete_program(v_tok ->> 'hr-ta', v_ids ->> 'hr-ta|Iklan Lowongan Job Portal - salah input|2', null);

  -- 5e) Revisi Finance (alasan wajib) -> divisi dapat notifikasi
  v_p := public._program_json((v_ids ->> 'hr-eb|Family Gathering 2027|6')::uuid);
  select i into v_f from jsonb_array_elements(v_p -> 'items') i where i ->> 'uraian' = 'Konsumsi karyawan dan keluarga';
  perform public.rpc_f_revise_items(v_fin, v_p ->> 'id', v_p ->> 'updated_at', jsonb_build_array(jsonb_build_object(
    'op', 'ubah', 'id', v_f ->> 'id', 'item', jsonb_set(v_f, '{harga_satuan}', '85000'),
    'reason', 'Harga katering disesuaikan dengan penawaran vendor terpilih')));

  v_p := public._program_json((v_ids ->> 'hr-ga-purchasing|Pengadaan Bed Terapi Elektrik|2')::uuid);
  select i into v_f from jsonb_array_elements(v_p -> 'items') i where i ->> 'uraian' = 'Bed terapi elektrik 3 section';
  perform public.rpc_f_revise_items(v_fin, v_p ->> 'id', v_p ->> 'updated_at', jsonb_build_array(jsonb_build_object(
    'op', 'ubah', 'id', v_f ->> 'id', 'item', jsonb_set(v_f, '{qty}', '4'),
    'reason', 'Dua unit sudah dipenuhi dari pengadaan cabang baru (Project Expansion)')));

  v_p := public._program_json((v_ids ->> 'business-development|Pameran Health Expo 2027|9')::uuid);
  select i into v_f from jsonb_array_elements(v_p -> 'items') i where i ->> 'uraian' = 'Konsumsi tim jaga booth';
  perform public.rpc_f_revise_items(v_fin, v_p ->> 'id', v_p ->> 'updated_at', jsonb_build_array(
    jsonb_build_object('op', 'hapus', 'id', v_f ->> 'id',
                       'reason', 'Konsumsi tim sudah termasuk dalam paket booth dari penyelenggara'),
    jsonb_build_object('op', 'tambah', 'item', jsonb_build_object('uraian', 'Asuransi barang pameran',
                         'item_category_id', (select id from public.item_categories where name = 'Jasa'),
                         'qty', 1, 'satuan', 'paket', 'harga_satuan', 1500000),
                       'reason', 'Ditambahkan sesuai syarat keikutsertaan dari penyelenggara pameran')));

  -- 5f) Finance menghapus program ganda (alasan wajib) -> Creative dapat notifikasi
  perform public.rpc_delete_program(v_fin, v_ids ->> 'creative|Langganan Canva Pro Tim Kreatif|1',
    'Program ganda: Canva Pro Teams sudah termasuk di program Langganan Tools Desain (Januari)');

  -- ------------------------------------------------------------------
  -- 6) RAB Gabungan (Finance)
  -- ------------------------------------------------------------------
  -- Family Gathering: 3 divisi dimasukkan; Merchandise (Brand) sengaja dibiarkan -> muncul sebagai saran tambahan
  v_g := (public.rpc_f_rab_save(v_fin, null, 'Family Gathering 2027', 'Data demo. Semua kebutuhan acara Family Gathering lintas divisi.') ->> 'id')::bigint;
  perform public.rpc_f_rab_add(v_fin, v_g, jsonb_build_array(
    v_ids ->> 'hr-eb|Family Gathering 2027|6',
    v_ids ->> 'hr-ga-purchasing|Transportasi & Logistik Family Gathering 2027|6',
    v_ids ->> 'creative|Dokumentasi Family Gathering 2027|6'));

  -- Seragam: 2 divisi dimasukkan; Physiotherapist ditolak; Project Expansion dibiarkan -> saran tambahan
  v_g := (public.rpc_f_rab_save(v_fin, null, 'Seragam 2027', 'Data demo. Pengadaan seragam semua divisi dalam satu RAB.') ->> 'id')::bigint;
  perform public.rpc_f_rab_add(v_fin, v_g, jsonb_build_array(
    v_ids ->> 'hr-ga-purchasing|Seragam Terapis & Staf|4',
    v_ids ->> 'operation|Seragam Front Office Cabang|4'));
  perform public.rpc_f_rab_reject(v_fin, v_g, v_ids ->> 'physiotherapist|Seragam Terapis Home Visit|5');

  -- Iklan Digital setahun (Brand), termasuk 1 bulan yang masih Draft; Desember dikeluarkan
  v_g := (public.rpc_f_rab_save(v_fin, null, 'Iklan Digital 2027', 'Data demo. Budget iklan digital Januari-November.') ->> 'id')::bigint;
  perform public.rpc_f_rab_add(v_fin, v_g, (
    select jsonb_agg(v_ids ->> ('brand-communication|Iklan Digital (' || b.nama || ')|' || b.no) order by b.no)
    from (values (1, 'Januari'), (2, 'Februari'), (3, 'Maret'), (4, 'April'), (5, 'Mei'), (6, 'Juni'), (7, 'Juli'),
                 (8, 'Agustus'), (9, 'September'), (10, 'Oktober'), (11, 'November'), (12, 'Desember')) b(no, nama)));
  perform public.rpc_f_rab_remove(v_fin, v_g, v_ids ->> 'brand-communication|Iklan Digital (Desember)|12');

  -- Cabang Baru Bekasi: lintas divisi Business Development + Operation
  v_g := (public.rpc_f_rab_save(v_fin, null, 'Cabang Baru Bekasi 2027', 'Data demo. Studi kelayakan sampai pembukaan cabang Bekasi.') ->> 'id')::bigint;
  perform public.rpc_f_rab_add(v_fin, v_g, jsonb_build_array(
    v_ids ->> 'business-development|Studi Kelayakan Cabang Baru Bekasi|2',
    v_ids ->> 'operation|Pembukaan Cabang Baru Bekasi|10'));

  -- Dibuat dari SARAN OTOMATIS: Hari Fisioterapi Sedunia (Brand + Physiotherapist + Creative)
  select f into v_f from jsonb_array_elements(public._rab_suggest() -> 'fresh') f
   where exists (select 1 from jsonb_array_elements(f -> 'programs') p
                  where p ->> 'id' = v_ids ->> 'brand-communication|Kampanye Hari Fisioterapi Sedunia|9')
   limit 1;
  if v_f is not null then
    perform public.rpc_f_rab_create_from_suggestion(v_fin, v_f ->> 'name', 'Data demo. Dibuat dari saran otomatis.',
      (select jsonb_agg(p -> 'id') from jsonb_array_elements(v_f -> 'programs') p));
  else
    raise notice 'Saran Hari Fisioterapi Sedunia tidak muncul; dibuat manual.';
    v_g := (public.rpc_f_rab_save(v_fin, null, 'Hari Fisioterapi Sedunia 2027', 'Data demo. Kampanye Hari Fisioterapi Sedunia lintas divisi.') ->> 'id')::bigint;
    perform public.rpc_f_rab_add(v_fin, v_g, jsonb_build_array(
      v_ids ->> 'brand-communication|Kampanye Hari Fisioterapi Sedunia|9',
      v_ids ->> 'physiotherapist|Free Screening Hari Fisioterapi Sedunia|9',
      v_ids ->> 'creative|Konten Video Hari Fisioterapi Sedunia|9'));
  end if;

  -- Saran tambahan diterima: Konten Video Hari Fisioterapi Sedunia (Creative) masuk ke gabungan di atas
  select (g ->> 'group_id')::bigint into v_g from jsonb_array_elements(public._rab_suggest() -> 'for_group') g
   where exists (select 1 from jsonb_array_elements(g -> 'programs') p
                  where p ->> 'id' = v_ids ->> 'creative|Konten Video Hari Fisioterapi Sedunia|9')
   limit 1;
  if v_g is not null then
    perform public.rpc_f_rab_add_suggested(v_fin, v_g, jsonb_build_array(v_ids ->> 'creative|Konten Video Hari Fisioterapi Sedunia|9'));
  end if;

  -- Dari saran otomatis: Bahan Habis Pakai Klinik setiap bulan (Operation)
  select f into v_f from jsonb_array_elements(public._rab_suggest() -> 'fresh') f
   where exists (select 1 from jsonb_array_elements(f -> 'programs') p where p ->> 'nama_program' like 'Bahan Habis Pakai Klinik (%')
   limit 1;
  if v_f is not null then
    perform public.rpc_f_rab_create_from_suggestion(v_fin, v_f ->> 'name', 'Data demo. Bahan habis pakai klinik setahun, dari saran otomatis.',
      (select jsonb_agg(p -> 'id') from jsonb_array_elements(v_f -> 'programs') p));
  end if;

  -- Satu saran diabaikan (Kunjungan Supervisi Cabang setiap bulan) -> tampil di "Saran yang diabaikan"
  select f into v_f from jsonb_array_elements(public._rab_suggest() -> 'fresh') f
   where exists (select 1 from jsonb_array_elements(f -> 'programs') p where p ->> 'nama_program' like 'Kunjungan Supervisi Cabang (%')
   limit 1;
  if v_f is not null then
    perform public.rpc_f_rab_dismiss(v_fin, v_f ->> 'signature', v_f ->> 'name');
  end if;
  -- Saran lain (mis. JAKIM, Grand Opening Tangerang Selatan) sengaja dibiarkan untuk dicoba Finance.

  -- ------------------------------------------------------------------
  -- 7) Sebar waktu: Log & tanggal pengajuan sejak 18 Nov 2026, jam kerja 08.00-17.00 WIB, sampai kemarin
  -- ------------------------------------------------------------------
  v_days := greatest(1, ((now() at time zone 'Asia/Jakarta')::date - v_day0));
  with d as (
    select id, (row_number() over (order by id) - 1)::numeric / count(*) over () * v_days as x
    from public.audit_log where id > v_log0)
  update public.audit_log a
     set occurred_at = ((v_day0 + floor(d.x)::int)::timestamp + interval '8 hours'
                        + (d.x - floor(d.x)) * interval '9 hours') at time zone 'Asia/Jakarta'
    from d where a.id = d.id;

  update public.programs p
     set created_at = coalesce((select min(a.occurred_at) from public.audit_log a
                                 where a.id > v_log0 and a.entity_type = 'program' and a.entity_id = p.id::text), p.created_at),
         submitted_at = s.at,
         tanggal_pengajuan = (s.at at time zone 'Asia/Jakarta')::date
    from (select a.entity_id, min(a.occurred_at) as at from public.audit_log a
           where a.id > v_log0 and a.entity_type = 'program' and a.action = 'submit' group by a.entity_id) s
   where p.created_by_name = 'Data Demo' and s.entity_id = p.id::text;
  update public.programs p
     set created_at = (select min(a.occurred_at) from public.audit_log a
                        where a.id > v_log0 and a.entity_type = 'program' and a.entity_id = p.id::text)
   where p.created_by_name = 'Data Demo' and p.status = 'draft';

  update public.notifications n
     set created_at = (select max(a.occurred_at) from public.audit_log a
                        where a.id > v_log0 and a.entity_type = 'program' and a.entity_id = n.program_id::text)
   where n.id > v_notif0;
  update public.program_item_history h
     set occurred_at = (select max(a.occurred_at) from public.audit_log a
                         where a.id > v_log0 and a.entity_type = 'program' and a.entity_id = h.program_id::text
                           and a.action in ('update', 'revise'))
   where h.id > v_hist0;

  update public.consolidation_groups g
     set created_at = x.first_at, updated_at = x.last_at
    from (select a.entity_id, min(a.occurred_at) first_at, max(a.occurred_at) last_at from public.audit_log a
           where a.id > v_log0 and a.entity_type = 'consolidation' and a.entity_id is not null group by a.entity_id) x
   where g.note like 'Data demo%' and x.entity_id = g.id::text;
  update public.consolidation_members m
     set added_at = (select max(a.occurred_at) from public.audit_log a
                      where a.id > v_log0 and a.entity_type = 'consolidation' and a.entity_id = m.group_id::text
                        and a.action = 'consolidation_add')
   where m.group_id in (select id from public.consolidation_groups where note like 'Data demo%');
  update public.consolidation_exclusions e
     set excluded_at = (select max(a.occurred_at) from public.audit_log a
                         where a.id > v_log0 and a.entity_type = 'consolidation' and a.entity_id = e.group_id::text
                           and a.action in ('consolidation_remove', 'consolidation_reject'))
   where e.group_id in (select id from public.consolidation_groups where note like 'Data demo%');
  update public.consolidation_dismissed d
     set dismissed_at = (select max(a.occurred_at) from public.audit_log a
                          where a.id > v_log0 and a.action = 'consolidation_dismiss' and a.new_data ->> 'signature' = d.signature)
   where exists (select 1 from public.audit_log a where a.id > v_log0 and a.action = 'consolidation_dismiss'
                   and a.new_data ->> 'signature' = d.signature);

  -- ------------------------------------------------------------------
  -- 8) Hapus sesi sementara & laporan
  -- ------------------------------------------------------------------
  delete from public.sessions where actor_name = 'Data Demo';

  select count(*), count(*) filter (where status = 'draft') into n_prog, n_draft from public.programs where created_by_name = 'Data Demo';
  select count(*) into n_grp from public.consolidation_groups where note like 'Data demo%';
  n_sug := (public._rab_suggest() ->> 'count')::int;
  raise notice 'Data demo selesai: % program (% Draft), % RAB Gabungan, % saran menunggu.', n_prog, n_draft, n_grp, n_sug;
end;
$$;

-- Ringkasan (dibaca setelah blok di atas selesai)
select (select count(*) from public.programs where created_by_name = 'Data Demo')                          as program,
       (select count(*) from public.programs where created_by_name = 'Data Demo' and status = 'draft')     as draft,
       (select count(distinct division_id) from public.programs where created_by_name = 'Data Demo')       as divisi,
       (select count(distinct periode_bulan) from public.programs where created_by_name = 'Data Demo')     as bulan,
       (select coalesce(sum(i.subtotal), 0) from public.program_items i join public.programs p on p.id = i.program_id
         where p.created_by_name = 'Data Demo' and p.status = 'diajukan')                                  as total_diajukan,
       (select count(*) from public.consolidation_groups where note like 'Data demo%')                     as rab_gabungan,
       (select count(*) from public.notifications)                                                         as notifikasi,
       (select count(*) from public.audit_log where actor_name = 'Data Demo' or actor_role = 'finance')     as catatan_log,
       (select count(*) from public.divisions where pin_hash is not null)                                  as divisi_ber_pin;

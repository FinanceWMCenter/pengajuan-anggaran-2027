# PROGRESS

Baca file ini + `10_DECISIONS_LOG.md` dulu setiap memulai sesi baru.

## Posisi saat ini (2026-12-09)
- **PROD tayang sejak 2026-11-18:** Supabase `anggaran-2027-prod` (Singapore), web https://financewmcenter.github.io/pengajuan-anggaran-2027/ (`web/config.js` menunjuk PROD). DEV hanya untuk uji coba (belum dipasangi 05b/05c).
- **Fitur lengkap:** login PIN langsung, form 2 langkah + impor/template Excel (dropdown kategori), Dashboard bergrafik (Finance & divisi) + pop-up rincian, revisi Finance per item + riwayat + notifikasi, Log, Export, backup Excel/CSV, RAB Gabungan (D-52) + saran otomatis (D-53/D-53a), grafik Per bulan gaya baru (D-54).
- **Isi PROD saat ini: DATA DEMO** (`db/95_data_demo.sql`, D-55) untuk uji coba & presentasi; belum ada data asli. Sebelum divisi mulai mengisi data asli: jalankan `db/97_reset_pengajuan.sql` (semua pengajuan kosong, PIN tetap).
- **Berbagi repo:** penerima memasang salinan sendiri dengan `12_PASANG_SALINAN.md` (Supabase sendiri + data demo yang sama; terpisah dari PROD).

## Isi repo (ringkas)
- `db/`: 01 skema, 02 data master (13 divisi, kategori sama dengan PROD), 03 fungsi RPC, 04 keamanan, 05 Dashboard, 05b RAB Gabungan, 05c saran otomatis, 06 PIN awal acak, 07 reset semua PIN, 95 data demo lengkap, 96 hapus data demo, 97 kosongkan pengajuan (PIN tetap), 98 hapus data uji + PIN, 99 data uji tes otomatis.
- `web/`: aplikasi (tanpa build). `tools/`: serve.mjs, backup.ps1, restore_test.ps1, backup_baca.sql, backup_excel.mjs.
- `tests/`: `sql/run_all.sql` (334 cek), `sql/reconcile.sql` (audit angka), `run_db_tests.ps1`, `rest_security_check.ps1`, `js/utils.test.mjs` (38 cek).

## Hasil uji terakhir (2026-12-09, lokal)
- SQL 334/334 lulus; audit angka SEMUA COCOK. Pemasangan dari nol sesuai 12_PASANG_SALINAN (01-05c, 06, 95): 14 PIN, 178 program, 6 RAB Gabungan, SEMUA COCOK. Uji web pada data demo 27/27. Cek keamanan REST PROD: SEMUA LULUS.
- Rincian per fitur: `07_THE_SAFETY_NET_TESTING.md`.

## Catatan lingkungan
- Repo remote: github.com/FinanceWMCenter/pengajuan-anggaran-2027.
- PostgreSQL 18 di `C:\Program Files\PostgreSQL\18` (psql tidak di PATH; skrip memakai alamat lengkap). Node.js v24 tersedia.

## Riwayat
| Tanggal | Fase | Catatan |
|---|---|---|
| 2026-11-09 | 0 | Semua dokumen dibaca; keputusan D-27..D-35, A-14, T-01..T-06 |
| 2026-11-09 | 1-9, 11 (kode) | Repo, database, keamanan, web lengkap dengan design kit WM Center; diuji lokal (SQL + browser). Keputusan D-36, D-37, T-07..T-13 |
| 2026-11-09 | Data demo | `99_test_seed.sql` diganti data demo realistis (158 program, semua divisi Jan-Des, beberapa bulan >1 program); tidak lagi mengatur PIN; `98_clear_test_data.sql` kini butuh konfirmasi 'YA'; tes SQL mengembalikan PIN asli setelah selesai. SQL 128/128, browser 85/85 lulus |
| 2026-11-09 | Audit angka | `tests/sql/reconcile.sql` (1.406 angka DB) + audit tampilan (3.683 angka di layar, semua 158 program) = 0 selisih. Perbaikan BUG-014 (baris TOTAL kini hanya Diajukan), BUG-015, BUG-016. Data demo ditambah qty desimal untuk uji pembulatan |
| 2026-11-09 | Push & deploy | Commit d0d6ee8 di-push; GitHub Pages sukses; web tayang; R-01 (dokumen tidak terbuka di web) lulus |
| 2026-11-09 | 3 | Supabase DEV aktif; reconcile SEMUA COCOK; rest_security_check SEMUA LULUS; config.js diisi (URL + publishable key DEV); BUG-017 (seed tanpa tabel sementara), BUG-018 (skrip cek PS 5.1) |
| 2026-11-10 | Fitur | Login PIN langsung + PIN Finance 6 digit + PIN unik (D-38), pita divisi berjalan (D-39); `db/07_reset_semua_pin.sql`; BUG-019, BUG-020. Lokal: SQL 142/142, e2e 94/94, audit tampilan 3.682/0 selisih. Menunggu: Finance menjalankan 03, 04, 07 di Supabase DEV, lalu push web |
| 2026-11-10 | Rilis D-38/D-39 | Supabase DEV: 03, 04, 07 dijalankan (13 PIN baru 6 digit disimpan Finance); web e741214 tayang; cek online: pita 12 divisi bergerak, PIN salah ditolak, login PIN salah +/- 0,9 dtk (termasuk jeda 0,5 dtk) |
| 2026-11-10 | D-40 | Divisi Project Expansion (grup sendiri) + data demo (12 bulan). Lokal: SQL lulus, e2e 94/94, audit tampilan 3.993/0. Menunggu: Finance menjalankan 02, 06, 99 di Supabase DEV |
| 2026-11-10 | D-40 | 99 ditolak di DEV (ada program hasil uji coba) -> dibuat `db/99b_demo_project_expansion.sql` (tambah saja, teruji: data lain utuh, tidak dobel, reconcile SEMUA COCOK) |
| 2026-11-10 | D-40 selesai di DEV | 02, 06 (PIN Project Expansion), 99b dijalankan Finance; web online menampilkan 13 divisi/8 grup. 99b dihapus dari repo (data demo kembali di satu tempat: 99_test_seed.sql) |
| 2026-11-10 | Keepalive | Variables GitHub terisi; Keepalive Supabase #1 Success (R-02 lulus). Berikutnya: latihan backup & restore (R-03/R-04), UAT pilot, PROD |
| 2026-11-10 | Backup & restore | tools/backup.ps1 + tools/restore_test.ps1 (teruji). Backup DEV 119 KB; restore 172 program, total Rp3.455.406.404, reconcile SEMUA COCOK (R-03/R-04 lulus). Berikutnya: UAT pilot, lalu PROD |
| 2026-11-10 | UAT trial & error | Claude menguji semua proses pada salinan data DEV (63 skenario baru + e2e 94 + audit 4.020 angka). Diperbaiki: BUG-021 klik dobel, BUG-022 tabel terpotong di laptop 1280-1366px, BUG-023 keamanan setelah restore. Berikutnya: animasi selamat datang (pilih desain), lalu PROD |
| 2026-11-10 | Animasi selamat datang | D-41 opsi D (gerbang navy -> menyusut ke ikon akun), dipercepat ~18%. Tes animasi 17/17 + regresi penuh lulus. Berikutnya: PROD |
| 2026-11-11 | Pop-up rincian Overview Finance | D-42: kartu/baris bisa diklik, 383 angka cocok 3 arah, regresi penuh lulus. 05_overview.sql sudah dijalankan Finance di DEV (Success), web dikirim. Revisi: kolom pertama Bulan, tanpa Tgl Pengajuan, subtotal per divisi; 3.018 cek pop-up dan regresi penuh lulus |
| 2026-11-11 | Revisi Finance per item, riwayat, notifikasi | D-43: lokal lulus (SQL 227, klik 83/83, regresi penuh, data salinan DEV utuh). Finance sudah menjalankan 01, 03, 04 di DEV (Success); cek keamanan REST DEV lulus; web dikirim |
| 2026-11-12 s.d. 2026-11-20 | D-44..D-54 | Dashboard bergrafik, backup Excel/CSV, PROD go-live (2026-11-18), dropdown kategori Excel, footer logo, RAB Gabungan tahap 1 & 2, grafik Per bulan gaya baru. Rincian: 10_DECISIONS_LOG.md |
| 2026-12-09 | D-53a, D-55, berbagi | Saran tambahan diperketat; data demo lengkap dimasukkan ke PROD; 02 & 99 disamakan dengan kategori PROD; panduan 12_PASANG_SALINAN.md + README diperbarui |

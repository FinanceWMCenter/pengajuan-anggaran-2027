# 12 - Memasang salinan sendiri (untuk orang yang menerima repo ini)

Panduan ini membuat **salinan lengkap** Portal Pengajuan Anggaran 2027 di akun Anda sendiri: aplikasi web, database
dengan semua fitur (Dashboard, RAB Gabungan, saran otomatis, revisi, Log, notifikasi, Export), dan **data demo satu tahun**
(178 program dari 13 divisi, Januari-Desember 2027, 6 RAB Gabungan). Semua gratis.

Salinan ini **terpisah** dari sistem asli WM Center: punya database, PIN, dan alamat web sendiri.
Data demo memakai nama orang dan angka fiktif.

Waktu: sekitar 30-45 menit.

---

## 1. Yang perlu disiapkan
- Akun **GitHub** (gratis) dan akun **Supabase** (gratis, boleh login pakai GitHub).
- Untuk mencoba di komputer sendiri (langkah 5A): **Node.js** versi 18 ke atas (nodejs.org).
- Tempat aman untuk menyimpan password database dan PIN (password manager atau catatan pribadi).
  **Jangan** menaruh password atau PIN di file repo, chat, atau grup.

## 2. Ambil kodenya
Pilih salah satu:
- **Fork** (disarankan bila ingin punya web online sendiri): buka halaman repo di GitHub -> tombol **Fork** -> Create fork.
- **Download ZIP** (cukup untuk dicoba di komputer): halaman repo -> **Code** -> **Download ZIP** -> ekstrak.

## 3. Buat database di Supabase
1. supabase.com -> **New project**.
2. Nama bebas (mis. `anggaran-2027-salinan`). Buat **Database password** yang kuat dan simpan.
3. Region: **Southeast Asia (Singapore)**. Plan: **Free**.
4. Bila ada pilihan keamanan Data API, matikan **"Automatically expose new tables"** (sistem ini hanya memakai fungsi
   `rpc_*`; semua tabel dikunci).
5. Klik **Create** dan tunggu sampai project siap.

## 4. Jalankan skrip database (berurutan)
Buka **SQL Editor** -> **New query**. Untuk SETIAP file di bawah: buka file di folder `db/`, salin seluruh isinya,
tempel di query kosong, klik **Run**, pastikan hasilnya **Success** (atau tabel hasil), lalu lanjut ke file berikutnya
dengan **New query** baru.

| Urutan | File | Hasil yang diharapkan |
|---|---|---|
| 1 | `01_schema.sql` | Success |
| 2 | `02_seed_master.sql` | Success (13 divisi, kategori, pengaturan) |
| 3 | `03_functions.sql` | Success |
| 4 | `04_security.sql` | Success |
| 5 | `05_overview.sql` | Success |
| 6 | `05b_rab_gabungan.sql` | Success |
| 7 | `05c_rab_saran.sql` | Success |
| 8 | `06_bootstrap.sql` | **Tabel berisi PIN baru** (1 PIN Finance + 13 PIN divisi). **Salin dan simpan sekarang**; PIN hanya tampil sekali. |
| 9 | `95_data_demo.sql` | Sebelum Run, ganti `'TIDAK'` menjadi `'YA'` di baris `konfirmasi` (sekitar baris 27). Hasil: tabel ringkasan kira-kira **178 program, 20 draft, 13 divisi, 12 bulan, 6 rab_gabungan**. |

Bila Supabase menampilkan peringatan "destructive operation", klik **Run this query** (itu karena perintah pengaturan
izin `revoke`, aman).
Bila langkah 9 berhenti dengan pesan merah, tidak ada data yang berubah; baca pesannya (mis. kategori tidak cocok).

## 5. Hubungkan web ke database Anda
1. Di Supabase: **Project Settings -> API** (atau **Data API** / **API Keys**). Catat:
   - **Project URL**, mis. `https://abcdefghijkl.supabase.co`
   - **Publishable key** (`sb_publishable_...`) atau **anon public** key (`eyJ...`).
   Keduanya memang publik. **Jangan** memakai *secret* / *service_role* key.
2. Buka file `web/config.js`, ganti dua nilai ini dengan milik Anda:
   ```js
   export const SUPABASE_URL = 'https://PROJECT-ANDA.supabase.co';
   export const SUPABASE_ANON_KEY = 'sb_publishable_...';
   ```
   Penting: sebelum diganti, file ini menunjuk ke sistem asli WM Center. Tanpa PIN-nya Anda tidak bisa masuk ke sana;
   salinan Anda sendiri baru bisa dipakai setelah dua nilai ini diganti.

### 5A. Mencoba di komputer sendiri
Terminal di folder repo:
```
node tools/serve.mjs
```
Buka **http://localhost:8080**, lalu masukkan salah satu PIN dari langkah 4 nomor 8.

### 5B. Web online sendiri (GitHub Pages, dari fork)
1. Commit perubahan `web/config.js` ke fork Anda (langsung di GitHub juga bisa: buka file -> ikon pensil -> Commit).
2. Fork -> **Settings -> Pages** -> Source: **GitHub Actions**.
3. Tab **Actions** -> izinkan workflow bila diminta -> pilih **Deploy GitHub Pages** -> **Run workflow**.
4. Setelah selesai, alamat web tampil di Settings -> Pages (mis. `https://NAMA-ANDA.github.io/pengajuan-anggaran-2027/`).
5. Opsional, agar database gratis tidak tertidur setelah 7 hari tanpa aktivitas: Settings -> Secrets and variables ->
   Actions -> tab **Variables** -> isi `SUPABASE_URL` dan `SUPABASE_ANON_KEY` (nilai yang sama dengan `config.js`),
   lalu aktifkan workflow **Keepalive Supabase** di tab Actions.

## 6. Cek keamanan (disarankan)
PowerShell (Windows) di folder repo:
```
powershell -ExecutionPolicy Bypass -File tests\rest_security_check.ps1 -Url "https://PROJECT-ANDA.supabase.co" -AnonKey "sb_publishable_..."
```
Hasil akhir yang diharapkan: **SEMUA CEK KEAMANAN LULUS**.

## 7. Apa yang bisa dicoba
- **Login Finance** (PIN Finance): Dashboard 12 bulan, Semua Program, **RAB Gabungan** (6 gabungan + saran otomatis,
  mis. JAKIM 2027 dan Grand Opening Tangerang Selatan), Divisi & PIN, Kategori, Log Riwayat, Export Excel, lonceng
  notifikasi (2 perubahan dari divisi).
- **Login divisi** (PIN divisi): Dashboard divisi, isi/ajukan program (form atau Excel), notifikasi revisi dari Finance
  (HR-EB, HR-GA / Purchasing, Business Development) dan program dihapus Finance (Creative).

## 8. Mengosongkan / mengulang data
- Hapus data demo saja: `db/96_hapus_data_demo.sql` (ganti `'TIDAK'` -> `'YA'`).
- Kosongkan semua pengajuan, PIN tetap: `db/97_reset_pengajuan.sql` (ganti `'TIDAK'` -> `'YA'`).
- Buat ulang data demo: jalankan lagi `db/95_data_demo.sql`.
- Lupa PIN: `db/07_reset_semua_pin.sql` (ganti `'TIDAK'` -> `'YA'`; membuat PIN baru untuk semua).

## 9. Dokumen lain
- Keputusan & aturan fitur: `project-docs/10_DECISIONS_LOG.md`
- Panduan operasional lengkap (backup, go-live): `project-docs/08_SETUP_GUIDE.md`
- Model keamanan: `project-docs/05_SECURITY_MODEL.md`
- Tes: `tests/run_db_tests.ps1` (butuh PostgreSQL lokal), `tests/sql/run_all.sql`, `tests/sql/reconcile.sql`

# Portal Pengajuan Anggaran 2027 · WM Center

Portal web untuk mengumpulkan pengajuan anggaran 2027 dari 13 divisi WM Center. Tiap divisi masuk dengan PIN, mengisi program per bulan beserta daftar kebutuhannya (lewat form atau template Excel), dan Finance melihat Dashboard, merevisi item, menyusun RAB Gabungan (dengan saran otomatis), mengelola PIN dan kategori, membaca Log, serta mengekspor data.

- **Frontend:** HTML + CSS + JavaScript murni (tanpa build), folder `web/`, dipublikasikan ke GitHub Pages.
- **Database:** Supabase (PostgreSQL). Browser hanya memanggil fungsi `rpc_*`; semua tabel terkunci (RLS + hak akses dicabut). Semua total dihitung di database.
- **Tampilan:** design kit WM Center, termasuk mode gelap dan tampilan HP.
- **Biaya:** Rp0 (Supabase Free + GitHub publik).

## Menerima repo ini dan ingin memasang salinan sendiri?

Ikuti [project-docs/12_PASANG_SALINAN.md](project-docs/12_PASANG_SALINAN.md): buat Supabase gratis, jalankan skrip `db/` berurutan, isi `web/config.js`, lalu jalankan web. Hasilnya aplikasi lengkap dengan data demo satu tahun (178 program, 13 divisi, 6 RAB Gabungan), terpisah dari sistem asli.

## Struktur

```
project-docs/   dokumen proyek - mulai dari 10_DECISIONS_LOG.md (keputusan), 08_SETUP_GUIDE.md, 12_PASANG_SALINAN.md
db/             skrip SQL:
                  01-05, 05b, 05c  struktur, data master, fungsi, keamanan, Dashboard, RAB Gabungan, saran otomatis
                  06               PIN awal (dibuat acak, tampil sekali)     07  reset semua PIN
                  95               data demo lengkap satu tahun               96  hapus data demo saja
                  97               kosongkan semua pengajuan (PIN tetap)      98  hapus semua data uji + PIN
                  99               data uji untuk tes otomatis (lokal/DEV)
web/            aplikasi web (satu-satunya folder yang dipublikasikan)
tests/          tes otomatis: sql/run_all.sql, sql/reconcile.sql, run_db_tests.ps1, rest_security_check.ps1, js/utils.test.mjs
tools/          serve.mjs (web lokal), backup.ps1 + restore_test.ps1 (backup & latihan pulih)
.github/        workflow deploy GitHub Pages + keepalive Supabase
```

## Aturan penting

- Jangan pernah menaruh secret/service key, password database, PIN asli, atau file backup di repo.
- `web/config.js` hanya berisi Project URL dan anon/publishable key (keduanya memang publik).
- Setiap perubahan skema/fungsi database: jalankan ulang `db/04_security.sql`, lalu tes keamanan (`tests/rest_security_check.ps1`).

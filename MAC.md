# Genshin Helper Mac (resmî olmayan macOS portu)

Bu dal, [tuanminh26596/Genshin-helper](https://github.com/tuanminh26596/Genshin-helper) (MIT) projesinin **macOS'a yerel** (Wine'sız) bir portudur.
Orijinal projenin emeğine dayanır: takip motoru (`gh-cv`, `gh-core`, `gh-net`) ve tarayıcı eklentisi (`extension/`) değiştirilmeden kullanılır.
Eklenenler: `rust/crates/gh-mac` (yerel takip programı), `mac/` (Swift uygulaması ve ekran yakalayıcı), `scripts/build_mac.sh`,
ve iki dosyada küçük ekler (`gh-net/src/sync_server.rs`, `gh-core/src/nav_controller.rs`).

> Yalnızca MacGacha (Wine/d3dmetal, pencere modu) ile denenmiştir. GeForce NOW ve PlayCover denenmedi.

## Kurulum (derleme gerekmez)
1. [Releases](../../releases) sayfasından `GenshinHelperMac-….zip` dosyasını indir, aç, **Genshin Helper Mac.app**'i *Uygulamalar*'a sürükle.
2. İlk açılışta uygulamaya **sağ tık → Aç** (imzasızdır). **Sistem Ayarları → Gizlilik ve Güvenlik → Ekran Kaydı**'nda uygulamayı aç.
3. Tarayıcı eklentisi: **Firefox/Zen** için releases'taki `.xpi` dosyasını tarayıcıya sürükle; **Chrome/Edge/Brave** için `GenshinHelper-Extension-Chrome-Edge-Brave.zip`'i aç → `chrome://extensions` → Geliştirici modu → *Paketlenmemiş öğe yükle* → `extension` klasörü.
4. Oyunu **pencere modunda** aç, HoYoLAB interaktif haritasını aç. Harita verisi ilk açılışta kendiliğinden iner.

Konum kaybolursa oyunda **M** ile haritayı açıp kapat: uygulama haritadan konumu eşitler (Enkanomiya, Chasm gibi alt haritalar dahil).

## Derleme
Xcode komut satırı araçları + Rust: `bash scripts/build_mac.sh` → `dist-mac/`. Sürüm etiketi: `mac-vX.Y.Z` (Windows sürümleriyle karışmaması için).

## Lisans ve atıf
MIT. © Genshin-Helper Contributors (orijinal proje). Mac ekleri aynı lisansla sunulur.

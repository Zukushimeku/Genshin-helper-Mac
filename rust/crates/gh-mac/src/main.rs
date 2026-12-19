//! gh-mac: macOS yerel takip programı.
//! Swift `gh-capture` oyun penceresinden sol-üst HUD kırpmasını akıtır; burada gh-cv ile konum+yön hesaplanır
//! ve http://127.0.0.1:8777/pose adresinden JSON olarak yayınlanır.

#[path = "../../gh-app/src/tracking_stack.rs"]
#[allow(dead_code)]
mod tracking_stack;

use gh_core::assets::{EnsureDataOptions, REQUIRED_ASSETS, ensure_data_ready};
use gh_core::config::HoyolabSyncConfig;
use gh_core::frame::{FrameView, PixelFormat};
use gh_core::multimap::{FloorOverlayRecord, MultimapDb};
use gh_core::traits::UndergroundOverlaySource;
use gh_net::hoyolab_sync::HoyolabSyncClient;
use gh_core::paths::AppPaths;
use gh_core::ui_layout::compute_tracker_hud_crop_union;
use serde_json::json;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::Instant;
use gh_net::hd_assets::HoyolabHdTileProvider;
use gh_net::sync_server::{SyncServer, SyncServerConfig};
use gh_core::traits::OcrProvider;
use tracking_stack::{TrackingStackOptions, build_tracking_stack};

/// Harita (M) senkron durumu; /pose icinde "sync" olarak gorunur.
static SYNC_STATUS: Mutex<String> = Mutex::new(String::new());
static SYNC_COUNT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
fn set_sync(s: String) {
    if let Ok(mut g) = SYNC_STATUS.lock() {
        *g = s;
    }
}

/// macOS Vision ile metin okuma (gh-capture --ocr). Bolge adi (Enkanomiya, Chasm vb.) bununla taninir.
struct VisionOcr {
    bin: String,
}

impl OcrProvider for VisionOcr {
    fn recognize_text(&self, f: FrameView<'_>) -> gh_core::CoreResult<String> {
        let (w, h) = (f.width as usize, f.height as usize);
        let mut buf: Vec<u8> = Vec::with_capacity(w * h * 4);
        for y in 0..h {
            let row = y * f.stride;
            match f.format {
                PixelFormat::Bgra8 => buf.extend_from_slice(&f.data[row..row + w * 4]),
                PixelFormat::Bgr8 => {
                    for x in 0..w {
                        let o = row + x * 3;
                        buf.extend_from_slice(&[f.data[o], f.data[o + 1], f.data[o + 2], 255]);
                    }
                }
                PixelFormat::Rgba8 => {
                    for x in 0..w {
                        let o = row + x * 4;
                        buf.extend_from_slice(&[f.data[o + 2], f.data[o + 1], f.data[o], 255]);
                    }
                }
                PixelFormat::Gray8 => {
                    for x in 0..w {
                        let v = f.data[row + x];
                        buf.extend_from_slice(&[v, v, v, 255]);
                    }
                }
            }
        }
        let mut child = Command::new(&self.bin)
            .arg("--ocr")
            .arg(w.to_string())
            .arg(h.to_string())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .map_err(|e| gh_core::CoreError::InvalidData(format!("ocr baslatilamadi: {e}")))?;
        if let Some(mut si) = child.stdin.take() {
            let _ = si.write_all(&buf);
        }
        let out = child
            .wait_with_output()
            .map_err(|e| gh_core::CoreError::InvalidData(format!("ocr: {e}")))?;
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_owned())
    }
}

/// Orijinaldeki "Auto-Sync M": harita (M) acikken tam ekranda konumu bulur ve takipciye capa olarak verir.
/// Bolge adi OCR ile okundugu icin Enkanomiya, Chasm, Sea of Bygone Eras gibi alt haritalar da taninir.
fn try_map_sync(stack: &mut tracking_stack::TrackingStack, view: FrameView<'_>, now: f64) {
    let Some(res) = stack.locator.locate_player_frame(view, false, None) else {
        set_sync("harita: oyuncu oku bulunamadi".to_owned());
        return;
    };
    if !res.has_world_coords {
        set_sync(format!(
            "harita: konum bulunamadi (bolge={:?}, {})",
            res.region_text,
            res.reason.as_deref().unwrap_or("?")
        ));
        return;
    }
    let (Some(wx), Some(wy)) = (res.world_x, res.world_y) else {
        return;
    };
    let hw = view.width as f64 * 0.5;
    let hh = view.height as f64 * 0.5;
    let dx = (res.pixel_x - hw).abs() / hw.max(1.0);
    let dy = (res.pixel_y - hh).abs() / hh.max(1.0);
    if dx > 0.65 || dy > 0.65 {
        set_sync("harita: ok merkezde degil (harita kaydiriliyor)".to_owned());
        return;
    }
    let inl = res.inliers_count.unwrap_or(0);
    let mid = res.map_id.unwrap_or(2);
    if mid == 2 && inl < 2 {
        set_sync(format!("harita: zayif eslesme ({inl} nokta), bekleniyor"));
        return;
    }
    let fname = if res.is_underground {
        if res.floor_short.is_empty() { "B1".to_owned() } else { res.floor_short.clone() }
    } else {
        "G".to_owned()
    };
    match stack.minimap_tracker.set_map_m_anchor(
        mid, wx, wy, res.is_underground, res.floor_id, &fname, Some(now),
    ) {
        Ok(_) => {
            let msg = format!("harita senkron OK: map={mid} x={wx:.0} y={wy:.0} kat={fname} nokta={inl}");
            eprintln!("{msg}");
            set_sync(msg);
            SYNC_COUNT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        }
        Err(e) => set_sync(format!("harita: capa hatasi {e}")),
    }
}

fn serve(
    mut conn: TcpStream,
    shared: &Mutex<String>,
    pins: &Mutex<String>,
    hd: &HoyolabHdTileProvider,
    ug: &dyn UndergroundOverlaySource,
) {
    let mut buf = [0u8; 2048];
    let n = conn.read(&mut buf).unwrap_or(0);
    let req = String::from_utf8_lossy(&buf[..n]).to_string();
    let path = req.split_whitespace().nth(1).unwrap_or("/");
    let (route, query) = path.split_once('?').unwrap_or((path, ""));
    let q = |k: &str| -> Option<i32> {
        query.split('&').find_map(|kv| {
            let (a, b) = kv.split_once('=')?;
            if a == k { b.parse().ok() } else { None }
        })
    };
    let (status, ctype, body): (&str, &str, Vec<u8>) = match route {
        "/tile" => match (q("map"), q("z"), q("x"), q("y")) {
            (Some(m), Some(z), Some(x), Some(y)) => match hd.get_color_tile_bytes(m, z, x, y, Some(true)) {
                Some(b) => ("200 OK", "image/webp", b),
                None => ("404 Not Found", "text/plain", Vec::new()),
            },
            _ => ("400 Bad Request", "text/plain", Vec::new()),
        },
        "/ug" => match (q("map"), q("gid"), q("fid")) {
            (Some(m), Some(g), Some(f)) => match ug.get_overlay_bytes(m, &format!("{g}:{f}"), true) {
                Some(b) => ("200 OK", "application/octet-stream", b),
                None => ("404 Not Found", "text/plain", Vec::new()),
            },
            _ => ("400 Bad Request", "text/plain", Vec::new()),
        },
        "/mapinfo" => {
            let d2 = q("map")
                .and_then(|m| hd.maps_db().map(m))
                .and_then(|mm| mm.detail_v2.as_ref());
            match d2 {
                Some(d) => {
                    let z = q("z").unwrap_or(0).clamp(d.min_zoom, d.max_zoom);
                    let (mx, my) = d.max_tile_xy(z);
                    let j = json!({
                        "z": z, "min_zoom": d.min_zoom, "max_zoom": d.max_zoom,
                        "ox": d.origin[0], "oy": d.origin[1], "max_tx": mx, "max_ty": my,
                    });
                    ("200 OK", "application/json", j.to_string().into_bytes())
                }
                None => ("404 Not Found", "text/plain", Vec::new()),
            }
        }
        "/setting" => {
            if let Some(v) = q("pure") {
                gh_core::nav_controller::set_pure_nearest(v != 0);
            }
            if let Some(v) = q("layer") {
                // 0: yalniz mevcut katman, 1: mevcut katman oncelikli (varsayilan), 2: tum katmanlar esit
                gh_core::nav_controller::set_ignore_layer(v != 0);
                gh_core::nav_controller::set_prefer_same_layer(v == 1);
            }
            ("200 OK", "text/plain", b"ok".to_vec())
        }
        "/pins" => {
            let body = pins.lock().map(|g| g.clone()).unwrap_or_else(|_| "[]".to_owned());
            ("200 OK", "application/json", body.into_bytes())
        }
        _ => {
            let body = shared.lock().map(|g| g.clone()).unwrap_or_default();
            ("200 OK", "application/json", body.into_bytes())
        }
    };
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {ctype}\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = conn.write_all(head.as_bytes());
    let _ = conn.write_all(&body);
}

/// Aktif yeralti/kat katmaninin kaplamasini (overlay) bulur (orijinal radar mantigiyla ayni).
fn resolve_floor(db: &MultimapDb, map_id: i32, floor_id: Option<i32>, rx: f64, ry: f64) -> Option<FloorOverlayRecord> {
    let records = db.floor_overlays_for_map(map_id);
    if records.is_empty() {
        return None;
    }
    if let Some(fid) = floor_id {
        if let Some(gid) = db.resolve_floor_group_id(map_id, fid)
            && let Some(rec) = records.iter().find(|r| r.group_id == gid && r.floor_id == fid)
        {
            return Some(rec.clone());
        }
        if let Some(rec) = records.iter().find(|r| r.floor_id == fid) {
            return Some(rec.clone());
        }
    }
    records.into_iter().find(|r| {
        let (min_lng, max_lng, min_lat, max_lat) = r.overlay.bounds();
        rx >= min_lng - 25.0 && rx <= max_lng + 25.0 && ry >= min_lat - 25.0 && ry <= max_lat + 25.0
    })
}

fn arg_value(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let Some(data_dir) = arg_value(&args, "--data-dir").map(PathBuf::from) else {
        eprintln!("Kullanim: gh-mac --data-dir <veri klasoru> [--capture ./gh-capture] [--title \"Genshin Impact\"] [--port 8777]");
        std::process::exit(2);
    };
    let capture_bin = arg_value(&args, "--capture").unwrap_or_else(|| "./gh-capture".to_owned());
    let title = arg_value(&args, "--title").unwrap_or_else(|| "Genshin Impact".to_owned());
    // Pencereyi yalnizca bu uygulamaya ait pencereler arasindan sec (ornegin tarayicidaki "Genshin Impact" videosu karismasin)
    let owner = arg_value(&args, "--owner").unwrap_or_else(|| "wine".to_owned());
    let port: u16 = arg_value(&args, "--port").and_then(|p| p.parse().ok()).unwrap_or(8777);

    gh_core::nav_controller::set_pure_nearest(true);
    gh_core::nav_controller::set_ignore_layer(true);
    gh_core::nav_controller::set_prefer_same_layer(true);
    let paths = AppPaths::resolve();
    let opts = TrackingStackOptions {
        explicit_data_dir: Some(data_dir.clone()),
        shared_assets: None,
        tiles_dir: paths.tiles_dir.clone(),
        ug_overlays_dir: paths.ug_overlays_dir.clone(),
        paimon_cache_path: paths.paimon_cache_path(),
        global_index_path: None,
        offline: false,
        async_fetch: true,
        sync_relocator_warmup: false,
        ocr: Some(Arc::new(VisionOcr { bin: capture_bin.clone() })),
    };
    {
        // Harita verisi yoksa ya da eksikse kendisi indirir (Wine'daki uygulamaya bagimli degil).
        let _ = std::fs::create_dir_all(&data_dir);
        let sync_cfg = HoyolabSyncConfig::default();
        let sync_client = HoyolabSyncClient::new();
        let ensure = EnsureDataOptions {
            cache_dir: Some(&data_dir),
            fallback_bundle_dir: None,
            required_assets: &REQUIRED_ASSETS,
            auto_sync: true,
            sync_cfg: &sync_cfg,
        };
        match ensure_data_ready(&ensure, Some(&sync_client)) {
            Ok(d) => eprintln!("Harita verisi hazir: {}", d.display()),
            Err(e) => eprintln!("UYARI: harita verisi hazirlanamadi: {e}"),
        }
    }
    eprintln!("Harita verisi yukleniyor: {}", data_dir.display());
    let mut stack = match build_tracking_stack(opts) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("HATA: takip kurulamadi: {e}");
            std::process::exit(1);
        }
    };
    eprintln!("Takip hazir.");

    // Zen/Chrome eklentisinin konustugu sunucu (orijinal uygulamadaki ayni sunucu, 8765)
    let server = SyncServer::new(SyncServerConfig::default());
    server.set_engine_active(true);
    match server.start_in_background() {
        Ok(p) => eprintln!("Eklenti sunucusu hazir: http://127.0.0.1:{p}"),
        Err(e) => eprintln!("UYARI: eklenti sunucusu acilamadi (Wine'daki Genshin-Helper hala acik olabilir): {e}"),
    }
    let mut last_bcast = Instant::now();
    let mut last_nav = Instant::now();

    // Yerel HTTP: /pose (konum+hedef), /mapinfo (harita bilgisi), /tile (harita parcasi)
    let shared = Arc::new(Mutex::new(json!({"state": "starting"}).to_string()));
    let pins_json = Arc::new(Mutex::new("[]".to_owned()));
    {
        let hd = Arc::clone(&stack.hd_provider);
        let ug: Arc<dyn UndergroundOverlaySource> = stack.ug_provider.clone();
        let listener = match TcpListener::bind(("127.0.0.1", port)) {
            Ok(l) => l,
            Err(e) => {
                eprintln!("HATA: {port} portu acilamadi: {e}");
                std::process::exit(1);
            }
        };
        let shared_srv = Arc::clone(&shared);
        let pins_srv = Arc::clone(&pins_json);
        std::thread::spawn(move || {
            for conn in listener.incoming().flatten() {
                let shared = Arc::clone(&shared_srv);
                let pins = Arc::clone(&pins_srv);
                let hd = Arc::clone(&hd);
                let ug = Arc::clone(&ug);
                std::thread::spawn(move || serve(conn, &shared, &pins, &hd, ug.as_ref()));
            }
        });
    }

    let t0 = Instant::now();
    loop {
        if let Ok(mut g) = shared.lock() {
            *g = json!({"state": "waiting_for_game"}).to_string();
        }
        let mut child = match Command::new(&capture_bin)
            .arg(&title)
            .arg(&owner)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
        {
            Ok(c) => c,
            Err(e) => {
                eprintln!("HATA: {capture_bin} baslatilamadi: {e}");
                std::thread::sleep(std::time::Duration::from_secs(3));
                continue;
            }
        };
        let mut child_in = child.stdin.take().expect("stdin");
        let mut out = BufReader::with_capacity(1 << 20, child.stdout.take().expect("stdout"));

        let mut line = String::new();
        let got = out.read_line(&mut line).unwrap_or(0);
        let dims: Vec<u32> = line.split_whitespace().skip(1).filter_map(|v| v.parse().ok()).collect();
        if got == 0 || !line.starts_with("WINDOW") || dims.len() < 2 {
            eprintln!("Yakalayici hazir degil: {line:?}");
            let _ = child.kill();
            let _ = child.wait();
            std::thread::sleep(std::time::Duration::from_secs(2));
            continue;
        }
        let (fw0, fh0) = (dims[0], dims[1]);
        let (cw, ch) = match compute_tracker_hud_crop_union(fw0, fh0) {
            Ok(v) => v,
            Err(e) => {
                eprintln!("HUD kirpma boyutu hesaplanamadi ({fw0}x{fh0}): {e}");
                let _ = child.kill();
                let _ = child.wait();
                std::thread::sleep(std::time::Duration::from_secs(2));
                continue;
            }
        };
        eprintln!("Oyun penceresi {fw0}x{fh0}, HUD kirpmasi {cw}x{ch}");
        let _ = writeln!(child_in, "CROP {cw} {ch}");
        let _ = child_in.flush();

        let mut map_mode = false;
        let mut hidden_since: Option<f64> = None;
        let mut last_locate = -10.0f64;
        let mut last_print = Instant::now();
        let mut frames = 0u32;
        let mut data: Vec<u8> = Vec::new();
        loop {
            let mut hdr = [0u8; 16];
            if out.read_exact(&mut hdr).is_err() {
                eprintln!("Yakalayici kapandi, yeniden baslatiliyor...");
                break;
            }
            let rd = |i: usize| u32::from_le_bytes([hdr[i], hdr[i + 1], hdr[i + 2], hdr[i + 3]]);
            let (w, h, fw, fh) = (rd(0), rd(4), rd(8), rd(12));
            if w == 0 || h == 0 || w > 4096 || h > 4096 {
                eprintln!("HATA: gecersiz kare basligi {w}x{h}");
                break;
            }
            data.resize((w as usize) * (h as usize) * 4, 0);
            if out.read_exact(&mut data).is_err() {
                break;
            }
            frames += 1;
            let view = FrameView {
                width: w,
                height: h,
                stride: (w as usize) * 4,
                format: PixelFormat::Bgra8,
                data: &data,
            };
            let now = t0.elapsed().as_secs_f64();
            // Web haritadan (Shift + sag tik / "Konumu ayarla") gelen elle konum istekleri
            for req in gh_net::sync_server::take_standalone_manual_locations() {
                apply_manual_location(&mut stack, &req, now);
            }
            // Tam ekran kare (harita aciksa): once konumu haritadan bul, sonra HUD kismini takipciye ver
            let is_full = (w as u32) >= fw && (h as u32) >= fh;
            let hud_view = if is_full {
                if now - last_locate >= 0.8 {
                    last_locate = now;
                    try_map_sync(&mut stack, view, now);
                }
                FrameView {
                    width: (cw as u32).min(w),
                    height: (ch as u32).min(h),
                    stride: (w as usize) * 4,
                    format: PixelFormat::Bgra8,
                    data: &data,
                }
            } else {
                view
            };
            match stack.minimap_tracker.step_from_hud(Some(hud_view), fw, fh, Some(now), false, None) {
                Ok(p) => {
                    let hidden = p.reason.as_deref() == Some("paimon_hidden");
                    if hidden {
                        let since = *hidden_since.get_or_insert(now);
                        if !map_mode && now - since >= 0.8 {
                            let _ = writeln!(child_in, "CROP {fw0} {fh0}");
                            let _ = child_in.flush();
                            map_mode = true;
                            eprintln!("Harita/menu acik: tam ekran okunuyor");
                        }
                    } else {
                        hidden_since = None;
                        if map_mode && is_full {
                            let _ = writeln!(child_in, "CROP {cw} {ch}");
                            let _ = child_in.flush();
                            map_mode = false;
                        }
                    }
                    let floor = if p.is_underground {
                        match (p.lat, p.lng) {
                            (Some(la), Some(ln)) => resolve_floor(
                                stack.hd_provider.maps_db(),
                                p.map_id.unwrap_or(2),
                                p.floor_id,
                                ln,
                                la,
                            )
                            .map(|r| {
                                let (min_lng, max_lng, min_lat, max_lat) = r.overlay.bounds();
                                json!({
                                    "gid": r.group_id, "fid": r.floor_id, "name": r.floor_name,
                                    "min_lng": min_lng, "max_lng": max_lng,
                                    "min_lat": min_lat, "max_lat": max_lat,
                                    "reflect": r.overlay.reflect_y.unwrap_or(false),
                                })
                            }),
                            _ => None,
                        }
                    } else {
                        None
                    };
                    // Isinlanma sonrasi bekleme sirasinda eski konum "TRACKING" gibi gorunmesin
                    let state_str: &str = if p.reason.as_deref() == Some("teleport_relocating_hold") {
                        "RELOCATING"
                    } else {
                        p.state.as_str()
                    };
                    let j = json!({
                        "floor": floor,
                        "state": state_str,
                        "sync_count": SYNC_COUNT.load(std::sync::atomic::Ordering::Relaxed),
                        "map_id": p.map_id,
                        "lat": p.lat,
                        "lng": p.lng,
                        "camera_heading": p.camera_heading,
                        "body_heading": p.body_heading,
                        "view_heading": p.view_heading,
                        "confidence": p.confidence,
                        "floor_name": p.floor_name,
                        "floor_id": p.floor_id,
                        "is_underground": p.is_underground,
                        "reason": p.reason,
                        "reloc_ready": stack.global_relocator.is_ready(),
                        "map_open": map_mode,
                        "sync": SYNC_STATUS.lock().map(|g| g.clone()).unwrap_or_default(),
                        "zoom_regime": format!("{:?}", stack.minimap_tracker.zoom_regime()),
                        "ts": now,
                        "target": server.standalone_active_target(),
                    });
                    if let Ok(mut g) = shared.lock() {
                        *g = j.to_string();
                    }
                    if state_str == "TRACKING"
                        && let (Some(lat), Some(lng)) = (p.lat, p.lng)
                        && last_bcast.elapsed().as_secs_f64() >= 0.05
                    {
                        last_bcast = Instant::now();
                        let heading = p.body_heading.or(p.camera_heading).or(p.view_heading).unwrap_or(0.0);
                        server.broadcast_ephemeral(json!({
                            "type": "MINIMAP_POSITION",
                            "source": "minimap",
                            "has_world_coords": true,
                            "map_id": p.map_id.unwrap_or(2),
                            "world_x": p.world_x.unwrap_or(lng),
                            "world_y": p.world_y.unwrap_or(lat),
                            "lat": lat,
                            "lng": lng,
                            "heading": heading,
                            "camera_heading": p.camera_heading,
                            "body_heading": p.body_heading,
                            "view_heading": p.view_heading,
                            "is_underground": p.is_underground,
                            "floor_id": p.floor_id,
                            "floor_name": p.floor_name,
                            "confidence": p.confidence,
                            "state": "TRACKING",
                        }));
                    }
                    if state_str == "TRACKING"
                        && let (Some(lat), Some(lng)) = (p.lat, p.lng)
                        && last_nav.elapsed().as_secs_f64() >= 0.5
                    {
                        last_nav = Instant::now();
                        let fid = p.floor_id.map(|f| f.to_string());
                        server.update_player_position(
                            p.map_id.unwrap_or(2),
                            lat,
                            lng,
                            fid.as_deref(),
                            p.is_underground,
                            p.view_heading.or(p.camera_heading),
                            &p.floor_name,
                        );
                        if let Ok(mut g) = pins_json.lock() {
                            *g = serde_json::Value::Array(server.standalone_pins()).to_string();
                        }
                    }
                    if last_print.elapsed().as_secs_f64() >= 1.0 {
                        eprintln!(
                            "{:>3} kare/sn | {} | lat={:?} lng={:?} yon={:?} guven={:.2}",
                            frames,
                            p.state.as_str(),
                            p.lat.map(|v| v.round()),
                            p.lng.map(|v| v.round()),
                            p.camera_heading.map(|v| v.round()),
                            p.confidence
                        );
                        frames = 0;
                        last_print = Instant::now();
                    }
                }
                Err(e) => {
                    if last_print.elapsed().as_secs_f64() >= 1.0 {
                        eprintln!("takip hatasi: {e}");
                        last_print = Instant::now();
                    }
                }
            }
        }
        let _ = child.kill();
        let _ = child.wait();
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
}

fn json_truthy(v: Option<&serde_json::Value>) -> bool {
    match v {
        Some(serde_json::Value::Bool(b)) => *b,
        Some(serde_json::Value::Number(n)) => n.as_f64().is_some_and(|x| x != 0.0),
        Some(serde_json::Value::String(s)) => matches!(s.trim().to_ascii_lowercase().as_str(), "1" | "true" | "yes"),
        _ => false,
    }
}

/// Web haritadan gelen elle konum / kat kilidi istegini takip motoruna uygular (orijinaldeki apply_manual_anchor).
fn apply_manual_location(stack: &mut tracking_stack::TrackingStack, req: &serde_json::Value, now: f64) {
    let action = req.get("action").and_then(|v| v.as_str()).unwrap_or("");
    if action == "unlock_manual_floor" {
        let _ = stack.minimap_tracker.clear_manual_floor_lock();
        eprintln!("Kat kilidi acildi (otomatik kat algilama)");
        return;
    }
    let (Some(lat), Some(lng)) = (
        req.get("lat").and_then(|v| v.as_f64()),
        req.get("lng").and_then(|v| v.as_f64()),
    ) else {
        return;
    };
    if !lat.is_finite() || !lng.is_finite() {
        return;
    }
    let map_id = req.get("map_id").and_then(|v| v.as_i64()).unwrap_or(2) as i32;
    let is_ug = json_truthy(req.get("is_underground"));
    let lock_floor = json_truthy(req.get("lock_floor"));
    let mut fid = req
        .get("floor_id")
        .and_then(|v| v.as_i64())
        .map(|v| v as i32)
        .filter(|f| *f > 0);
    if is_ug && fid.is_none() {
        fid = stack
            .maps_db
            .infer_unique_underground_floor(map_id, lat, lng, 20.0)
            .map(|(f, _)| f);
    }
    let supplied = req
        .get("floor_name")
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let fname = match (is_ug, supplied) {
        (true, Some(s)) => s.to_owned(),
        (true, None) => "B1".to_owned(),
        _ => "G".to_owned(),
    };
    match stack
        .minimap_tracker
        .set_manual_anchor(map_id, lng, lat, is_ug, fid, &fname, lock_floor, Some(now))
    {
        Ok(_) => eprintln!("Konum elle ayarlandi: lat={lat:.0} lng={lng:.0} map={map_id} kat={fname}"),
        Err(e) => eprintln!("Elle konum ayarlanamadi: {e}"),
    }
}

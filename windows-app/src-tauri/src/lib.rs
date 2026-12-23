mod core;

use tauri::{Emitter, Manager};

/// Lets the web view read files under a folder through the asset protocol: the open library (its
/// thumbnails) and the folder trailbackd writes previews to. Nothing else on disk is readable.
#[tauri::command]
fn allow_directory(app: tauri::AppHandle, path: String) -> Result<(), String> {
    let dir = std::path::PathBuf::from(&path);
    if !dir.is_dir() {
        return Err(format!("Not a folder: {path}"));
    }
    app.asset_protocol_scope()
        .allow_directory(&dir, true)
        .map_err(|e| e.to_string())
}

/// Linux: whether the desktop asks for a dark look. WebKitGTK does not report it everywhere (a dark GTK theme,
/// KDE's scheme), so ask the places a desktop keeps it: GTK_THEME, GNOME's color-scheme and gtk-theme, GTK's
/// settings.ini, KDE's kdeglobals. Elsewhere the web view's own answer is the only one.
#[tauri::command]
fn desktop_prefers_dark() -> bool {
    #[cfg(target_os = "linux")]
    {
        use std::process::Command;
        let dark_word = |s: &str| s.to_lowercase().contains("dark");
        if let Ok(theme) = std::env::var("GTK_THEME") {
            return dark_word(&theme);
        }
        let gsettings = |key: &str| -> Option<String> {
            let out = Command::new("gsettings").args(["get", "org.gnome.desktop.interface", key]).output().ok()?;
            if !out.status.success() { return None; }
            Some(String::from_utf8_lossy(&out.stdout).trim().trim_matches('\'').to_string())
        };
        if let Some(scheme) = gsettings("color-scheme") {
            if scheme == "prefer-dark" { return true; }
            if scheme == "prefer-light" { return false; }
        }
        if let Some(theme) = gsettings("gtk-theme") {
            if dark_word(&theme) { return true; }
        }
        let config = std::env::var("XDG_CONFIG_HOME").ok().map(std::path::PathBuf::from)
            .or_else(|| std::env::var("HOME").ok().map(|h| std::path::Path::new(&h).join(".config")));
        if let Some(config) = config {
            if let Ok(text) = std::fs::read_to_string(config.join("gtk-3.0/settings.ini")) {
                for line in text.lines() {
                    let line = line.trim();
                    if line.starts_with("gtk-application-prefer-dark-theme") && line.ends_with('1') { return true; }
                    if line.starts_with("gtk-theme-name") && dark_word(line) { return true; }
                }
            }
            if let Ok(text) = std::fs::read_to_string(config.join("kdeglobals")) {
                if text.lines().any(|l| l.trim().starts_with("ColorScheme=") && dark_word(l)) { return true; }
            }
        }
        false
    }
    #[cfg(not(target_os = "linux"))]
    { false }
}

/// A library named on the command line (`trailback.exe D:\\Travel.trailback`), opened instead of the last one.
#[tauri::command]
fn startup_library() -> Option<String> {
    std::env::args()
        .skip(1)
        .find(|a| !a.starts_with('-'))
        .filter(|a| std::path::Path::new(a).is_dir())
}

/// What the library's files look like now (size and time of the database, its journal and Library.json): the screen
/// shows the first screen it kept last time only while this is what it saw when it kept it. None when there is no library.
#[tauri::command]
fn library_stamp(path: String) -> Option<String> {
    let folder = std::path::Path::new(&path);
    // The core's own mark (FirstScreen.token): it names the library's content and is removed before the first write that
    // changes what the first screen shows, so background writes (photo readings) leave it standing.
    if let Ok(text) = std::fs::read_to_string(folder.join("FirstScreen.token")) {
        let token = text.trim();
        if !token.is_empty() && token.len() < 100 {
            return Some(format!("tok:{token}"));
        }
    }
    let mut parts = Vec::new();
    for name in ["Archive.sqlite", "Archive.sqlite-wal", "Library.json"] {
        match std::fs::metadata(folder.join(name)) {
            Ok(m) => {
                let t = m.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_nanos()).unwrap_or(0);
                parts.push(format!("{name}:{}:{t}", m.len()));
            }
            Err(_) if name == "Archive.sqlite" => return None,
            Err(_) => {}
        }
    }
    Some(parts.join("|"))
}

/// A map picture the screen drew for trailbackd (map.snapshot while a book is made), written to the
/// temporary folder; the raw request body is the file, its name comes in a header.
#[tauri::command]
fn write_temp_file(request: tauri::ipc::Request<'_>) -> Result<String, String> {
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else { return Err("Expected the file's bytes".into()) };
    let name = request.headers().get("x-file-name").and_then(|v| v.to_str().ok()).unwrap_or("snapshot.jpg");
    let name = percent_decode(name);
    let name = std::path::Path::new(&name).file_name().ok_or("Bad file name")?.to_owned();
    let dir = std::env::temp_dir().join("trailback-snapshots");
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let path = dir.join(name);
    std::fs::write(&path, bytes).map_err(|e| e.to_string())?;
    Ok(path.to_string_lossy().into_owned())
}

/// The header carries the name percent-encoded (encodeURIComponent).
fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(v) = u8::from_str_radix(&text[i + 1..i + 3], 16) { out.push(v); i += 3; continue; }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// 설정 as its own window, like the Mac's Settings scene: one at a time, brought forward when it is already open.
/// Async on purpose: a window built inside a synchronous command deadlocks WebView2 on Windows (the new window stays on about:blank and the main window's IPC stops).
/// It speaks to the same trailbackd (the core's lines go to every window; the window ignores what is not its own).
#[tauri::command]
async fn open_settings_window(app: tauri::AppHandle) -> Result<(), String> {
    if let Some(window) = app.get_webview_window("settings") {
        let _ = window.unminimize();
        return window.set_focus().map_err(|e| e.to_string());
    }
    tauri::WebviewWindowBuilder::new(&app, "settings", tauri::WebviewUrl::App("index.html?settings=1".into()))
        .title("설정")
        .inner_size(560.0, 450.0)
        .min_inner_size(560.0, 420.0)
        .maximizable(false)
        .browser_accelerator_keys(false)
        .center()
        .build()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

/// After the saved window state is applied: the window stands on a screen that exists and fits it. The state plugin keeps
/// physical pixels, so a window saved on a 100% screen and restored on a 150% one comes back too small, or too big for the
/// screen it moved to; a screen taken away leaves the window nowhere. Too small (under the 900x620 points the Mac app
/// allows) or too big is corrected, and a window with no screen under it goes to the middle of the main one.
fn keep_on_screen(window: &tauri::WebviewWindow) {
    if window.is_maximized().unwrap_or(false) || window.is_fullscreen().unwrap_or(false) || window.is_minimized().unwrap_or(false) {
        return;
    }
    let (Ok(position), Ok(size), Ok(monitors)) = (window.outer_position(), window.outer_size(), window.available_monitors()) else { return };
    if monitors.is_empty() {
        return;
    }
    let scale = window.scale_factor().unwrap_or(1.0);
    let centre = (position.x + size.width as i32 / 2, position.y + size.height as i32 / 2);
    let holding = monitors.iter().find(|m| {
        let (p, s) = (m.position(), m.size());
        centre.0 >= p.x && centre.0 < p.x + s.width as i32 && centre.1 >= p.y && centre.1 < p.y + s.height as i32
    });
    let monitor = match holding {
        Some(m) => m.clone(),
        None => window.primary_monitor().ok().flatten().unwrap_or_else(|| monitors[0].clone()),
    };
    let (mp, ms) = (*monitor.position(), *monitor.size());
    let (min_w, min_h) = ((900.0 * scale) as u32, (620.0 * scale) as u32);
    let width = size.width.max(min_w.min(ms.width)).min(ms.width);
    let height = size.height.max(min_h.min(ms.height)).min(ms.height);
    let mut x = position.x;
    let mut y = position.y;
    if holding.is_none() {
        x = mp.x + (ms.width as i32 - width as i32) / 2;
        y = mp.y + (ms.height as i32 - height as i32) / 2;
    }
    // The whole window inside the screen, the title bar at least.
    x = x.max(mp.x).min(mp.x + ms.width as i32 - width as i32);
    y = y.max(mp.y).min(mp.y + ms.height as i32 - height as i32);
    if width != size.width || height != size.height {
        let _ = window.set_size(tauri::PhysicalSize::new(width, height));
    }
    if x != position.x || y != position.y {
        let _ = window.set_position(tauri::PhysicalPosition::new(x, y));
    }
}

/// Quits the whole app (the main window and the settings window) once the screen has asked what it needs to
/// ask (an import running, an unsaved memo). The window's own close button goes through the screen first.
/// `reason` is the screen's own word for what asked (the menu, the close button, a stopped job), written to the log.
#[tauri::command]
fn quit_app(app: tauri::AppHandle, reason: Option<String>) {
    core::log_line(&app, &format!("app exits: the screen asked to quit ({})", reason.as_deref().unwrap_or("no reason given")));
    app.exit(0);
}

/// Where a panic is written: the app's log folder, known once the app is built. A panic on a thread of the app (or in
/// the event loop) ends it or a part of it with no crash dump, so the reason has to be written by the app itself.
static PANIC_LOG: std::sync::OnceLock<std::path::PathBuf> = std::sync::OnceLock::new();

fn install_panic_log() {
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        if let Some(file) = PANIC_LOG.get() {
            use std::io::Write;
            if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(file) {
                let thread = std::thread::current();
                let _ = writeln!(f, "{} PANIC on thread {}: {}", core::stamp_now(), thread.name().unwrap_or("unnamed"), info);
            }
        }
        previous(info);
    }));
}

/// Test builds only (`--features e2e-hooks`, never in the shipped installer): the file the save dialog would have
/// picked, taken from TRAILBACK_TEST_SAVE_PATH so a scripted run can finish a book PDF without a native window.
#[tauri::command]
fn test_save_path() -> Option<String> {
    if cfg!(feature = "e2e-hooks") { std::env::var("TRAILBACK_TEST_SAVE_PATH").ok().filter(|p| !p.is_empty()) } else { None }
}

/// While the window is minimised, ask WebView2 to give memory back (it keeps the page; the next
/// use may be a moment slower). Back in front it returns to normal. Needs WebView2 runtime 114+; older ones keep working as before.
#[cfg(windows)]
fn set_memory_level(window: &tauri::WebviewWindow, low: bool) {
    // Dragging the window sends dozens of resizes a second; only a change of level is passed on.
    static LAST_LOW: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    if LAST_LOW.swap(low, std::sync::atomic::Ordering::Relaxed) == low { return; }
    use webview2_com::Microsoft::Web::WebView2::Win32::{ICoreWebView2_19, COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW, COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL};
    use windows::core::Interface;
    let _ = window.with_webview(move |webview| unsafe {
        if let Ok(core) = webview.controller().CoreWebView2() {
            if let Ok(core19) = core.cast::<ICoreWebView2_19>() {
                let result = core19.SetMemoryUsageTargetLevel(if low { COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_LOW } else { COREWEBVIEW2_MEMORY_USAGE_TARGET_LEVEL_NORMAL });
                if std::env::var_os("TRAILBACK_DEBUG_MEMORY").is_some() {
                    use std::io::Write;
                    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(std::env::temp_dir().join("trailback-memory-level.txt")) {
                        let _ = writeln!(f, "low={low} result={result:?}");
                    }
                }
            }
        }
    });
}
#[cfg(not(windows))]
fn set_memory_level(_window: &tauri::WebviewWindow, _low: bool) {}

/// Windows: WebView2 says when one of its processes stops (ProcessFailed). It is written to the log with its kind; when
/// only the page's renderer is gone the page is loaded again, so the app stays up with its window instead of a blank or
/// closed one. A browser process that is gone cannot be brought back from here: it is logged, the window is left as it is.
#[cfg(windows)]
fn watch_webview_failures(app: &tauri::AppHandle, window: &tauri::WebviewWindow) {
    let app = app.clone();
    let _ = window.with_webview(move |webview| unsafe {
        use webview2_com::{Microsoft::Web::WebView2::Win32::*, ProcessFailedEventHandler};
        let Ok(core) = webview.controller().CoreWebView2() else { return };
        let handler = ProcessFailedEventHandler::create(Box::new(move |sender, args| {
            let Some(args) = args else { return Ok(()) };
            let mut kind = COREWEBVIEW2_PROCESS_FAILED_KIND::default();
            args.ProcessFailedKind(&mut kind)?;
            let (name, reload) = if kind == COREWEBVIEW2_PROCESS_FAILED_KIND_BROWSER_PROCESS_EXITED { ("browser process exited", false) }
                else if kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_EXITED { ("renderer process exited", true) }
                else if kind == COREWEBVIEW2_PROCESS_FAILED_KIND_RENDER_PROCESS_UNRESPONSIVE { ("renderer process not responding", false) }
                else if kind == COREWEBVIEW2_PROCESS_FAILED_KIND_FRAME_RENDER_PROCESS_EXITED { ("frame renderer process exited", true) }
                else if kind == COREWEBVIEW2_PROCESS_FAILED_KIND_GPU_PROCESS_EXITED { ("GPU process exited", false) }
                else { ("another WebView2 process failed", false) };
            core::log_line(&app, &format!("WebView2: {name} (kind {})", kind.0));
            if reload {
                if let Some(sender) = sender {
                    core::log_line(&app, "WebView2: the page is loaded again");
                    let _ = sender.Reload();
                }
            }
            Ok(())
        }));
        let mut token = 0i64;
        let _ = core.add_ProcessFailed(&handler, &mut token);
    });
}
#[cfg(not(windows))]
fn watch_webview_failures(_app: &tauri::AppHandle, _window: &tauri::WebviewWindow) {}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    install_panic_log();
    // The plugin decides "second start" by the app's identifier alone (a named mutex per Windows session), not by the
    // program's path or its arguments: any second Trailback, even one run from another folder, hands its arguments to the
    // first and ends itself at once with exit code 0 (inside the plugin, before this app's own code runs). A scripted
    // run that must start beside another copy sets TRAILBACK_ALLOW_SECOND_INSTANCE=1 (use another library for it).
    let mut builder = tauri::Builder::default();
    if std::env::var_os("TRAILBACK_ALLOW_SECOND_INSTANCE").is_none() {
        builder = builder
        // Only one Trailback runs at a time, as on the Mac: two copies would write the same library. A second
        // start brings the running window forward and hands it the library it was given (the Mac's onOpenURL).
        .plugin(tauri_plugin_single_instance::init(|app, argv, cwd| {
            core::log_line(app, &format!("a second start ended itself and handed over to this window: {}", argv.join(" ")));
            let _ = cwd;
            if let Some(window) = app.get_webview_window("main") {
                let _ = window.unminimize();
                let _ = window.show();
                let _ = window.set_focus();
            }
            if let Some(path) = argv.iter().skip(1).find(|a| !a.starts_with('-') && std::path::Path::new(a).is_dir()) {
                let _ = app.emit("trailback://open-library", path.clone());
            }
        }));
    }
    builder
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        // The window comes back where it was left, at its size (and maximised or not).
        .plugin(tauri_plugin_window_state::Builder::default().build())
        .manage(core::CoreProcess::default())
        .setup(|app| {
            let handle = app.handle();
            if let Some(dir) = core::log_dir(handle) {
                let _ = PANIC_LOG.set(dir.join("trailbackd.log"));
                // A run that left its marker behind did not end through the app's own exit: it was killed or crashed.
                let marker = dir.join("app-running.marker");
                if marker.exists() {
                    core::log_line(handle, "the previous run did not end through the app's own exit (killed, crashed, or the PC shut down)");
                }
                let _ = std::fs::write(&marker, format!("{}", std::process::id()));
            }
            core::log_line(handle, &format!("app started, version {}", env!("CARGO_PKG_VERSION")));
            // The core boots while the page loads; the page's own core_start then finds it running.
            if let Err(error) = core::start_core(handle, &app.state::<core::CoreProcess>(), Some(core::system_language().to_string())) {
                core::log_line(handle, &format!("core was not started early: {error}"));
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            match event {
                tauri::WindowEvent::CloseRequested { .. } => core::log_line(window.app_handle(), &format!("window '{}': close requested", window.label())),
                tauri::WindowEvent::Destroyed => core::log_line(window.app_handle(), &format!("window '{}': destroyed", window.label())),
                _ => {}
            }
            // Only the main window: minimised (or size 0x0) means not in use.
            if window.label() != "main" { return; }
            let Some(webview) = window.app_handle().get_webview_window("main") else { return };
            match event {
                // A minimised window does not always report 0x0, so ask it.
                tauri::WindowEvent::Resized(size) => set_memory_level(&webview, size.width == 0 || size.height == 0 || webview.is_minimized().unwrap_or(false)),
                tauri::WindowEvent::Focused(true) => set_memory_level(&webview, false),
                _ => {}
            }
        })
        .invoke_handler(tauri::generate_handler![
            core::core_start,
            core::core_send,
            core::core_stop,
            core::core_log_dir,
            core::timing_log,
            allow_directory,
            startup_library,
            library_stamp,
            desktop_prefers_dark,
            write_temp_file,
            open_settings_window,
            quit_app,
            test_save_path
        ])
        .build(tauri::generate_context!())
        .expect("error while building Trailback")
        .run(|app, event| {
            match event {
                tauri::RunEvent::ExitRequested { code, .. } => core::log_line(app, &format!("exit requested, code {code:?}")),
                tauri::RunEvent::Exit => {
                    core::log_line(app, "app exits (run loop ended)");
                    if let Some(dir) = core::log_dir(app) { let _ = std::fs::remove_file(dir.join("app-running.marker")); }
                    app.state::<core::CoreProcess>().stop();
                }
                tauri::RunEvent::Ready => {
                    // The state plugin restores the window as it is created; look again once it has settled.
                    let handle = app.clone();
                    std::thread::spawn(move || {
                        std::thread::sleep(std::time::Duration::from_millis(600));
                        if let Some(window) = handle.get_webview_window("main") { keep_on_screen(&window); watch_webview_failures(&handle, &window); }
                    });
                }
                _ => {}
            }
        });
}

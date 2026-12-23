//! trailbackd as a child process. This side only passes lines: each line the screen sends goes to the
//! core's standard input, and each line the core writes on standard output comes back as a
//! `core://line` event. JSON-RPC itself (ids, errors, notifications) lives in the screen
//! (src/core/rpc.ts), so an Electron shell would need only the same pipe.

use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::{Arc, Mutex};

use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager, State};

/// The folder of the core's local log (trailbackd's standard error and how it stopped). It stays on this PC:
/// nothing here is sent anywhere. The screen's 파일 > 로그 폴더 열기 shows it.
pub fn log_dir(app: &AppHandle) -> Option<PathBuf> {
    let dir = app.path().app_log_dir().ok()?;
    std::fs::create_dir_all(&dir).ok()?;
    Some(dir)
}

pub fn stamp_now() -> String { stamp() }

/// "2026-12-19 07:21:05Z", from the system clock (no time zone data needed for a log line).
fn stamp() -> String {
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) as i64;
    let (days, rest) = (secs.div_euclid(86_400), secs.rem_euclid(86_400));
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + if month <= 2 { 1 } else { 0 };
    format!("{year:04}-{month:02}-{day:02} {:02}:{:02}:{:02}Z", rest / 3_600, rest % 3_600 / 60, rest % 60)
}

/// Appends a line to trailbackd.log; a log over 1 MB is kept once as trailbackd.1.log and started again.
pub fn log_line(app: &AppHandle, text: &str) {
    let Some(dir) = log_dir(app) else { return };
    let file = dir.join("trailbackd.log");
    if std::fs::metadata(&file).map(|m| m.len() > 1_000_000).unwrap_or(false) {
        let _ = std::fs::rename(&file, dir.join("trailbackd.1.log"));
    }
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&file) {
        let _ = writeln!(f, "{} {}", stamp(), text);
    }
}

/// One line of timing (names and milliseconds, nothing else) from the screen, appended to timings.log next to the app
/// when that folder can be written (a per-user install), otherwise to the app's log folder. A log over 1 MB starts again.
#[tauri::command]
pub fn timing_log(app: AppHandle, line: String) {
    let line: String = line.chars().filter(|c| !c.is_control()).take(300).collect();
    let beside = std::env::current_exe().ok().and_then(|p| p.parent().map(|d| d.to_path_buf()));
    let mut targets: Vec<PathBuf> = Vec::new();
    if let Some(d) = beside { targets.push(d.join("timings.log")); }
    if let Some(d) = log_dir(&app) { targets.push(d.join("timings.log")); }
    for file in targets {
        if std::fs::metadata(&file).map(|m| m.len() > 1_000_000).unwrap_or(false) { let _ = std::fs::remove_file(&file); }
        if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&file) {
            let _ = writeln!(f, "{} {}", stamp(), line);
            return;
        }
    }
}

#[tauri::command]
pub fn core_log_dir(app: AppHandle) -> Option<String> {
    log_dir(&app).map(|p| p.to_string_lossy().into_owned())
}

#[derive(Default)]
pub struct CoreProcess {
    inner: Mutex<Option<Running>>,
    generation: std::sync::atomic::AtomicU64,
}

struct Running {
    child: Child,
    stdin: ChildStdin,
    /// The language the core was started with ("en" or "ko"), and which start this is: the reader of an
    /// older core must not clear the entry of a newer one.
    language: String,
    generation: u64,
}

#[derive(Clone, Serialize)]
struct Exit {
    code: Option<i32>,
    detail: String,
}

impl CoreProcess {
    pub fn stop(&self) {
        if let Some(mut running) = self.inner.lock().unwrap().take() {
            let _ = running.child.kill();
            let _ = running.child.wait();
        }
    }
}

/// Where trailbackd is: `TRAILBACKD` when set (development), otherwise next to the app's own program,
/// where the installer puts it.
fn core_program() -> Result<(PathBuf, Vec<String>), String> {
    if let Ok(path) = std::env::var("TRAILBACKD") {
        if !path.is_empty() {
            let args = std::env::var("TRAILBACKD_ARGS")
                .map(|a| a.split_whitespace().map(String::from).collect())
                .unwrap_or_default();
            return Ok((PathBuf::from(path), args));
        }
    }
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let dir = exe.parent().ok_or("The app has no folder")?;
    let name = if cfg!(windows) { "trailbackd.exe" } else { "trailbackd" };
    let program = dir.join(name);
    if !program.exists() {
        return Err(format!("trailbackd was not found at {}", program.display()));
    }
    Ok((program, Vec::new()))
}

/// The language of the PC's user interface, as the page will ask for it ("en" or "ko"), so the core can start
/// before the page has loaded. When the page asks for the other one, the core is started again.
pub fn system_language() -> &'static str {
    #[cfg(windows)]
    {
        extern "system" { fn GetUserDefaultUILanguage() -> u16; }
        // Primary language id: 0x09 English. The page treats every language that is not English as Korean.
        let id = unsafe { GetUserDefaultUILanguage() } & 0x3ff;
        return if id == 0x09 { "en" } else { "ko" };
    }
    #[cfg(not(windows))]
    {
        let value = ["LC_ALL", "LC_MESSAGES", "LANG"].iter().filter_map(|k| std::env::var(k).ok()).find(|v| !v.is_empty()).unwrap_or_default();
        if value.to_lowercase().starts_with("en") { "en" } else { "ko" }
    }
}

#[tauri::command]
pub fn core_start(app: AppHandle, state: State<'_, CoreProcess>, language: Option<String>) -> Result<(), String> {
    start_core(&app, &state, language)
}

/// Starts trailbackd, or keeps the one that runs when it has the language asked for. `setup` calls this before
/// the page exists, so the core boots while the WebView loads.
pub fn start_core(app: &AppHandle, state: &CoreProcess, language: Option<String>) -> Result<(), String> {
    let language = language.filter(|l| l == "en" || l == "ko");
    let mut guard = state.inner.lock().unwrap();
    if let Some(running) = guard.as_mut() {
        if running.child.try_wait().map(|s| s.is_none()).unwrap_or(false) {
            if language.as_ref().map_or(true, |l| *l == running.language) {
                return Ok(());
            }
            // Started for another language than the page wants: start it again (nothing has been asked of it yet).
            log_line(app, &format!("core restarted for language {:?} (was {})", language, running.language));
            let _ = running.child.kill();
            let _ = running.child.wait();
        }
    }
    let generation = state.generation.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1;
    let language_used = language.clone().unwrap_or_else(|| "ko".into());
    let (program, mut args) = core_program()?;
    // The words the core writes (hop sentences, errors) in the reader's language: English or Korean, as the Mac.
    if !args.iter().any(|a| a == "--language") {
        if let Some(language) = language.as_deref() {
            args.push("--language".into());
            args.push(language.into());
        }
    }
    // The time zone and airport tables the Mac app bundles, shipped beside the app.
    if !args.iter().any(|a| a == "--resources") {
        if let Ok(dir) = app.path().resource_dir() {
            let resources = dir.join("resources");
            if resources.join("TimeZones").is_dir() {
                args.push("--resources".into());
                args.push(resources.to_string_lossy().into_owned());
            }
        }
    }
    let mut command = Command::new(&program);
    command
        .args(&args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(windows)]
    {
        // The Swift runtime DLLs ship in resources\swift-runtime (tauri.windows.conf.json); trailbackd
        // finds them on its PATH, so no Swift install is needed on the PC. resources\heif holds the
        // libheif + libde265 DLLs; trailbackd loads TRAILBACK_LIBHEIF by full path when WIC can't decode HEIC.
        if let Ok(dir) = app.path().resource_dir() {
            let runtime = dir.join("resources").join("swift-runtime");
            if runtime.is_dir() {
                let path = std::env::var_os("PATH").unwrap_or_default();
                let mut dirs = vec![runtime];
                let heif = dir.join("resources").join("heif");
                if heif.join("heif.dll").is_file() {
                    if std::env::var_os("TRAILBACK_LIBHEIF").is_none() {
                        command.env("TRAILBACK_LIBHEIF", heif.join("heif.dll"));
                    }
                    dirs.push(heif);
                }
                dirs.extend(std::env::split_paths(&path));
                if let Ok(joined) = std::env::join_paths(dirs) {
                    command.env("PATH", joined);
                }
            }
        }
        // Reading the whole database through in the background competes with the first screen's own reads for the same
        // drive: on one Windows PC it put the first screen off by about 3 s on average (7 runs).
        if std::env::var_os("TRAILBACK_WARM").is_none() {
            command.env("TRAILBACK_WARM", "0");
        }
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        command.creation_flags(CREATE_NO_WINDOW);
    }
    let mut child = command
        .spawn()
        .map_err(|e| format!("Could not start {}: {e}", program.display()))?;
    let stdin = child.stdin.take().ok_or("trailbackd has no input")?;
    let stdout = child.stdout.take().ok_or("trailbackd has no output")?;
    let stderr = child.stderr.take().ok_or("trailbackd has no error output")?;

    // The last few kB of standard error, to say why it stopped.
    let tail = Arc::new(Mutex::new(String::new()));
    {
        let tail = tail.clone();
        let app = app.clone();
        std::thread::spawn(move || {
            for line in BufReader::new(stderr).lines().map_while(Result::ok) {
                eprintln!("trailbackd: {line}");
                log_line(&app, &format!("stderr: {line}"));
                let mut t = tail.lock().unwrap();
                t.push_str(&line);
                t.push('\n');
                if t.len() > 4000 {
                    let cut = t.len() - 4000;
                    let cut = (cut..t.len()).find(|&i| t.is_char_boundary(i)).unwrap_or(t.len());
                    t.drain(..cut);
                }
            }
        });
    }
    {
        let app = app.clone();
        std::thread::spawn(move || {
            let mut reader = BufReader::new(stdout);
            let mut buffer = Vec::new();
            loop {
                buffer.clear();
                match reader.read_until(b'\n', &mut buffer) {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {
                        let line = String::from_utf8_lossy(&buffer);
                        let line = line.trim_end_matches(['\r', '\n']);
                        if !line.is_empty() {
                            let _ = app.emit("core://line", line);
                        }
                    }
                }
            }
            // Output closed: the core has stopped. Collect its exit code.
            let state = app.state::<CoreProcess>();
            let code = {
                let mut guard = state.inner.lock().unwrap();
                // A newer core owns the entry now: this one was replaced on purpose, nothing to report.
                if guard.as_ref().map_or(false, |r| r.generation != generation) { return; }
                let code = guard
                    .as_mut()
                    .and_then(|r| r.child.wait().ok())
                    .and_then(|s| s.code());
                *guard = None;
                code
            };
            std::thread::sleep(std::time::Duration::from_millis(50));
            let detail = tail.lock().unwrap().clone();
            log_line(&app, &format!("core stopped, exit code {}", code.map(|c| c.to_string()).unwrap_or_else(|| "none".into())));
            let _ = app.emit("core://exit", Exit { code, detail });
        });
    }
    log_line(&app, &format!("core started: {}", program.display()));
    *guard = Some(Running { child, stdin, language: language_used, generation });
    Ok(())
}

#[tauri::command]
pub fn core_send(state: State<'_, CoreProcess>, line: String) -> Result<(), String> {
    let mut guard = state.inner.lock().unwrap();
    let running = guard.as_mut().ok_or("trailbackd is not running")?;
    running
        .stdin
        .write_all(line.as_bytes())
        .and_then(|_| running.stdin.write_all(b"\n"))
        .and_then(|_| running.stdin.flush())
        .map_err(|e| format!("Could not write to trailbackd: {e}"))
}

#[tauri::command]
pub fn core_stop(state: State<'_, CoreProcess>) {
    state.stop();
}

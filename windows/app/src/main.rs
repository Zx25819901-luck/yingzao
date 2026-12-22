// 映造 YingZao — Tauri 2 shell.
//
// Responsibilities (ARCHITECTURE-PC.md): window + Web frontend + lifecycle of
// the Python sidecar. All media/AI work lives in the sidecar
// (windows/sidecar, packaged with PyInstaller as yingzao-sidecar.exe and
// placed next to this executable, or found via YINGZAO_SIDECAR env var in dev).
//
// The sidecar prints one readiness line on stdout:
//   "YingZao sidecar on 127.0.0.1:<port> token=<hex>"
// We parse it and hand {port, token} to the frontend via the `sidecar_info`
// command; the frontend then talks HTTP to the sidecar directly with the
// X-YingZao-Token header. The token is per-launch and never persisted.

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::io::{BufRead, BufReader};
use std::process::{Child, Command, Stdio};
use std::sync::Mutex;

use serde::Serialize;
use tauri::State;

#[derive(Clone, Serialize)]
struct SidecarInfo {
    port: u16,
    token: String,
}

struct AppState {
    info: Mutex<Option<SidecarInfo>>,
    child: Mutex<Option<Child>>,
}

#[tauri::command]
fn sidecar_info(state: State<'_, AppState>) -> Option<SidecarInfo> {
    state.info.lock().unwrap().clone()
}

fn sidecar_command() -> Command {
    if let Ok(path) = std::env::var("YINGZAO_SIDECAR") {
        // Dev mode: e.g. YINGZAO_SIDECAR="python -m yingzao.server"
        let mut parts = path.split_whitespace();
        let program = parts.next().unwrap_or("python").to_string();
        let mut cmd = Command::new(program);
        cmd.args(parts.collect::<Vec<_>>());
        return cmd;
    }
    // Packaged mode: PyInstaller one-file binary next to the app executable.
    let exe_dir = std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|d| d.to_path_buf()))
        .unwrap_or_else(|| std::path::PathBuf::from("."));
    let mut cmd = Command::new(exe_dir.join("yingzao-sidecar.exe"));
    cmd.arg("0"); // port 0 = auto-assign; actual port comes from stdout line
    cmd
}

fn spawn_sidecar(state: &AppState) {
    let mut cmd = sidecar_command();
    cmd.stdout(Stdio::piped()).stderr(Stdio::null());
    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            eprintln!("failed to spawn sidecar: {e}");
            return;
        }
    };
    if let Some(stdout) = child.stdout.take() {
        let reader = BufReader::new(stdout);
        for line in reader.lines().take(20) {
            let Ok(line) = line else { break };
            // "YingZao sidecar on 127.0.0.1:8765 token=abcd..."
            if let (Some(p), Some(t)) = (line.rfind(':'), line.find("token=")) {
                let port_str: String = line[p + 1..]
                    .chars()
                    .take_while(|c| c.is_ascii_digit())
                    .collect();
                if let Ok(port) = port_str.parse::<u16>() {
                    let token = line[t + 6..].trim().to_string();
                    *state.info.lock().unwrap() = Some(SidecarInfo { port, token });
                    break;
                }
            }
        }
    }
    *state.child.lock().unwrap() = Some(child);
}

fn main() {
    let state = AppState {
        info: Mutex::new(None),
        child: Mutex::new(None),
    };
    spawn_sidecar(&state);
    tauri::Builder::default()
        .manage(state)
        .invoke_handler(tauri::generate_handler![sidecar_info])
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { .. } = event {
                if let Some(state) = window.try_state::<AppState>() {
                    if let Some(mut child) = state.child.lock().unwrap().take() {
                        let _ = child.kill();
                    }
                }
            }
        })
        .run(tauri::generate_context!())
        .expect("error while running YingZao");
}

#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use serde::Serialize;
use std::sync::Mutex;
use tauri::{Manager, RunEvent};
use tauri_plugin_shell::process::CommandChild;
use tauri_plugin_shell::ShellExt;

const CURRENT_VERSION: &str = "2.3.0";

struct EngineChildState(Mutex<Option<CommandChild>>);

#[derive(Serialize)]
struct AppVersionInfo {
    current_version: String,
    engine_port: u16,
}

#[tauri::command]
fn get_app_info() -> AppVersionInfo {
    AppVersionInfo {
        current_version: CURRENT_VERSION.to_string(),
        engine_port: 18421,
    }
}

#[tauri::command]
fn exit_for_update(app: tauri::AppHandle) {
    if let Some(state) = app.try_state::<EngineChildState>() {
        if let Ok(mut guard) = state.0.lock() {
            if let Some(child) = guard.take() {
                let _ = child.kill();
            }
        }
    }
    app.exit(0);
}

fn main() {
    let app = tauri::Builder::default()
        .manage(EngineChildState(Mutex::new(None)))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_shell::init())
        .setup(|app| {
            let mut args = vec!["--port".to_string(), "18421".to_string()];
            if let Ok(res_dir) = app.path().resource_dir() {
                let fonts_dir = res_dir.join("resources").join("fonts");
                if fonts_dir.exists() {
                    args.push("--fonts-dir".to_string());
                    args.push(fonts_dir.to_string_lossy().to_string());
                } else {
                    let alt = res_dir.join("fonts");
                    if alt.exists() {
                        args.push("--fonts-dir".to_string());
                        args.push(alt.to_string_lossy().to_string());
                    }
                }
            }
            if let Ok(sidecar) = app.shell().sidecar("moyun-engine") {
                if let Ok((_rx, child)) = sidecar.args(args).spawn() {
                    if let Some(state) = app.try_state::<EngineChildState>() {
                        if let Ok(mut guard) = state.0.lock() {
                            *guard = Some(child);
                        }
                    }
                }
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![get_app_info, exit_for_update])
        .build(tauri::generate_context!())
        .expect("error while building MoYunEPUB");

    app.run(|app_handle, event| {
        if matches!(event, RunEvent::Exit | RunEvent::ExitRequested { .. }) {
            if let Some(state) = app_handle.try_state::<EngineChildState>() {
                if let Ok(mut guard) = state.0.lock() {
                    if let Some(child) = guard.take() {
                        let _ = child.kill();
                    }
                }
            }
        }
    });
}

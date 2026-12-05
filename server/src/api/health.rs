//! `GET /api/health` : état du serveur pour la sonde de santé de Docker.
//!
//! Sans authentification et sans détail : trois booléens, jamais de chemin,
//! de version ni de message d'erreur.

use crate::http::{self, Resp};
use crate::services::recording_scheduler::resolve_ffmpeg_path;
use crate::state::SharedState;
use crate::util::LockExt;
use serde_json::{Value, json};
use std::path::Path;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

/// Le planificateur tourne toutes les 10 s : sans passage depuis ce délai,
/// sa boucle est bloquée ou morte.
const SCHEDULER_MAX_SILENCE: Duration = Duration::from_secs(90);

/// Le binaire FFmpeg ne change pas pendant la vie du serveur : une
/// vérification par minute suffit, la sonde passe toutes les 30 s.
const FFMPEG_CACHE: Duration = Duration::from_secs(60);

static FFMPEG_FOUND: LazyLock<Mutex<Option<(Instant, bool)>>> = LazyLock::new(Default::default);

pub async fn handle(state: &SharedState) -> Resp {
    let db = state.db.ping();
    let ffmpeg = ffmpeg_available();
    let scheduler = state
        .scheduler
        .heartbeat_age()
        .is_some_and(|age| age <= SCHEDULER_MAX_SILENCE);
    let (status, body) = report(db, ffmpeg, scheduler);
    http::json(status, &body)
}

/// Code HTTP et corps de la réponse : 200 si tout va bien, 503 sinon.
fn report(db: bool, ffmpeg: bool, scheduler: bool) -> (u16, Value) {
    let ok = db && ffmpeg && scheduler;
    (
        if ok { 200 } else { 503 },
        json!({
            "status": if ok { "ok" } else { "degraded" },
            "db": db,
            "ffmpeg": ffmpeg,
            "scheduler": scheduler,
        }),
    )
}

fn ffmpeg_available() -> bool {
    let mut cache = FFMPEG_FOUND.lock_ok();
    if let Some((at, found)) = *cache
        && at.elapsed() < FFMPEG_CACHE
    {
        return found;
    }
    let found = binary_found(&resolve_ffmpeg_path());
    *cache = Some((Instant::now(), found));
    found
}

/// Chemin direct, ou nom cherché dans le PATH.
fn binary_found(name: &str) -> bool {
    if name.contains('/') || name.contains('\\') {
        return is_executable(Path::new(name));
    }
    std::env::var_os("PATH")
        .map(|paths| {
            std::env::split_paths(&paths).any(|dir| {
                is_executable(&dir.join(name)) || is_executable(&dir.join(format!("{name}.exe")))
            })
        })
        .unwrap_or(false)
}

#[cfg(unix)]
fn is_executable(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

#[cfg(not(unix))]
fn is_executable(path: &Path) -> bool {
    path.is_file()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tout_va_bien() {
        let (status, body) = report(true, true, true);
        assert_eq!(status, 200);
        assert_eq!(
            body,
            json!({"status": "ok", "db": true, "ffmpeg": true, "scheduler": true})
        );
    }

    #[test]
    fn un_organe_en_panne_donne_503() {
        for (db, ffmpeg, scheduler) in [
            (false, true, true),
            (true, false, true),
            (true, true, false),
        ] {
            let (status, body) = report(db, ffmpeg, scheduler);
            assert_eq!(status, 503);
            assert_eq!(body["status"], "degraded");
        }
    }

    #[test]
    fn binaire_introuvable_ou_present() {
        assert!(!binary_found("/nonexistent/ffmpeg"));
        assert!(!binary_found("xtremflow-binaire-inexistant"));
        #[cfg(unix)]
        {
            assert!(binary_found("/bin/sh"));
            assert!(binary_found("sh"));
        }
    }
}

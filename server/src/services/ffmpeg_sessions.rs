//! Registre des processus FFmpeg de transcodage (direct, film, lecture
//! d'enregistrement).
//!
//! Responsabilités :
//! - un processus par identifiant de session (`live_{id}_{qualité}`, …)
//! - le « reaper » tue les sessions inactives au-delà d'un délai (plus aucun
//!   spectateur ne demande de segment)
//! - le dossier temporaire HLS est vidé au démarrage (orphelins d'un crash)
//! - l'arrêt du serveur tue tout (pas d'FFmpeg orphelin après `docker stop`)

use crate::util::LockExt;
use crate::util::log_redactor::redact_url;
use crate::util::process::ManagedChild;
use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{Duration, Instant, SystemTime};
use tokio::io::{AsyncBufReadExt, BufReader};

const LIVE_IDLE_TIMEOUT: Duration = Duration::from_secs(4 * 60);
const VOD_IDLE_TIMEOUT: Duration = Duration::from_secs(15 * 60);

/// Taille maximale du dossier HLS temporaire (`HLS_TMP_MAX_MB`, 0 = sans limite).
const DEFAULT_HLS_TMP_MAX_MB: u64 = 4096;

/// Une session demandée depuis moins de ce délai est tenue pour regardée :
/// jamais purgée pour faire de la place.
const PURGE_MIN_IDLE: Duration = Duration::from_secs(30);

/// Playlist d'un direct non réécrite depuis ce délai : FFmpeg est bloqué.
const LIVE_STALL_TIMEOUT: Duration = Duration::from_secs(45);

static EPOCH: LazyLock<Instant> = LazyLock::new(Instant::now);

fn now_ms() -> u64 {
    EPOCH.elapsed().as_millis() as u64
}

/// Une session FFmpeg en cours.
pub struct FfmpegSession {
    pub id: String,
    pub child: ManagedChild,
    pub dir: PathBuf,
    pub is_live: bool,
    pub started_at: Instant,
    last_access_ms: AtomicU64,
    /// Dernières lignes de stderr, pour le diagnostic d'un échec rapide.
    recent_stderr: Mutex<VecDeque<String>>,
}

impl FfmpegSession {
    pub fn touch(&self) {
        self.last_access_ms.store(now_ms(), Ordering::Relaxed);
    }

    /// Temps écoulé depuis la dernière requête de playlist ou de segment.
    pub fn idle_for(&self) -> Duration {
        Duration::from_millis(now_ms().saturating_sub(self.last_access_ms.load(Ordering::Relaxed)))
    }

    pub fn exited(&self) -> bool {
        self.child.has_exited()
    }

    pub fn exit_code(&self) -> Option<i32> {
        self.child.exit_code()
    }

    pub fn playlist_path(&self) -> PathBuf {
        self.dir.join("playlist.m3u8")
    }

    fn stderr_text(&self) -> String {
        self.recent_stderr
            .lock_ok()
            .iter()
            .cloned()
            .collect::<String>()
            .trim()
            .to_string()
    }
}

pub struct FfmpegSessionManager {
    pub base_dir: PathBuf,
    /// Taille maximale du dossier HLS en octets (0 = sans limite).
    max_bytes: u64,
    sessions: Mutex<HashMap<String, Arc<FfmpegSession>>>,
}

/// Taille cumulée des fichiers sous [dir] (0 si absent).
fn dir_size(dir: &Path) -> u64 {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return 0;
    };
    entries
        .flatten()
        .map(|e| match e.metadata() {
            Ok(m) if m.is_dir() => dir_size(&e.path()),
            Ok(m) => m.len(),
            Err(_) => 0,
        })
        .sum()
}

/// Sessions à fermer pour passer de [total] octets sous [max] : les plus
/// inactives d'abord, jamais celles demandées depuis moins de
/// [PURGE_MIN_IDLE]. [sessions] : (identifiant, inactivité, taille).
fn sessions_to_purge(sessions: &[(String, Duration, u64)], total: u64, max: u64) -> Vec<String> {
    if total <= max {
        return Vec::new();
    }
    let mut idle: Vec<&(String, Duration, u64)> = sessions
        .iter()
        .filter(|(_, idle, _)| *idle >= PURGE_MIN_IDLE)
        .collect();
    idle.sort_by_key(|(_, idle, _)| std::cmp::Reverse(*idle));
    let mut remaining = total;
    let mut out = Vec::new();
    for (id, _, size) in idle {
        if remaining <= max {
            break;
        }
        remaining = remaining.saturating_sub(*size);
        out.push(id.clone());
    }
    out
}

fn playlist_contains(path: &Path, needle: &str) -> bool {
    std::fs::read_to_string(path).is_ok_and(|c| c.contains(needle))
}

impl FfmpegSessionManager {
    pub fn new(base_dir: PathBuf) -> Self {
        let max_mb = std::env::var("HLS_TMP_MAX_MB")
            .ok()
            .and_then(|v| v.trim().parse().ok())
            .unwrap_or(DEFAULT_HLS_TMP_MAX_MB);
        Self {
            base_dir,
            max_bytes: max_mb.saturating_mul(1024 * 1024),
            sessions: Mutex::new(HashMap::new()),
        }
    }

    /// Ramène le dossier HLS sous `HLS_TMP_MAX_MB` en fermant les sessions
    /// inactives les plus anciennes (jamais une session regardée).
    ///
    /// POURQUOI : les films et enregistrements transcodés gardent tous leurs
    /// segments jusqu'au délai d'inactivité (15 min) ; quelques films
    /// consécutifs remplissaient le disque du conteneur.
    pub fn enforce_size_limit(&self) {
        if self.max_bytes == 0 {
            return;
        }
        let candidates: Vec<(String, Duration, u64)> = {
            let sessions = self.sessions.lock_ok();
            sessions
                .values()
                .map(|s| (s.id.clone(), s.idle_for(), dir_size(&s.dir)))
                .collect()
        };
        let total = dir_size(&self.base_dir);
        for id in sessions_to_purge(&candidates, total, self.max_bytes) {
            println!(
                "[FFmpegManager] Dossier HLS trop gros ({} Mo, limite {} Mo) : purge de {id}",
                total / (1024 * 1024),
                self.max_bytes / (1024 * 1024)
            );
            self.kill_session(&id);
        }
    }

    /// Vide les dossiers orphelins et démarre le reaper. Une fois au démarrage.
    pub fn init(self: &Arc<Self>) {
        if self.base_dir.exists()
            && let Err(e) = std::fs::remove_dir_all(&self.base_dir)
        {
            println!("[FFmpegManager] Could not wipe temp dir: {e}");
        }
        let _ = std::fs::create_dir_all(&self.base_dir);

        let this = self.clone();
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(Duration::from_secs(60));
            interval.tick().await;
            loop {
                interval.tick().await;
                this.reap();
                this.enforce_size_limit();
            }
        });
    }

    pub fn get(&self, id: &str) -> Option<Arc<FfmpegSession>> {
        self.sessions.lock_ok().get(id).cloned()
    }

    /// Marque une session comme utilisée (routes de playlist ET de segment).
    pub fn touch(&self, id: &str) {
        if let Some(session) = self.get(id) {
            session.touch();
        }
    }

    pub fn contains(&self, id: &str) -> bool {
        self.sessions.lock_ok().contains_key(id)
    }

    fn needs_start_for(existing: Option<&Arc<FfmpegSession>>, is_live: bool) -> bool {
        let Some(existing) = existing else {
            return true;
        };
        if !existing.exited() {
            return false;
        }
        // Un transcodage VOD/enregistrement terminé proprement reste lisible
        // depuis ses segments : on le réutilise au lieu de retranscoder.
        is_live
            || existing.exit_code() != Some(0)
            || !playlist_contains(&existing.playlist_path(), "#EXT-X-ENDLIST")
    }

    /// Vrai si [get_or_start] lancerait un nouveau processus — donc une
    /// nouvelle connexion au fournisseur.
    pub fn needs_start(&self, id: &str, is_live: bool) -> bool {
        let sessions = self.sessions.lock_ok();
        Self::needs_start_for(sessions.get(id), is_live)
    }

    /// Session saine existante, ou nouveau processus FFmpeg. Le dossier de
    /// session est recréé pour une nouvelle session ; [args] y est exécuté.
    pub fn get_or_start(
        &self,
        id: &str,
        is_live: bool,
        ffmpeg_path: &str,
        args: &[String],
    ) -> std::io::Result<Arc<FfmpegSession>> {
        let mut sessions = self.sessions.lock_ok();
        let existing = sessions.get(id).cloned();
        if let Some(existing) = &existing {
            if !Self::needs_start_for(Some(existing), is_live) {
                existing.touch();
                return Ok(existing.clone());
            }
            // Processus mort : nettoyer avant de relancer.
            sessions.remove(id);
            existing.child.terminate();
            let _ = std::fs::remove_dir_all(&existing.dir);
        }

        let dir = self.base_dir.join(id);
        if dir.exists() {
            let _ = std::fs::remove_dir_all(&dir);
        }
        std::fs::create_dir_all(&dir)?;

        let mut child = tokio::process::Command::new(ffmpeg_path)
            .args(args)
            .current_dir(&dir)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()?;
        let stderr = child.stderr.take();
        let managed = ManagedChild::spawn(child);

        let session = Arc::new(FfmpegSession {
            id: id.to_string(),
            child: managed,
            dir,
            is_live,
            started_at: Instant::now(),
            last_access_ms: AtomicU64::new(now_ms()),
            recent_stderr: Mutex::new(VecDeque::new()),
        });
        sessions.insert(id.to_string(), session.clone());
        drop(sessions);

        if let Some(stderr) = stderr {
            let s = session.clone();
            tokio::spawn(async move {
                let mut lines = BufReader::new(stderr).lines();
                while let Ok(Some(line)) = lines.next_line().await {
                    {
                        let mut recent = s.recent_stderr.lock_ok();
                        recent.push_back(format!("{line}\n"));
                        if recent.len() > 20 {
                            recent.pop_front();
                        }
                    }
                    // FFmpeg rappelle l'URL d'entrée (« Input #0 … from
                    // 'http://…' ») : masquer les identifiants Xtream.
                    println!("[FFmpeg {}] {}", s.id, redact_url(&line));
                }
            });
        }

        let s = session.clone();
        tokio::spawn(async move {
            let code = s.child.wait().await;
            println!("[FFmpegManager] Session {} exited with code {code}", s.id);
        });

        Ok(session)
    }

    /// Attend que la playlist de la session référence au moins
    /// [min_segments] segments. Échoue vite si le processus meurt avant d'avoir
    /// produit quoi que ce soit, en renvoyant son stderr récent.
    ///
    /// [min_segments] > 1 donne au lecteur une avance de démarrage. Une
    /// playlist déjà close (`#EXT-X-ENDLIST`) est rendue telle quelle.
    pub async fn wait_for_playlist(
        &self,
        session: &FfmpegSession,
        min_segments: usize,
    ) -> (bool, Option<String>) {
        let playlist = session.playlist_path();
        let deadline = Instant::now() + Duration::from_secs(30);

        while Instant::now() < deadline {
            if let Ok(content) = tokio::fs::read_to_string(&playlist).await {
                let segments = content.matches(".ts").count();
                if segments >= min_segments || (segments > 0 && content.contains("#EXT-X-ENDLIST"))
                {
                    return (true, None);
                }
            }
            if session.exited() {
                // Un encodeur terminé proprement avec moins de segments que
                // demandé a simplement fini : c'est un succès.
                if session.exit_code() == Some(0) && playlist_contains(&playlist, ".ts") {
                    return (true, None);
                }
                return (
                    false,
                    Some(format!(
                        "FFmpeg exited ({}): {}",
                        session.exit_code().unwrap_or(-1),
                        session.stderr_text()
                    )),
                );
            }
            // 100 ms : à 500 ms, on ajoutait en moyenne un quart de seconde
            // de latence pure entre la disponibilité de la playlist et sa
            // réponse.
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        // Délai écoulé : mieux vaut servir ce qui existe que rien.
        if playlist_contains(&playlist, ".ts") {
            return (true, None);
        }
        (false, Some("Timeout waiting for transcoder".to_string()))
    }

    pub fn kill_session(&self, id: &str) {
        let Some(session) = self.sessions.lock_ok().remove(id) else {
            return;
        };
        session.child.terminate();
        if session.dir.exists()
            && let Err(e) = std::fs::remove_dir_all(&session.dir)
        {
            println!("[FFmpegManager] Could not delete dir for {id}: {e}");
        }
    }

    /// Tue les sessions sœurs d'un même contenu (`rec_<id>_t0`,
    /// `rec_<id>_t600`…) que plus personne ne consomme depuis 30 s.
    ///
    /// Chaque saut hors de la zone déjà transcodée démarre un FFmpeg à un
    /// nouvel offset ; sans ce ménage, une poignée d'allers-retours dans la
    /// barre de progression laisserait autant de processus vivants jusqu'au
    /// TTL de 15 minutes.
    pub fn kill_idle_siblings(&self, prefix: &str, keep: &str) {
        let stale: Vec<String> = self
            .sessions
            .lock_ok()
            .values()
            .filter(|s| s.id != keep && s.id.starts_with(prefix))
            .filter(|s| s.idle_for() >= Duration::from_secs(30))
            .map(|s| s.id.clone())
            .collect();
        for id in stale {
            println!("[FFmpegManager] Dropping stale sibling {id}");
            self.kill_session(&id);
        }
    }

    pub fn kill_all(&self) {
        let ids: Vec<String> = self.sessions.lock_ok().keys().cloned().collect();
        println!("[FFmpegManager] Killing {} session(s)", ids.len());
        for id in ids {
            self.kill_session(&id);
        }
    }

    fn reap(&self) {
        let sessions: Vec<Arc<FfmpegSession>> = self.sessions.lock_ok().values().cloned().collect();
        for session in sessions {
            let timeout = if session.is_live {
                LIVE_IDLE_TIMEOUT
            } else {
                VOD_IDLE_TIMEOUT
            };
            let idle = session.idle_for();

            // Les sessions terminées gardent leurs segments jusqu'au délai
            // d'inactivité : un film transcodé est souvent encore regardé.
            if idle > timeout {
                println!(
                    "[FFmpegManager] Reaping idle session {} (idle {}s)",
                    session.id,
                    idle.as_secs()
                );
                self.kill_session(&session.id);
                continue;
            }

            // Chien de garde : un direct dont la playlist n'est plus réécrite
            // est bloqué sur une source figée. Le tuer laisse la prochaine
            // requête du lecteur relancer le transcodeur.
            if session.is_live && !session.exited() && Self::is_stalled(&session) {
                println!(
                    "[FFmpegManager] Restarting stalled live session {}",
                    session.id
                );
                self.kill_session(&session.id);
            }
        }
    }

    fn is_stalled(session: &FfmpegSession) -> bool {
        match std::fs::metadata(session.playlist_path()).and_then(|m| m.modified()) {
            Ok(modified) => SystemTime::now()
                .duration_since(modified)
                .is_ok_and(|age| age > LIVE_STALL_TIMEOUT),
            // Jamais rien produit : délai compté depuis le démarrage.
            Err(_) => session.started_at.elapsed() > LIVE_STALL_TIMEOUT,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(id: &str, idle_s: u64, size: u64) -> (String, Duration, u64) {
        (id.to_string(), Duration::from_secs(idle_s), size)
    }

    #[test]
    fn sous_la_limite_rien_n_est_purge() {
        assert!(sessions_to_purge(&[s("a", 900, 10)], 10, 100).is_empty());
    }

    #[test]
    fn les_plus_inactives_partent_d_abord_jusqu_a_passer_sous_la_limite() {
        let sessions = [
            s("recente", 40, 50),
            s("ancienne", 800, 50),
            s("milieu", 300, 50),
        ];
        assert_eq!(sessions_to_purge(&sessions, 150, 100), vec!["ancienne"]);
        assert_eq!(
            sessions_to_purge(&sessions, 150, 40),
            vec!["ancienne", "milieu", "recente"]
        );
    }

    #[test]
    fn une_session_regardee_n_est_jamais_purgee() {
        let sessions = [s("regardee", 5, 500), s("ancienne", 100, 10)];
        assert_eq!(sessions_to_purge(&sessions, 510, 100), vec!["ancienne"]);
    }

    #[test]
    fn taille_d_un_dossier_recursive() {
        let dir = std::env::temp_dir().join(format!("xf-size-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(dir.join("a/b")).unwrap();
        std::fs::write(dir.join("x.ts"), vec![0u8; 100]).unwrap();
        std::fs::write(dir.join("a/b/y.ts"), vec![0u8; 50]).unwrap();
        assert_eq!(dir_size(&dir), 150);
        assert_eq!(dir_size(&dir.join("absent")), 0);
        let _ = std::fs::remove_dir_all(&dir);
    }
}

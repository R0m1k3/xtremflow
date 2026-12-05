pub mod asset_versioning;
pub mod b64;
pub mod log_redactor;
pub mod media_probe;
pub mod password;
pub mod process;
pub mod safe_path;
pub mod ssrf;

/// En-tête des requêtes que le serveur s'adresse à lui-même (captures du
/// planificateur vers `/api/live/…`).
pub const INTERNAL_TOKEN_HEADER: &str = "x-xtremflow-internal";

/// Jeton aléatoire, propre à ce processus, qui authentifie ces requêtes.
///
/// POURQUOI : elles n'ont pas de session. Les accepter sur la seule foi de
/// l'adresse de bouclage laissait passer tout ce qui tourne sur la même
/// machine — dont un reverse proxy local qui n'ajoute pas X-Forwarded-For.
pub fn internal_token() -> &'static str {
    static TOKEN: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    TOKEN.get_or_init(|| uuid::Uuid::new_v4().simple().to_string())
}

static LOCAL_PORT: std::sync::atomic::AtomicU16 = std::sync::atomic::AtomicU16::new(8089);

/// Port d'écoute réel (`--port`), noté au démarrage.
pub fn set_local_port(port: u16) {
    LOCAL_PORT.store(port, std::sync::atomic::Ordering::Relaxed);
}

/// URL absolue d'un chemin `/api/…` de ce serveur. Le port était écrit en
/// dur (8089) : lancé sur un autre port, aucun enregistrement ne démarrait.
pub fn internal_url(path: &str) -> String {
    let port = LOCAL_PORT.load(std::sync::atomic::Ordering::Relaxed);
    format!("http://127.0.0.1:{port}{path}")
}

/// URL servie par ce serveur lui-même (voir [`internal_token`]).
pub fn is_internal_url(url: &str) -> bool {
    url.starts_with(&internal_url("/"))
}

/// Protocoles laissés à un FFmpeg qui lit une URL du réseau
/// (`-protocol_whitelist`).
pub const NETWORK_PROTOCOLS: &str = "http,https,tcp,tls,crypto";

/// Verrous `std::sync` tolérants à l'empoisonnement.
///
/// POURQUOI : un `unwrap()` sur un verrou empoisonné propage la panique d'une
/// tâche à toutes les suivantes (planificateur, sessions, base) : un seul
/// bug éteignait tout le serveur. Les données protégées restent cohérentes
/// pour ce code (compteurs, registres) : on reprend la main sur le verrou.
pub trait LockExt<T> {
    fn lock_ok(&self) -> std::sync::MutexGuard<'_, T>;
}

impl<T> LockExt<T> for std::sync::Mutex<T> {
    fn lock_ok(&self) -> std::sync::MutexGuard<'_, T> {
        self.lock().unwrap_or_else(|e| e.into_inner())
    }
}

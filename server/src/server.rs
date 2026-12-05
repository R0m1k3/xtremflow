//! Point d'entrée HTTP : middlewares puis cascade API → proxy Xtream →
//! streaming → fichiers statiques, à l'identique de l'ancien serveur.

use crate::api::{
    account, admin, auto_rules, health, logo, player_log, recordings, static_files, xtream_api,
};
use crate::dart_time::now_local_iso;
use crate::http::{self, Req, Resp, client_ip, extract_token, is_miss, mounted, socket_ip};
use crate::state::SharedState;
use crate::util::LockExt;
use crate::util::log_redactor::redact_url;
use axum::extract::{ConnectInfo, Request, State};
use axum::http::Method;
use std::collections::{HashMap, VecDeque};
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Corps de requête maximal lu en mémoire. Il est lu AVANT l'authentification
/// et toutes les routes reçoivent de petits JSON : 1 Mo suffit, là où 16 Mo
/// par connexion laissaient un inconnu remplir la mémoire.
const MAX_BODY: usize = 1024 * 1024;

/// Limiteur glissant par IP sur une minute.
pub struct RateLimiter {
    limit: usize,
    history: Arc<Mutex<HashMap<String, VecDeque<Instant>>>>,
}

impl RateLimiter {
    pub fn new(limit: usize) -> Self {
        let history: Arc<Mutex<HashMap<String, VecDeque<Instant>>>> = Arc::default();
        // Ménage toutes les 5 minutes (pas de fuite mémoire par IP).
        let h = history.clone();
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(Duration::from_secs(300));
            interval.tick().await;
            loop {
                interval.tick().await;
                h.lock_ok().retain(|_, times| {
                    times.retain(|t| t.elapsed() < Duration::from_secs(120));
                    !times.is_empty()
                });
            }
        });
        Self { limit, history }
    }

    /// Enregistre une requête ; `false` si la limite est atteinte.
    pub fn allow(&self, ip: &str) -> bool {
        let mut history = self.history.lock_ok();
        let times = history.entry(ip.to_string()).or_default();
        while times
            .front()
            .is_some_and(|t| t.elapsed() >= Duration::from_secs(60))
        {
            times.pop_front();
        }
        if times.len() >= self.limit {
            return false;
        }
        times.push_back(Instant::now());
        true
    }
}

/// Handler axum unique : lit le corps puis applique la chaîne complète.
pub async fn entry(
    State(state): State<SharedState>,
    ConnectInfo(remote): ConnectInfo<SocketAddr>,
    request: Request,
) -> Resp {
    let (parts, body) = request.into_parts();
    let body = match axum::body::to_bytes(body, MAX_BODY).await {
        Ok(b) => b,
        Err(_) => return http::text(413, "Request Entity Too Large"),
    };
    let req = Req {
        method: parts.method,
        path: parts.uri.path().trim_start_matches('/').to_string(),
        query: parts.uri.query().unwrap_or("").to_string(),
        headers: parts.headers,
        body,
        remote: Some(remote),
        user: None,
        user_id: None,
    };
    handle(&state, req).await
}

pub async fn handle(state: &SharedState, req: Req) -> Resp {
    // Journal masqué : le chemin de /api/xtream/<url> porte les
    // identifiants Xtream en clair.
    let started = Instant::now();
    let log_target = if req.query.is_empty() {
        format!("/{}", req.path)
    } else {
        format!("/{}?{}", req.path, req.query)
    };
    let method = req.method.clone();
    let log_path = req.path.clone();

    let mut resp = security_chain(state, req).await;
    add_security_headers(&mut resp);
    crate::compression::mark_streams(&log_path, &mut resp);

    // Un segment HLS ou un logo servi sans erreur n'apporte rien au
    // diagnostic et noyait le journal (un segment toutes les 2 à 4 s par
    // spectateur) : seuls les échecs sont écrits.
    let status = resp.status().as_u16();
    if status >= 400 || !is_routine_asset(&method, &log_path) {
        println!(
            "{} {status} {method} {} ({}ms)",
            now_local_iso(),
            redact_url(&log_target),
            started.elapsed().as_millis()
        );
    }
    resp
}

/// Requête de routine qui ne se journalise qu'en cas d'erreur : logo ou
/// segment HLS (`.ts` d'une session `<id>/<qualité>/seg.ts`, hors flux
/// continus `<id>.ts` et `turbo.ts`, dont l'ouverture est utile à lire).
fn is_routine_asset(method: &Method, path: &str) -> bool {
    if *method != Method::GET {
        return false;
    }
    if path == "api/logo" {
        return true;
    }
    let rest = ["api/live/", "api/vod/", "api/recordings/stream/"]
        .iter()
        .find_map(|prefix| path.strip_prefix(prefix));
    let Some(rest) = rest else { return false };
    let parts: Vec<&str> = rest.split('/').filter(|p| !p.is_empty()).collect();
    parts.len() >= 2
        && parts.last().is_some_and(|f| {
            (f.ends_with(".ts") && *f != "turbo.ts") || f.ends_with(".m4s") || f.ends_with(".aac")
        })
}

fn add_security_headers(resp: &mut Resp) {
    for (name, value) in [
        ("x-content-type-options", "nosniff"),
        // SAMEORIGIN : les iframes player.html restent intégrables.
        ("x-frame-options", "SAMEORIGIN"),
        ("x-xss-protection", "1; mode=block"),
        (
            "strict-transport-security",
            "max-age=63072000; includeSubDomains; preload",
        ),
        ("referrer-policy", "strict-origin-when-cross-origin"),
        // Report-Only : Flutter Web (CanvasKit/wasm) et google_fonts peuvent
        // casser sous une CSP appliquée.
        (
            "content-security-policy-report-only",
            "default-src 'self'; script-src 'self' 'wasm-unsafe-eval' 'unsafe-eval'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com; img-src 'self' data: blob: https:; media-src 'self' blob:; connect-src 'self' https://fonts.gstatic.com",
        ),
    ] {
        http::set_header(resp, name, value);
    }
}

/// Chemins classiques des scanners de vulnérabilités.
const HONEYPOT_PATHS: [&str; 9] = [
    "/admin/phpmyadmin",
    "/phpmyadmin",
    "/wp-admin",
    "/wp-login.php",
    "/.env",
    "/config.php",
    "/api/.env",
    "/console",
    "/actuator/health",
];

async fn security_chain(state: &SharedState, req: Req) -> Resp {
    // Honeypot : chemin exact ou préfixe de segment (pas une sous-chaîne
    // quelconque, qui bloquait des URL proxifiées légitimes).
    let path = format!("/{}", req.path);
    for trap in HONEYPOT_PATHS {
        if path == trap || path.starts_with(&format!("{trap}/")) {
            println!(
                "SECURITY ALERT: Honeypot triggered by {} on path: {path}",
                client_ip(&req, &state.trusted_proxies)
            );
            return http::text(403, "Access Denied");
        }
    }

    // Limite globale : 600 req/min/IP (une grille de chaînes déclenche une
    // requête de logo et une de guide par tuile, derrière une seule IP de
    // reverse proxy).
    // Exemption des requêtes LOCALES (captures FFmpeg du planificateur) :
    // jugée sur la socket, jamais sur X-Forwarded-For qu'un client peut
    // forger à « 127.0.0.1 ».
    let ip = client_ip(&req, &state.trusted_proxies);
    let local = socket_ip(&req).is_some_and(|ip| ip.is_loopback())
        && !req.headers.contains_key("x-forwarded-for");
    if ip != "unknown" && !local && !state.rate_limit.allow(&ip) {
        println!("SECURITY WARN: Rate limit exceeded for {ip}");
        return http::text(429, "Too Many Requests");
    }

    cors(state, req).await
}

/// CORS : l'app est servie en même origine ; les en-têtes ne servent qu'au
/// développement (localhost) ou à ALLOWED_ORIGIN. L'origine n'est renvoyée
/// que si elle est autorisée — jamais de joker.
async fn cors(state: &SharedState, req: Req) -> Resp {
    let origin = req.header("origin").map(str::to_string);
    let allowed = origin.as_deref().is_some_and(|o| {
        if state
            .allowed_origin
            .as_deref()
            .is_some_and(|a| !a.is_empty() && a == o)
        {
            return true;
        }
        // Développement seulement (CORS_ALLOW_LOCALHOST=1) : en production,
        // toute page servie par un autre port de la machine du visiteur
        // aurait sinon pu appeler l'API avec son cookie.
        state.cors_allow_localhost
            && url::Url::parse(o)
                .ok()
                .and_then(|u| u.host_str().map(str::to_string))
                .is_some_and(|h| h == "localhost" || h == "127.0.0.1")
    });
    let headers: Vec<(&str, String)> = match (&origin, allowed) {
        (Some(o), true) => vec![
            ("access-control-allow-origin", o.clone()),
            (
                "access-control-allow-methods",
                "GET, POST, PUT, DELETE, OPTIONS".into(),
            ),
            (
                "access-control-allow-headers",
                "Origin, Content-Type, Accept, Authorization, Range, X-Playlist-Id".into(),
            ),
            (
                "access-control-expose-headers",
                "Content-Length, Content-Range".into(),
            ),
            ("access-control-allow-credentials", "true".into()),
            ("vary", "Origin".into()),
        ],
        _ => Vec::new(),
    };

    let mut resp = if req.method == Method::OPTIONS {
        http::text(200, "")
    } else {
        cascade(state, req).await
    };
    for (name, value) in headers {
        http::set_header(&mut resp, name, &value);
    }
    resp
}

/// Cascade shelf : un 404/405 passe la main à l'étage suivant.
async fn cascade(state: &SharedState, req: Req) -> Resp {
    let resp = api_router(state, &req).await;
    if !is_miss(&resp) {
        return resp;
    }
    let resp = state.proxy.handle(state, &req).await;
    if !is_miss(&resp) {
        return resp;
    }
    let resp = protected_streaming(state, &req).await;
    if !is_miss(&resp) {
        return resp;
    }
    static_files::handle(state, &req).await
}

/// Middleware d'authentification : session valide exigée, utilisateur
/// attaché à la requête.
fn authenticate(state: &SharedState, req: &Req) -> Result<Req, Resp> {
    let Some(token) = extract_token(req) else {
        return Err(http::text(401, "Unauthorized"));
    };
    let Some(auth) = state.db.authenticate_token(&token) else {
        return Err(http::text(401, "Invalid or expired session"));
    };
    let mut authed = req.clone();
    authed.user = auth.user;
    authed.user_id = Some(auth.session.user_id);
    Ok(authed)
}

macro_rules! authed {
    ($state:expr, $req:expr) => {
        match authenticate($state, $req) {
            Ok(r) => r,
            Err(resp) => return resp,
        }
    };
}

async fn api_router(state: &SharedState, req: &Req) -> Resp {
    let path = req.path.as_str();

    // Sonde de santé : sans session (Docker, supervision).
    if path == "api/health" && req.is_get() {
        return health::handle(state).await;
    }
    if let Some(rest) = mounted(path, "api/auth") {
        // Protection brute force : 10 tentatives de login/min/IP, et 300 ms
        // de pénalité par échec.
        let is_login = req.method == Method::POST && path.ends_with("login");
        if is_login {
            let ip = client_ip(req, &state.trusted_proxies);
            if !state.login_rate_limit.allow(&ip) {
                println!("SECURITY WARN: Login rate limit exceeded for {ip}");
                return http::text(429, "Too many login attempts. Try again later.");
            }
        }
        let resp = account::auth(state, req, rest).await;
        if is_login && resp.status().as_u16() == 401 {
            tokio::time::sleep(Duration::from_millis(300)).await;
        }
        return resp;
    }
    // Passerelle Xtream : identifiants injectés côté serveur.
    if mounted(path, "api/xtream-api").is_some() {
        let req = authed!(state, req);
        return xtream_api::handle(state, &req).await;
    }
    if let Some(rest) = mounted(path, "api/playlists") {
        let req = authed!(state, req);
        return account::playlists(state, &req, rest);
    }
    if let Some(rest) = mounted(path, "api/users") {
        let req = authed!(state, req);
        return account::users(state, &req, rest).await;
    }
    if let Some(rest) = mounted(path, "api/settings") {
        let req = authed!(state, req);
        return account::settings(state, &req, rest);
    }
    // NB : /api/recordings/stream/* traverse ce routeur (404) et atteint le
    // streaming plus bas dans la cascade.
    if let Some(rest) = mounted(path, "api/recordings") {
        let req = authed!(state, req);
        return recordings::recordings(state, &req, rest).await;
    }
    // Logos (le cookie de session accompagne les requêtes d'image).
    if path == "api/logo" && req.is_get() {
        let req = authed!(state, req);
        return logo::handle(state, &req).await;
    }
    // Incidents de lecture remontés par le lecteur web.
    if path == "api/player-log" && req.method == Method::POST {
        let _ = authed!(state, req);
        return player_log::handle(req);
    }
    if let Some(rest) = mounted(path, "api/epg") {
        let req = authed!(state, req);
        return match (req.is_get(), http::segments(rest).as_slice()) {
            (true, [channel_id]) => {
                let playlist = state.get_playlist(&req);
                state.epg.handle(playlist, channel_id).await
            }
            _ => http::not_found(),
        };
    }
    if let Some(rest) = mounted(path, "api/auto-rules") {
        let req = authed!(state, req);
        return auto_rules::auto_rules(state, &req, rest).await;
    }
    if let Some(rest) = mounted(path, "api/season-passes") {
        let req = authed!(state, req);
        return recordings::season_passes(state, &req, rest);
    }
    if let Some(rest) = mounted(path, "api/admin") {
        let req = authed!(state, req);
        return admin::admin(state, &req, rest).await;
    }
    http::not_found()
}

/// Streaming : le cookie de session HttpOnly est accepté (hls.js ne peut pas
/// envoyer d'en-tête Authorization) ; les requêtes FFmpeg locales du
/// planificateur (`http://127.0.0.1:<port>/api/live/<id>.ts`, sans cookie)
/// s'authentifient par le jeton interne du processus (`util::internal_token`).
async fn protected_streaming(state: &SharedState, req: &Req) -> Resp {
    let path = req.path.as_str();
    let is_streaming = path.starts_with("api/live")
        || path.starts_with("api/vod")
        || path.starts_with("api/recordings/stream");
    if !is_streaming {
        return http::not_found();
    }
    // Requête du serveur à lui-même : bouclage ET jeton interne du processus.
    let internal = socket_ip(req).is_some_and(|ip| ip.is_loopback())
        && req.header(crate::util::INTERNAL_TOKEN_HEADER) == Some(crate::util::internal_token());
    // Utilisateur de la session ATTACHÉ à la requête : get_playlist ne lui
    // laisse choisir que ses playlists (sans lui, tout `?playlist=<id>` était
    // accepté, et à défaut on servait la playlist du premier compte).
    let authed;
    let req = match state.with_session_user(req) {
        Some(r) => {
            authed = r;
            &authed
        }
        None if internal => req,
        None => return http::text(401, "Unauthorized"),
    };
    let streaming = state.streaming.clone();
    if let Some(rest) = mounted(path, "api/live") {
        return streaming.live(state, req, rest).await;
    }
    if let Some(rest) = mounted(path, "api/vod") {
        return streaming.vod(state, req, rest).await;
    }
    if let Some(rest) = mounted(path, "api/recordings/stream") {
        return streaming.recording(state, req, rest).await;
    }
    http::not_found()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::epg::{EpgApi, default_panel_xmltv};
    use crate::api::proxy::ProxyHandler;
    use crate::api::streaming::Streaming;
    use crate::db::AppDatabase;
    use crate::services::cleanup::CleanupService;
    use crate::services::ffmpeg_sessions::FfmpegSessionManager;
    use crate::services::logo_catalog::LogoCatalog;
    use crate::services::nba_autorec::NbaAutoRecorder;
    use crate::services::recording_scheduler::RecordingScheduler;
    use crate::state::AppState;
    use axum::http::{HeaderMap, HeaderName, HeaderValue};
    use serde_json::{Value, json};

    /// Serveur complet sur une base temporaire, sans aucun service démarré.
    fn test_state() -> SharedState {
        let dir = std::env::temp_dir().join(format!("xf-srv-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = Arc::new(AppDatabase::open(dir.join("test.db").to_str().unwrap()).unwrap());
        let http = reqwest::Client::new();
        let sessions = Arc::new(FfmpegSessionManager::new(dir.join("streams")));
        let epg = EpgApi::new(None, http.clone(), default_panel_xmltv(http.clone()));
        Arc::new(AppState {
            db: db.clone(),
            web_path: dir.to_string_lossy().into_owned(),
            versioned: HashMap::new(),
            fingerprints: HashMap::new(),
            http: http.clone(),
            http_manual: http.clone(),
            http_guarded: http.clone(),
            scheduler: Arc::new(RecordingScheduler::new(db.clone(), http.clone())),
            nba: Arc::new(NbaAutoRecorder::new(db.clone(), http.clone(), epg.clone())),
            streaming: Arc::new(Streaming::new(sessions, http.clone())),
            proxy: ProxyHandler::new(),
            epg,
            logo_catalog: Arc::new(LogoCatalog::new(http)),
            cleanup: Arc::new(CleanupService::new()),
            rate_limit: RateLimiter::new(600),
            login_rate_limit: RateLimiter::new(10),
            allowed_origin: None,
            cors_allow_localhost: false,
            trusted_proxies: Vec::new(),
        })
    }

    /// Compte + session ; rend (identifiant, jeton).
    fn account(state: &SharedState, name: &str, admin: bool) -> (String, String) {
        // Hachage bcrypt réel évité : seul le changement de mot de passe le calcule.
        let user = state.db.create_user(name, "x", admin).unwrap();
        let session = state.db.create_session(&user.id).unwrap();
        (user.id, session.token)
    }

    async fn call(
        state: &SharedState,
        method: &str,
        path: &str,
        headers: &[(&str, &str)],
        body: Value,
        remote: &str,
    ) -> (u16, HeaderMap, String) {
        let mut map = HeaderMap::new();
        for (k, v) in headers {
            map.insert(
                HeaderName::from_bytes(k.as_bytes()).unwrap(),
                HeaderValue::from_str(v).unwrap(),
            );
        }
        let (path, query) = path.split_once('?').unwrap_or((path, ""));
        let req = Req {
            method: Method::from_bytes(method.as_bytes()).unwrap(),
            path: path.trim_start_matches('/').to_string(),
            query: query.to_string(),
            headers: map,
            body: if body.is_null() {
                Default::default()
            } else {
                body.to_string().into()
            },
            remote: Some(remote.parse().unwrap()),
            user: None,
            user_id: None,
        };
        let resp = handle(state, req).await;
        let status = resp.status().as_u16();
        let headers = resp.headers().clone();
        let bytes = axum::body::to_bytes(resp.into_body(), usize::MAX)
            .await
            .unwrap();
        (
            status,
            headers,
            String::from_utf8_lossy(&bytes).into_owned(),
        )
    }

    const CLIENT: &str = "203.0.113.7:4000";

    fn bearer(token: &str) -> String {
        format!("Bearer {token}")
    }

    #[tokio::test]
    async fn routes_protegees_sans_session() {
        let state = test_state();
        for path in [
            "/api/playlists",
            "/api/users",
            "/api/settings",
            "/api/recordings",
            "/api/xtream-api?action=get_live_streams",
            "/api/xtream/http://example.com/a.png",
            "/api/live/12.ts",
            "/api/vod/12/playlist.m3u8",
        ] {
            let (status, _, _) = call(&state, "GET", path, &[], Value::Null, CLIENT).await;
            assert!(status == 401 || status == 403, "{path} → {status}");
        }
    }

    #[tokio::test]
    async fn boucle_locale_sans_jeton_interne_refusee() {
        let state = test_state();
        let path = "/api/live/pas-un-id!.ts";
        let (status, _, _) = call(&state, "GET", path, &[], Value::Null, "127.0.0.1:5000").await;
        assert_eq!(status, 401, "le bouclage seul ne suffit plus");
        let token = crate::util::internal_token();
        let headers = [(crate::util::INTERNAL_TOKEN_HEADER, token)];
        let (status, _, _) =
            call(&state, "GET", path, &headers, Value::Null, "127.0.0.1:5000").await;
        assert_eq!(status, 400, "authentifiée : seul l'identifiant est refusé");
        // Le jeton ne vaut rien hors de la machine.
        let (status, _, _) = call(&state, "GET", path, &headers, Value::Null, CLIENT).await;
        assert_eq!(status, 401);
    }

    #[tokio::test]
    async fn adresse_de_playlist_controlee() {
        let state = test_state();
        let (_, token) = account(&state, "alice", false);
        let auth = bearer(&token);
        let headers = [("authorization", auth.as_str())];
        for bad in [
            "http://127.0.0.2:8089",
            "http://169.254.169.254/latest/meta-data#",
            "http://panel.tld/x#",
            "file:///app/data/xtremflow.db",
            "concat:/etc/passwd",
        ] {
            let body = json!({"name": "x", "serverUrl": bad, "username": "u", "password": "p"});
            let (status, _, _) =
                call(&state, "POST", "/api/playlists", &headers, body, CLIENT).await;
            assert_eq!(status, 400, "{bad}");
        }
        let body = json!({"name": "x", "serverUrl": "http://panel.example.com:8080", "username": "u", "password": "p"});
        let (status, _, text) =
            call(&state, "POST", "/api/playlists", &headers, body, CLIENT).await;
        assert_eq!(status, 200, "{text}");
        // La modification passe par le même contrôle.
        let id = serde_json::from_str::<Value>(&text).unwrap()["playlist"]["id"]
            .as_str()
            .unwrap()
            .to_string();
        let body = json!({"dns": "http://10.0.0.1"});
        let (status, _, _) = call(
            &state,
            "PUT",
            &format!("/api/playlists/{id}"),
            &headers,
            body,
            CLIENT,
        )
        .await;
        assert_eq!(status, 400);
    }

    #[tokio::test]
    async fn playlist_d_un_autre_compte_refusee() {
        let state = test_state();
        let (alice, _) = account(&state, "alice", false);
        let (bob, _) = account(&state, "bob", false);
        let theirs = state
            .db
            .create_playlist(&alice, "A", "http://a.example.com", "u", "p", None)
            .unwrap();
        let mine = state
            .db
            .create_playlist(&bob, "B", "http://b.example.com", "u", "p", None)
            .unwrap();
        let mut req = Req {
            method: Method::GET,
            path: String::new(),
            query: format!("playlist={}", theirs.id),
            headers: HeaderMap::new(),
            body: Default::default(),
            remote: None,
            user: state.db.find_user_by_id(&bob),
            user_id: Some(bob.clone()),
        };
        assert_eq!(state.get_playlist(&req).unwrap().id, mine.id);
        req.user = state.db.find_user_by_id(&alice);
        assert_eq!(state.get_playlist(&req).unwrap().id, theirs.id);
    }

    #[tokio::test]
    async fn changement_de_mot_de_passe_ferme_les_sessions() {
        let state = test_state();
        let (_, admin_token) = account(&state, "root", true);
        let (bob, bob_token) = account(&state, "bob", false);
        let auth = bearer(&admin_token);
        let (status, _, _) = call(
            &state,
            "PUT",
            &format!("/api/users/{bob}/password"),
            &[("authorization", auth.as_str())],
            json!({"password": "nouveau-mot-de-passe"}),
            CLIENT,
        )
        .await;
        assert_eq!(status, 200);
        assert!(state.db.find_session_by_token(&bob_token).is_none());
        assert!(state.db.find_session_by_token(&admin_token).is_some());
        assert!(
            state
                .db
                .verify_credentials("bob", "nouveau-mot-de-passe")
                .is_some()
        );
    }

    #[tokio::test]
    async fn dernier_admin_conserve() {
        let state = test_state();
        let (root, token) = account(&state, "root", true);
        let auth = bearer(&token);
        let headers = [("authorization", auth.as_str())];
        let path = format!("/api/users/{root}");
        let (status, _, _) = call(
            &state,
            "PUT",
            &path,
            &headers,
            json!({"isAdmin": false}),
            CLIENT,
        )
        .await;
        assert_eq!(status, 400);
        assert!(state.db.find_user_by_id(&root).unwrap().is_admin);
        // Avec un second admin, le retrait redevient possible.
        account(&state, "second", true);
        let (status, _, _) = call(
            &state,
            "PUT",
            &path,
            &headers,
            json!({"isAdmin": false}),
            CLIENT,
        )
        .await;
        assert_eq!(status, 200);
        // Compte inconnu : une erreur, plus « success ».
        let (status, _, _) = call(
            &state,
            "PUT",
            "/api/users/inconnu",
            &[(
                "authorization",
                bearer(&account(&state, "third", true).1).as_str(),
            )],
            json!({"isAdmin": true}),
            CLIENT,
        )
        .await;
        assert_eq!(status, 400);
    }

    #[tokio::test]
    async fn proxy_en_lecture_seule() {
        let state = test_state();
        let (_, token) = account(&state, "alice", false);
        let auth = bearer(&token);
        let (status, _, _) = call(
            &state,
            "POST",
            "/api/xtream/http://example.com/logos/a.png",
            &[("authorization", auth.as_str())],
            json!({"a": 1}),
            CLIENT,
        )
        .await;
        assert_eq!(status, 403);
    }

    #[tokio::test]
    async fn cors_localhost_reserve_au_developpement() {
        let state = test_state();
        let headers = [("origin", "http://localhost:5173")];
        let (_, resp, _) = call(&state, "GET", "/api/auth/me", &headers, Value::Null, CLIENT).await;
        assert!(resp.get("access-control-allow-origin").is_none());
    }

    #[tokio::test]
    async fn corps_trop_gros_refuse() {
        // La limite s'applique à la lecture du corps, avant toute route.
        let body = axum::body::Body::from(vec![b'a'; MAX_BODY + 1]);
        assert!(axum::body::to_bytes(body, MAX_BODY).await.is_err());
    }

    #[test]
    fn segments_et_logos_reussis_ne_sont_pas_journalises() {
        let get = Method::GET;
        assert!(is_routine_asset(&get, "api/logo"));
        assert!(is_routine_asset(&get, "api/live/12/high/seg_004.ts"));
        assert!(is_routine_asset(&get, "api/vod/9/source/segment_001.ts"));
        assert!(is_routine_asset(
            &get,
            "api/recordings/stream/abc/t0/seg_1.ts"
        ));
        // Flux continus, playlists et le reste : journalisés.
        assert!(!is_routine_asset(&get, "api/live/12.ts"));
        assert!(!is_routine_asset(&get, "api/live/12/turbo.ts"));
        assert!(!is_routine_asset(&get, "api/live/12/high/playlist.m3u8"));
        assert!(!is_routine_asset(&get, "api/auth/login"));
        assert!(!is_routine_asset(&Method::POST, "api/logo"));
    }
}

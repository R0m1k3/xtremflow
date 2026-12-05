//! Serveur XtremFlow : API REST, proxy Xtream, streaming FFmpeg,
//! enregistrements TV et fichiers de la build web Flutter.

#![allow(clippy::result_large_err)]

mod api;
mod compression;
mod dart_time;
mod db;
mod http;
mod models;
mod server;
mod services;
mod state;
mod util;

use crate::api::epg::{EpgApi, default_panel_xmltv};
use crate::api::proxy::ProxyHandler;
use crate::api::streaming::Streaming;
use crate::db::AppDatabase;
use crate::server::RateLimiter;
use crate::services::cleanup::CleanupService;
use crate::services::ffmpeg_sessions::FfmpegSessionManager;
use crate::services::logo_catalog::LogoCatalog;
use crate::services::nba_autorec::NbaAutoRecorder;
use crate::services::recording_scheduler::RecordingScheduler;
use crate::services::xmltv::{XmltvConfig, XmltvEpgService};
use crate::state::AppState;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

const DEFAULT_XMLTV: &str = "https://epgshare01.online/epgshare01/epg_ripper_FR1.xml.gz,https://epgshare01.online/epgshare01/epg_ripper_CH1.xml.gz,https://epgshare01.online/epgshare01/epg_ripper_BE2.xml.gz";

struct Args {
    port: u16,
    path: String,
    /// `--healthcheck` : interroge `/api/health` d'un serveur déjà lancé.
    healthcheck: bool,
}

/// `--port 8089` / `-p 8089` / `--port=8089`, `--path /app/web`.
fn parse_args() -> Args {
    let mut args = Args {
        port: 8089,
        path: "/app/web".to_string(),
        healthcheck: false,
    };
    let raw: Vec<String> = std::env::args().skip(1).collect();
    let mut i = 0;
    while i < raw.len() {
        let (key, inline) = match raw[i].split_once('=') {
            Some((k, v)) => (k.to_string(), Some(v.to_string())),
            None => (raw[i].clone(), None),
        };
        let mut value = || {
            inline.clone().or_else(|| {
                i += 1;
                raw.get(i).cloned()
            })
        };
        match key.as_str() {
            "--port" | "-p" => {
                if let Some(v) = value() {
                    args.port = v.parse().expect("--port doit être un entier");
                }
            }
            "--path" => {
                if let Some(v) = value() {
                    args.path = v;
                }
            }
            "--healthcheck" => args.healthcheck = true,
            _ => {}
        }
        i += 1;
    }
    args
}

/// Client HTTP sortant. Tous passent par le résolveur anti-SSRF : l'adresse
/// d'un panneau, d'un flux ou d'un logo vient toujours d'un utilisateur, et
/// un nom d'hôte peut désigner le réseau local ou changer de cible entre
/// deux requêtes (`util::ssrf`).
fn http_client(redirects: reqwest::redirect::Policy) -> reqwest::Client {
    reqwest::Client::builder()
        .redirect(redirects)
        .user_agent("VLC/3.0.18 LibVLC/3.0.18")
        .connect_timeout(Duration::from_secs(30))
        .dns_resolver(Arc::new(crate::util::ssrf::GuardedResolver::from_env()))
        .build()
        .expect("client HTTP")
}

/// Sonde de santé de Docker (`--healthcheck [--port N]`) : GET
/// `/api/health` sur 127.0.0.1, code de sortie 0 si la réponse est 200.
/// POURQUOI : l'image n'a pas à compter sur curl ou wget, et le port suit
/// celui du serveur au lieu d'être écrit dans le Dockerfile.
fn healthcheck(port: u16) -> bool {
    use std::io::{Read, Write};
    let timeout = Duration::from_secs(3);
    let addr = SocketAddr::from(([127, 0, 0, 1], port));
    let Ok(mut stream) = std::net::TcpStream::connect_timeout(&addr, timeout) else {
        return false;
    };
    let _ = stream.set_read_timeout(Some(timeout));
    let _ = stream.set_write_timeout(Some(timeout));
    let request = format!("GET /api/health HTTP/1.0\r\nHost: 127.0.0.1:{port}\r\n\r\n");
    if stream.write_all(request.as_bytes()).is_err() {
        return false;
    }
    let mut head = [0u8; 32];
    let mut got = 0;
    while got < head.len() {
        match stream.read(&mut head[got..]) {
            Ok(0) | Err(_) => break,
            Ok(n) => got += n,
        }
    }
    String::from_utf8_lossy(&head[..got]).starts_with("HTTP/1.1 200")
        || String::from_utf8_lossy(&head[..got]).starts_with("HTTP/1.0 200")
}

#[tokio::main]
async fn main() {
    let args = parse_args();
    if args.healthcheck {
        std::process::exit(if healthcheck(args.port) { 0 } else { 1 });
    }
    util::set_local_port(args.port);
    let web_path = args.path.clone();

    let db_path =
        std::env::var("XTREMFLOW_DB_PATH").unwrap_or_else(|_| "/app/data/xtremflow.db".into());
    let db = Arc::new(AppDatabase::open(&db_path).expect("ouverture de la base"));
    db.seed_admin().expect("création du compte admin");

    // `http` suit les redirections, chacune revérifiée ; les deux autres les
    // laissent à l'appelant, qui les revalide à la main.
    let http = http_client(crate::util::ssrf::guarded_redirects());
    let http_manual = http_client(reqwest::redirect::Policy::none());
    let http_guarded = http_manual.clone();

    // Planificateur d'enregistrements (les season passes résolvent la
    // playlist de leur propriétaire à chaque scan).
    let scheduler = Arc::new(RecordingScheduler::new(db.clone(), http.clone()));
    scheduler.start();

    // Sessions FFmpeg de streaming.
    let sessions = Arc::new(FfmpegSessionManager::new(
        std::env::temp_dir().join("xtremflow_streams"),
    ));
    sessions.init();
    let streaming = Arc::new(Streaming::new(sessions.clone(), http.clone()));

    // Source XMLTV de repli. EPG_XMLTV_URLS vide = aucun appel sortant : le
    // guide se limite alors au panneau de l'abonné.
    let xmltv_urls: Vec<String> = std::env::var("EPG_XMLTV_URLS")
        .unwrap_or_else(|_| DEFAULT_XMLTV.to_string())
        .split(',')
        .map(|u| u.trim().to_string())
        .filter(|u| !u.is_empty())
        .collect();
    if xmltv_urls.is_empty() {
        println!("[EPG] Repli XMLTV désactivé (EPG_XMLTV_URLS vide)");
    } else {
        println!("[EPG] Repli XMLTV : {} source(s)", xmltv_urls.len());
    }
    let xmltv = (!xmltv_urls.is_empty()).then(|| {
        Arc::new(XmltvEpgService::new(
            XmltvConfig::new(xmltv_urls),
            http.clone(),
        ))
    });
    let epg = EpgApi::new(xmltv, http.clone(), default_panel_xmltv(http.clone()));

    // Enregistrement automatique des matchs NBA en direct sur beIN Sports FR.
    let nba = Arc::new(NbaAutoRecorder::new(db.clone(), http.clone(), epg.clone()));
    nba.start();

    // Purge des temporaires. Jamais le dossier temporaire système en
    // récursif : il contient les sessions HLS.
    let cleanup = Arc::new(CleanupService::new());
    cleanup.add_target("/app/data/logs");
    cleanup.add_target("/app/data/tmp");
    cleanup.start();

    // Libs de lecture servies depuis l'image : si elles manquent, le lecteur
    // échoue côté navigateur sans que rien ne l'ait signalé. On le dit ici.
    for lib in ["hls.min.js", "mpegts.min.js"] {
        if !std::path::Path::new(&web_path)
            .join("vendor")
            .join(lib)
            .exists()
        {
            println!(
                "[Server] ATTENTION: web/vendor/{lib} absent de {web_path} — la lecture échouera dans le navigateur."
            );
        }
    }

    let versioned = util::asset_versioning::build_versioned_entry_points(&web_path);
    let fingerprints = util::asset_versioning::build_asset_fingerprints(&web_path, &versioned);
    let mut keys: Vec<&String> = versioned.keys().collect();
    keys.sort();
    println!(
        "[Server] Assets versionnés : {}",
        keys.iter()
            .map(|k| k.as_str())
            .collect::<Vec<_>>()
            .join(", ")
    );

    let state = Arc::new(AppState {
        db: db.clone(),
        web_path: web_path.clone(),
        versioned,
        fingerprints,
        http: http.clone(),
        http_manual,
        http_guarded,
        scheduler: scheduler.clone(),
        nba,
        streaming,
        proxy: ProxyHandler::new(),
        epg,
        logo_catalog: Arc::new(LogoCatalog::new(http.clone())),
        cleanup,
        rate_limit: RateLimiter::new(600),
        login_rate_limit: RateLimiter::new(10),
        allowed_origin: std::env::var("ALLOWED_ORIGIN")
            .ok()
            .filter(|o| !o.is_empty()),
        cors_allow_localhost: std::env::var("CORS_ALLOW_LOCALHOST").is_ok_and(|v| v == "1"),
        trusted_proxies: std::env::var("TRUSTED_PROXIES")
            .unwrap_or_default()
            .split(',')
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .collect(),
    });

    // Sessions expirées purgées toutes les heures.
    let db_clean = db.clone();
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(Duration::from_secs(3600));
        interval.tick().await;
        loop {
            interval.tick().await;
            db_clean.clean_expired_sessions();
            println!("Cleaned expired sessions");
        }
    });

    // Arrêt gracieux unique (docker stop / Ctrl+C) : clôturer d'abord les
    // enregistrements (kill FFmpeg, fusion des parties, statut en base),
    // puis les sessions de streaming, puis sortir.
    tokio::spawn(shutdown_on_signal(scheduler, sessions));

    let app = axum::Router::new()
        .fallback(server::entry)
        .with_state(state)
        .layer(compression::layer());
    let addr = SocketAddr::from(([0, 0, 0, 0], args.port));
    let listener = tokio::net::TcpListener::bind(addr)
        .await
        .unwrap_or_else(|e| panic!("écoute sur {addr} impossible : {e}"));

    println!("Server started on port {}", args.port);
    println!("Serving static files from: {web_path}");
    println!("REST API available at: /api/auth/* and /api/playlists/*");
    println!("Xtream proxy available at: /api/xtream/* (SSRF Protected)");

    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await
    .expect("serveur HTTP");
}

/// Plafond de l'arrêt : sous le `stop_grace_period` de 30 s des fichiers
/// compose, après quoi Docker enverrait SIGKILL au serveur lui-même.
const SHUTDOWN_CEILING: Duration = Duration::from_secs(20);

async fn shutdown_on_signal(
    scheduler: Arc<RecordingScheduler>,
    sessions: Arc<FfmpegSessionManager>,
) {
    let signal = wait_for_signal().await;
    println!("[Server] {signal} reçu, arrêt en cours…");
    util::process::begin_shutdown();
    let stopped = tokio::time::timeout(SHUTDOWN_CEILING, async {
        scheduler.shutdown().await;
        sessions.kill_all();
        // Tous les FFmpeg suivis, y compris les flux directs « turbo » et les
        // captures : SIGTERM, puis attente de leur mort réelle (SIGKILL après
        // 5 s). Sortir avant laissait des FFmpeg orphelins tenir la connexion
        // du fournisseur au redémarrage suivant.
        let left = util::process::terminate_all_and_wait(SHUTDOWN_CEILING).await;
        if left > 0 {
            println!("[Server] {left} processus FFmpeg encore vivants à la sortie");
        }
    })
    .await;
    if stopped.is_err() {
        println!(
            "[Server] Arrêt interrompu après {} s",
            SHUTDOWN_CEILING.as_secs()
        );
    }
    std::process::exit(0);
}

#[cfg(unix)]
async fn wait_for_signal() -> &'static str {
    use tokio::signal::unix::{SignalKind, signal};
    let mut term = signal(SignalKind::terminate()).expect("SIGTERM");
    let mut int = signal(SignalKind::interrupt()).expect("SIGINT");
    tokio::select! {
        _ = term.recv() => "SIGTERM",
        _ = int.recv() => "SIGINT",
    }
}

#[cfg(not(unix))]
async fn wait_for_signal() -> &'static str {
    let _ = tokio::signal::ctrl_c().await;
    "SIGINT"
}

//! État partagé du serveur.

use crate::api::epg::EpgApi;
use crate::api::proxy::ProxyHandler;
use crate::api::streaming::Streaming;
use crate::db::AppDatabase;
use crate::http::Req;
use crate::models::PlaylistConfig;
use crate::server::RateLimiter;
use crate::services::cleanup::CleanupService;
use crate::services::logo_catalog::LogoCatalog;
use crate::services::nba_autorec::NbaAutoRecorder;
use crate::services::recording_scheduler::RecordingScheduler;
use std::collections::HashMap;
use std::sync::Arc;

pub struct AppState {
    pub db: Arc<AppDatabase>,
    pub web_path: String,
    /// Points d'entrée réécrits avec `?v=<empreinte>` (asset_versioning).
    pub versioned: HashMap<String, String>,
    /// Empreinte attendue dans `?v=` par asset (cache immuable si elle colle).
    pub fingerprints: HashMap<String, String>,
    /// Client HTTP qui suit les redirections.
    pub http: reqwest::Client,
    /// Client HTTP sans suivi des redirections (revalidées à la main).
    pub http_manual: reqwest::Client,
    /// Comme `http_manual`, mais son résolveur DNS refuse les adresses
    /// privées/réservées (`util::ssrf`) : pour les URL fournies par un client.
    pub http_guarded: reqwest::Client,
    pub scheduler: Arc<RecordingScheduler>,
    pub nba: Arc<NbaAutoRecorder>,
    pub streaming: Arc<Streaming>,
    pub proxy: ProxyHandler,
    pub epg: EpgApi,
    pub logo_catalog: Arc<LogoCatalog>,
    pub cleanup: Arc<CleanupService>,
    pub rate_limit: RateLimiter,
    pub login_rate_limit: RateLimiter,
    pub allowed_origin: Option<String>,
    /// CORS_ALLOW_LOCALHOST=1 : origines `localhost` admises (développement).
    pub cors_allow_localhost: bool,
    pub trusted_proxies: Vec<String>,
}

impl AppState {
    /// Requête avec l'utilisateur de sa session attaché, ou `None` sans
    /// session valide. Les routes de streaming et le proxy, authentifiés à
    /// part, en ont besoin pour que [`Self::get_playlist`] applique les droits
    /// du compte au lieu d'accepter n'importe quel identifiant de playlist.
    pub fn with_session_user(&self, req: &Req) -> Option<Req> {
        let token = crate::http::extract_token(req)?;
        let auth = self.db.authenticate_token(&token)?;
        let mut authed = req.clone();
        authed.user = auth.user;
        authed.user_id = Some(auth.session.user_id);
        Some(authed)
    }

    /// IPTV de rattachement des listes (enregistrements, season passes,
    /// règles automatiques).
    ///
    /// Résolue exactement comme à l'écriture, via [`Self::get_playlist`] :
    /// le choix explicite du client s'il est recevable, sinon la playlist la
    /// plus récente. Les deux côtés doivent répondre la même chose, sinon une
    /// ligne écrite sous la playlist de repli reste visible sous toutes les
    /// autres — c'est ce que faisait la lecture quand l'en-tête manquait, en
    /// ne filtrant alors rien du tout.
    ///
    /// `None` signifie « ce compte n'a aucune playlist », pas « ne filtre
    /// pas ».
    pub fn scoped_playlist_id(&self, req: &Req) -> Option<String> {
        self.get_playlist(req)
            .map(|p| p.id)
            .filter(|id| !id.is_empty())
    }

    /// Playlist Xtream de la requête.
    ///
    /// La playlist choisie par le client (paramètre `?playlist=` de l'URL,
    /// prioritaire, sinon en-tête `x-playlist-id` = sélection globale) fait
    /// foi : sans elle, toutes les fonctions
    /// (direct, guide, enregistrements) tombaient sur la playlist la plus
    /// récente, même quand une autre IPTV était sélectionnée. Un utilisateur
    /// authentifié n'accède qu'à ses playlists (admin : toutes) — le proxy
    /// et les routes de streaming attachent donc l'utilisateur de la session
    /// ([`Self::with_session_user`]). Sans utilisateur (seulement la capture
    /// FFmpeg locale du planificateur, en loopback), l'identifiant — un UUID
    /// — suffit.
    ///
    /// À défaut : la playlist la plus récente de l'utilisateur, sinon celle
    /// du premier utilisateur de la base.
    pub fn get_playlist(&self, req: &Req) -> Option<PlaylistConfig> {
        let requested = req
            .query_param("playlist")
            .filter(|p| !p.trim().is_empty())
            .or_else(|| req.header("x-playlist-id").map(str::to_string))
            .filter(|id| !id.trim().is_empty());
        if let Some(id) = requested
            && let Some(p) = self.db.get_playlist_by_id(id.trim())
        {
            let allowed = match &req.user {
                Some(u) => u.is_admin || p.user_id == u.id,
                None => true,
            };
            if allowed {
                return Some(p.into());
            }
            println!("[getPlaylist] Playlist demandée refusée pour cet utilisateur");
        }
        let playlist = match &req.user {
            Some(user) => self.db.get_playlists(&user.id).into_iter().next(),
            None => {
                let users = self.db.get_all_users();
                users
                    .first()
                    .and_then(|u| self.db.get_playlists(&u.id).into_iter().next())
            }
        };
        match playlist {
            Some(p) => Some(p.into()),
            None => {
                println!("[getPlaylist] WARNING: No playlist found, returning null");
                None
            }
        }
    }
}

pub type SharedState = Arc<AppState>;

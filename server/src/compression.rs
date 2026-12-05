//! Compression gzip des réponses textuelles.
//!
//! POURQUOI `tower-http` plutôt que flate2 à la main : la compression se fait
//! en FLUX, bloc par bloc, sur le corps de la réponse. Un catalogue de
//! ~77 Mo relayé depuis le panneau n'est jamais tenu deux fois en mémoire, et
//! le routeur n'a qu'une couche à porter (la cascade maison reste intacte).
//! Niveau « rapide » : le JSON se réduit déjà d'un facteur 6 à 8, et le
//! niveau par défaut coûterait plusieurs secondes de processeur sur un gros
//! catalogue.

use crate::http::Resp;
use axum::http::{StatusCode, header};
use tower_http::compression::predicate::{Predicate, SizeAbove};
use tower_http::compression::{CompressionLayer, CompressionLevel};

/// Marqueur posé sur une réponse qu'il ne faut jamais compresser (flux
/// vidéo, segments, playlists HLS), quel que soit son type.
#[derive(Clone, Copy)]
pub struct NoCompress;

/// Chemins de flux : l'octet y est déjà compressé (vidéo) ou la latence prime
/// (HLS, direct) ; compresser casserait aussi les Range et le débit continu.
pub fn is_stream_path(path: &str) -> bool {
    path.starts_with("api/live/")
        || path.starts_with("api/vod/")
        || path.starts_with("api/recordings/stream")
        || [
            ".ts", ".m3u8", ".m3u", ".m4s", ".aac", ".mp4", ".mkv", ".mp3",
        ]
        .iter()
        .any(|ext| path.ends_with(ext))
}

/// Types de contenu textuels qui valent la peine d'être compressés.
fn is_compressible(content_type: &str) -> bool {
    let mime = content_type
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    matches!(
        mime.as_str(),
        "application/json"
            | "application/manifest+json"
            | "application/javascript"
            | "application/xml"
            | "application/wasm"
            | "image/svg+xml"
            | "text/html"
            | "text/css"
            | "text/javascript"
            | "text/xml"
    )
}

#[derive(Clone, Copy)]
struct Compressible;

impl Predicate for Compressible {
    fn should_compress<B>(&self, response: &axum::http::Response<B>) -> bool
    where
        B: axum::body::HttpBody,
    {
        // 200 seulement : jamais un 206 (Range) ni une redirection.
        response.status() == StatusCode::OK
            && response.extensions().get::<NoCompress>().is_none()
            && !response.headers().contains_key(header::CONTENT_RANGE)
            && response
                .headers()
                .get(header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .is_some_and(is_compressible)
    }
}

/// Couche de compression gzip (réponses de plus de 1 Ko seulement).
pub fn layer() -> CompressionLayer<impl Predicate> {
    CompressionLayer::new()
        .quality(CompressionLevel::Fastest)
        .no_br()
        .no_deflate()
        .no_zstd()
        .compress_when(SizeAbove::new(1024).and(Compressible))
}

/// Marque la réponse comme à ne pas compresser si le chemin est un flux.
pub fn mark_streams(path: &str, resp: &mut Resp) {
    if is_stream_path(path) {
        resp.extensions_mut().insert(NoCompress);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flux_reconnus() {
        for p in [
            "api/live/1.ts",
            "api/live/1/turbo.ts",
            "api/vod/3.mkv",
            "api/recordings/stream/abc",
            "api/xtream/http://h/live/u/p/1.m3u8",
            "api/live/1/high/seg_001.ts",
        ] {
            assert!(is_stream_path(p), "{p}");
        }
        for p in ["api/playlists", "main.dart.js", "api/xtream-api", "api/epg"] {
            assert!(!is_stream_path(p), "{p}");
        }
    }

    #[test]
    fn types_compressibles() {
        assert!(is_compressible("application/json"));
        assert!(is_compressible("text/javascript; charset=utf-8"));
        assert!(!is_compressible("video/mp2t"));
        assert!(!is_compressible("image/png"));
        assert!(!is_compressible("application/vnd.apple.mpegurl"));
        assert!(!is_compressible("text/event-stream"));
    }
}

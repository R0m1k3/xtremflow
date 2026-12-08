//! Logique de décision pure du planificateur d'enregistrements, isolée pour
//! être testable.

use chrono::{DateTime, Duration, Utc};

#[derive(Debug, PartialEq, Eq)]
pub enum RecordingAction {
    /// Démarrer maintenant.
    Start,
    /// Capacité atteinte mais fenêtre encore ouverte : réessayer plus tard.
    Wait,
    /// L'heure de fin est passée avant que la capture ait pu démarrer.
    Fail,
    /// Pas encore l'heure.
    None,
}

/// Que faire d'un enregistrement planifié à ce tick du scheduler ?
pub fn decide_recording_action(
    now: DateTime<Utc>,
    start: DateTime<Utc>,
    end: DateTime<Utc>,
    active_count: usize,
    max_concurrent: usize,
) -> RecordingAction {
    if now > end {
        return RecordingAction::Fail;
    }
    if now <= start {
        return RecordingAction::None;
    }
    if active_count >= max_concurrent {
        return RecordingAction::Wait;
    }
    RecordingAction::Start
}

/// Pourquoi un enregistrement planifié n'a jamais démarré.
#[derive(Debug, PartialEq, Eq)]
pub enum MissCause {
    /// Premier passage du planificateur depuis le (re)démarrage du serveur :
    /// le serveur était arrêté pendant toute la fenêtre.
    ServerDown,
    /// Aucun passage depuis cet instant, antérieur au début de la fenêtre :
    /// processus suspendu ou bloqué.
    Stalled(DateTime<Utc>),
    /// Créneaux pleins : titres des captures qui les occupaient.
    Capacity(Vec<String>),
    /// Fenêtre déjà passée quand l'enregistrement est apparu en base.
    Unknown,
}

/// Un passage a lieu toutes les 10 s : si la fenêtre s'est ouverte et
/// refermée sans démarrage, soit aucun passage n'a eu lieu pendant (serveur
/// arrêté ou bloqué), soit chacun a trouvé les créneaux pleins.
pub fn decide_miss_cause(
    start: DateTime<Utc>,
    previous_tick: Option<DateTime<Utc>>,
    waited_for: Option<Vec<String>>,
) -> MissCause {
    if let Some(busy) = waited_for {
        return MissCause::Capacity(busy);
    }
    match previous_tick {
        None => MissCause::ServerDown,
        Some(t) if t < start => MissCause::Stalled(t),
        Some(_) => MissCause::Unknown,
    }
}

/// Sort d'un enregistrement resté au statut « recording » en base alors
/// qu'aucun processus FFmpeg ne lui correspond (redémarrage du conteneur…).
#[derive(Debug, PartialEq, Eq)]
pub enum OrphanAction {
    /// La fenêtre est encore ouverte : relancer la capture.
    Resume,
    /// La fenêtre est passée mais un fichier partiel existe : le conserver.
    Finish,
    /// Rien d'exploitable n'a été capturé.
    Fail,
}

pub fn decide_orphan_action(
    now: DateTime<Utc>,
    end: DateTime<Utc>,
    has_file: bool,
) -> OrphanAction {
    let remaining = end - now;
    if remaining > Duration::seconds(60) {
        return OrphanAction::Resume;
    }
    if has_file {
        OrphanAction::Finish
    } else {
        OrphanAction::Fail
    }
}

/// Délai avant reconnexion au flux, croissant avec les échecs consécutifs.
///
/// Rouvrir la source dans la seconde se fait refuser sur les comptes limités
/// en connexions simultanées ; s'acharner à cette cadence pendant une panne
/// amont ne ferait qu'épuiser le quota de relances.
pub fn ffmpeg_retry_delay(consecutive_failures: u32) -> std::time::Duration {
    let steps = (consecutive_failures as i64 - 1).clamp(0, 4) as u32;
    let seconds = 3u64 * (1 << steps);
    std::time::Duration::from_secs(seconds.min(30))
}

/// Connexion terminée aussitôt ouverte : la source a envoyé un fichier
/// (vidéo d'attente du fournisseur), pas un direct qui s'est coupé.
pub fn ended_at_once(lasted: std::time::Duration) -> bool {
    lasted < std::time::Duration::from_secs(3)
}

/// La connexion qui vient de finir répète, octet pour octet de longueur, la
/// précédente terminée aussitôt : c'est la même vidéo d'attente renvoyée en
/// boucle par le fournisseur (chaîne hors antenne). La garder collerait des
/// centaines de copies dont l'horloge repart chaque fois à zéro.
pub fn repeats_placeholder(
    previous_short: Option<u64>,
    bytes: u64,
    lasted: std::time::Duration,
) -> bool {
    bytes > 0 && ended_at_once(lasted) && previous_short == Some(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn video_d_attente_repetee() {
        let instant = std::time::Duration::from_millis(400);
        let long = std::time::Duration::from_secs(600);
        // Même taille, deux fois de suite, aussitôt terminée : à retirer.
        assert!(repeats_placeholder(Some(14_472_616), 14_472_616, instant));
        // Première fois : rien à comparer, on garde.
        assert!(!repeats_placeholder(None, 14_472_616, instant));
        // Taille différente : vrai contenu.
        assert!(!repeats_placeholder(Some(14_472_616), 9_000_000, instant));
        // Connexion restée ouverte : direct coupé, jamais retiré.
        assert!(!repeats_placeholder(Some(14_472_616), 14_472_616, long));
        assert!(!repeats_placeholder(Some(0), 0, instant));
    }

    fn now() -> DateTime<Utc> {
        "2026-08-27T21:00:00Z".parse().unwrap()
    }

    #[test]
    fn cause_d_un_enregistrement_manque() {
        let n = now();
        let m = Duration::minutes;
        let start = n - m(200);
        assert_eq!(decide_miss_cause(start, None, None), MissCause::ServerDown);
        assert_eq!(
            decide_miss_cause(start, Some(start - m(1)), None),
            MissCause::Stalled(start - m(1))
        );
        assert_eq!(
            decide_miss_cause(start, Some(n - Duration::seconds(10)), None),
            MissCause::Unknown
        );
        assert_eq!(
            decide_miss_cause(start, None, Some(vec!["Match".into()])),
            MissCause::Capacity(vec!["Match".into()])
        );
    }

    #[test]
    fn actions_de_planification() {
        let n = now();
        let m = Duration::minutes;
        assert_eq!(
            decide_recording_action(n, n - m(1), n + m(60), 0, 2),
            RecordingAction::Start
        );
        assert_eq!(
            decide_recording_action(n, n - m(1), n + m(60), 2, 2),
            RecordingAction::Wait
        );
        assert_eq!(
            decide_recording_action(n, n - m(120), n - m(5), 0, 2),
            RecordingAction::Fail
        );
        assert_eq!(
            decide_recording_action(n, n + m(30), n + m(60), 0, 2),
            RecordingAction::None
        );
        assert_eq!(
            decide_recording_action(n, n - m(1), n + m(60), 1, 2),
            RecordingAction::Start
        );
    }

    #[test]
    fn actions_orphelines() {
        let n = now();
        assert_eq!(
            decide_orphan_action(n, n + Duration::minutes(30), true),
            OrphanAction::Resume
        );
        assert_eq!(
            decide_orphan_action(n, n + Duration::minutes(30), false),
            OrphanAction::Resume
        );
        assert_eq!(
            decide_orphan_action(n, n - Duration::minutes(5), true),
            OrphanAction::Finish
        );
        assert_eq!(
            decide_orphan_action(n, n - Duration::minutes(5), false),
            OrphanAction::Fail
        );
        assert_eq!(
            decide_orphan_action(n, n + Duration::seconds(20), true),
            OrphanAction::Finish
        );
    }

    #[test]
    fn delai_de_relance() {
        let s = std::time::Duration::from_secs;
        assert_eq!(ffmpeg_retry_delay(1), s(3));
        assert_eq!(ffmpeg_retry_delay(2), s(6));
        assert_eq!(ffmpeg_retry_delay(3), s(12));
        assert_eq!(ffmpeg_retry_delay(4), s(24));
        assert_eq!(ffmpeg_retry_delay(5), s(30));
        assert_eq!(ffmpeg_retry_delay(50), s(30));
        assert_eq!(ffmpeg_retry_delay(0), s(3));
    }
}

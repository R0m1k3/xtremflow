//! Plafond de FFmpeg de streaming simultanés par utilisateur.
//!
//! POURQUOI : chaque zap, onglet ou film ouvre un FFmpeg ; un client qui
//! boucle (ou un compte partagé) pouvait en empiler assez pour saturer le
//! processeur et la mémoire du serveur, donc couper tout le monde. Au-delà du
//! plafond (`MAX_STREAMS_PER_USER`, 4 par défaut), la session la plus
//! ancienne de l'utilisateur est fermée au lieu de refuser la nouvelle : un
//! zap rapide laisse des flux orphelins pendant plusieurs minutes, et un 429
//! l'aurait bloqué tant que le ménage n'est pas passé.
//!
//! Les captures du planificateur (requêtes internes, sans utilisateur) n'y
//! sont pas comptées.

use crate::util::LockExt;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

pub const DEFAULT_MAX_STREAMS_PER_USER: usize = 4;

type Release = Arc<dyn Fn() + Send + Sync>;

struct Entry {
    id: String,
    token: u64,
    release: Release,
}

#[derive(Default)]
struct Inner {
    /// Par utilisateur, du plus ancien au plus récent.
    by_user: HashMap<String, Vec<Entry>>,
    next: u64,
}

pub struct UserStreams {
    /// 0 = pas de plafond.
    max: usize,
    inner: Mutex<Inner>,
}

impl UserStreams {
    pub fn new(max: usize) -> Self {
        Self {
            max,
            inner: Mutex::new(Inner::default()),
        }
    }

    /// `MAX_STREAMS_PER_USER`, ou [DEFAULT_MAX_STREAMS_PER_USER].
    pub fn from_env() -> Self {
        let max = std::env::var("MAX_STREAMS_PER_USER")
            .ok()
            .and_then(|v| v.trim().parse().ok())
            .unwrap_or(DEFAULT_MAX_STREAMS_PER_USER);
        Self::new(max)
    }

    /// Ferme les plus anciens flux de [user] pour qu'un nouveau (hors [keep])
    /// tienne sous le plafond. Renvoie les identifiants fermés.
    pub fn make_room(&self, user: &str, keep: &str) -> Vec<String> {
        if self.max == 0 {
            return Vec::new();
        }
        let evicted: Vec<Entry> = {
            let mut inner = self.inner.lock_ok();
            let Some(list) = inner.by_user.get_mut(user) else {
                return Vec::new();
            };
            // Le flux demandé (relancé sous le même identifiant) ne compte pas.
            let others = list.iter().filter(|e| e.id != keep).count();
            let excess = (others + 1).saturating_sub(self.max);
            let mut out = Vec::new();
            let mut i = 0;
            while out.len() < excess && i < list.len() {
                if list[i].id == keep {
                    i += 1;
                } else {
                    out.push(list.remove(i));
                }
            }
            out
        };
        // Fermetures hors du verrou : un `release` touche d'autres registres.
        evicted
            .into_iter()
            .map(|e| {
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| (e.release)()));
                e.id
            })
            .collect()
    }

    /// Inscrit le flux [id] de [user]. Renvoie un jeton pour [unregister].
    pub fn register(&self, user: &str, id: &str, release: Box<dyn Fn() + Send + Sync>) -> u64 {
        let mut inner = self.inner.lock_ok();
        inner.next += 1;
        let token = inner.next;
        let list = inner.by_user.entry(user.to_string()).or_default();
        // Même identifiant relancé : l'ancienne inscription est remplacée.
        list.retain(|e| e.id != id);
        list.push(Entry {
            id: id.to_string(),
            token,
            release: Arc::from(release),
        });
        token
    }

    /// Retire le flux à la mort de son processus ; un jeton périmé (flux
    /// relancé depuis) ne retire rien.
    pub fn unregister(&self, user: &str, id: &str, token: u64) {
        let mut inner = self.inner.lock_ok();
        if let Some(list) = inner.by_user.get_mut(user) {
            list.retain(|e| !(e.id == id && e.token == token));
            if list.is_empty() {
                inner.by_user.remove(user);
            }
        }
    }

    #[cfg(test)]
    fn count(&self, user: &str) -> usize {
        self.inner.lock_ok().by_user.get(user).map_or(0, Vec::len)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn closer(log: &Arc<Mutex<Vec<String>>>, id: &str) -> Box<dyn Fn() + Send + Sync> {
        let log = log.clone();
        let id = id.to_string();
        Box::new(move || log.lock_ok().push(id.clone()))
    }

    #[test]
    fn le_plus_ancien_est_ferme_au_plafond() {
        let streams = UserStreams::new(2);
        let log = Arc::default();
        streams.register("u", "a", closer(&log, "a"));
        streams.register("u", "b", closer(&log, "b"));
        assert_eq!(streams.make_room("u", "c"), vec!["a"]);
        assert_eq!(*log.lock_ok(), vec!["a"]);
        streams.register("u", "c", closer(&log, "c"));
        assert_eq!(streams.count("u"), 2);
    }

    #[test]
    fn sous_le_plafond_rien_n_est_ferme() {
        let streams = UserStreams::new(4);
        let log = Arc::default();
        streams.register("u", "a", closer(&log, "a"));
        assert!(streams.make_room("u", "b").is_empty());
        assert!(log.lock_ok().is_empty());
    }

    #[test]
    fn les_utilisateurs_sont_independants() {
        let streams = UserStreams::new(1);
        let log = Arc::default();
        streams.register("u1", "a", closer(&log, "a"));
        assert!(streams.make_room("u2", "b").is_empty());
        assert_eq!(streams.count("u1"), 1);
    }

    #[test]
    fn le_flux_relance_sous_le_meme_id_n_est_pas_ferme() {
        let streams = UserStreams::new(1);
        let log = Arc::default();
        streams.register("u", "a", closer(&log, "a"));
        assert!(streams.make_room("u", "a").is_empty());
        assert!(log.lock_ok().is_empty());
    }

    #[test]
    fn plafond_zero_desactive_la_limite() {
        let streams = UserStreams::new(0);
        let log = Arc::default();
        for id in ["a", "b", "c", "d", "e"] {
            streams.register("u", id, closer(&log, id));
        }
        assert!(streams.make_room("u", "f").is_empty());
    }

    #[test]
    fn jeton_perime_ne_retire_pas_le_flux_relance() {
        let streams = UserStreams::new(4);
        let log = Arc::default();
        let old = streams.register("u", "a", closer(&log, "a"));
        streams.register("u", "a", closer(&log, "a"));
        streams.unregister("u", "a", old);
        assert_eq!(streams.count("u"), 1);
    }

    #[test]
    fn la_mort_du_processus_libere_la_place() {
        let streams = UserStreams::new(1);
        let log = Arc::default();
        let t = streams.register("u", "a", closer(&log, "a"));
        streams.unregister("u", "a", t);
        assert!(streams.make_room("u", "b").is_empty());
        assert_eq!(streams.count("u"), 0);
    }
}

//! Processus enfants (FFmpeg) pilotés par signal.
//!
//! POURQUOI : `tokio::process::Child::kill` envoie SIGKILL. FFmpeg tué ainsi
//! ne finalise pas son fichier (index MKV absent, playlist HLS sans fin) :
//! l'ancien serveur envoyait SIGTERM, que FFmpeg traite comme un arrêt
//! propre. Le processus est donc confié à une tâche qui attend sa fin et
//! relaie les demandes d'arrêt sous forme de vrais signaux.

use crate::util::LockExt;
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{LazyLock, Mutex};
use std::time::Duration;
use tokio::process::Child;
use tokio::sync::{mpsc, watch};

/// Délai entre SIGTERM et SIGKILL : FFmpeg a besoin de quelques secondes pour
/// finaliser ses sorties, mais un FFmpeg bloqué sur une lecture réseau ne
/// répond pas à SIGTERM et garderait sa connexion chez le fournisseur.
pub const TERM_GRACE: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Debug)]
enum Signal {
    Term,
    #[cfg_attr(not(test), allow(dead_code))]
    Kill,
}

/// Processus vivants, pour l'arrêt du serveur : les FFmpeg de sessions, de
/// direct « turbo » et de captures n'ont pas d'autre point commun.
static REGISTRY: LazyLock<Mutex<HashMap<u64, ManagedChild>>> = LazyLock::new(Default::default);
static NEXT_ID: AtomicU64 = AtomicU64::new(1);
static SHUTTING_DOWN: AtomicBool = AtomicBool::new(false);

/// Processus suivi : signal d'arrêt, code de sortie observable.
#[derive(Clone)]
pub struct ManagedChild {
    signals: mpsc::UnboundedSender<Signal>,
    exit: watch::Receiver<Option<i32>>,
}

impl ManagedChild {
    /// Prend la main sur [child] (ses flux stdout/stderr doivent déjà avoir
    /// été extraits par l'appelant s'il les lit).
    pub fn spawn(child: Child) -> Self {
        Self::spawn_with_grace(child, TERM_GRACE)
    }

    /// Comme [spawn], avec un délai [grace] entre SIGTERM et SIGKILL.
    pub fn spawn_with_grace(mut child: Child, grace: Duration) -> Self {
        let (signal_tx, mut signal_rx) = mpsc::unbounded_channel::<Signal>();
        let (exit_tx, exit_rx) = watch::channel(None);
        #[cfg(unix)]
        let pid = child.id();
        let managed = Self {
            signals: signal_tx,
            exit: exit_rx,
        };
        let registry_id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
        REGISTRY.lock_ok().insert(registry_id, managed.clone());

        tokio::spawn(async move {
            // Échéance du SIGKILL, armée par le premier SIGTERM.
            let mut kill_at: Option<tokio::time::Instant> = None;
            loop {
                tokio::select! {
                    status = child.wait() => {
                        let code = match status {
                            Ok(status) => exit_code(status),
                            Err(_) => -1,
                        };
                        let _ = exit_tx.send(Some(code));
                        break;
                    }
                    Some(signal) = signal_rx.recv() => {
                        match signal {
                            Signal::Term => {
                                if kill_at.is_none() {
                                    kill_at = Some(tokio::time::Instant::now() + grace);
                                }
                                #[cfg(unix)]
                                {
                                    if let Some(pid) = pid {
                                        // Le processus n'est pas encore récolté
                                        // (wait() n'a pas abouti) : le pid est sûr.
                                        unsafe { libc::kill(pid as libc::pid_t, libc::SIGTERM); }
                                    }
                                }
                                #[cfg(not(unix))]
                                {
                                    let _ = child.start_kill();
                                }
                            }
                            Signal::Kill => {
                                let _ = child.start_kill();
                            }
                        }
                    }
                    _ = async { tokio::time::sleep_until(kill_at.unwrap()).await }, if kill_at.is_some() => {
                        println!("[Process] SIGTERM ignoré depuis {} s : SIGKILL", grace.as_secs());
                        let _ = child.start_kill();
                        kill_at = None;
                    }
                }
            }
            REGISTRY.lock_ok().remove(&registry_id);
        });

        // Serveur en cours d'arrêt : un processus lancé par une requête
        // arrivée entre-temps ne doit pas lui survivre.
        if SHUTTING_DOWN.load(Ordering::SeqCst) {
            managed.terminate();
        }
        managed
    }

    /// Arrêt propre (SIGTERM). Sans effet si le processus est déjà terminé.
    pub fn terminate(&self) {
        let _ = self.signals.send(Signal::Term);
    }

    /// Arrêt forcé (SIGKILL).
    #[cfg_attr(not(test), allow(dead_code))]
    pub fn kill(&self) {
        let _ = self.signals.send(Signal::Kill);
    }

    /// Code de sortie, ou `None` si le processus tourne encore.
    pub fn exit_code(&self) -> Option<i32> {
        *self.exit.borrow()
    }

    pub fn has_exited(&self) -> bool {
        self.exit_code().is_some()
    }

    /// Attend la fin du processus et renvoie son code de sortie.
    pub async fn wait(&self) -> i32 {
        let mut rx = self.exit.clone();
        loop {
            if let Some(code) = *rx.borrow_and_update() {
                return code;
            }
            if rx.changed().await.is_err() {
                return rx.borrow().unwrap_or(-1);
            }
        }
    }
}

/// Dès cet appel, tout processus lancé reçoit aussitôt SIGTERM.
pub fn begin_shutdown() {
    SHUTTING_DOWN.store(true, Ordering::SeqCst);
}

/// Arrêt du serveur : SIGTERM à tous les processus suivis, puis attente de
/// leur fin réelle (SIGKILL après [TERM_GRACE]) dans la limite de [max].
/// Renvoie le nombre de processus encore vivants à l'échéance.
pub async fn terminate_all_and_wait(max: Duration) -> usize {
    begin_shutdown();
    let all: Vec<ManagedChild> = REGISTRY.lock_ok().values().cloned().collect();
    if all.is_empty() {
        return 0;
    }
    println!("[Process] Arrêt de {} processus FFmpeg…", all.len());
    terminate_and_wait(&all, max).await
}

async fn terminate_and_wait(all: &[ManagedChild], max: Duration) -> usize {
    for child in all {
        child.terminate();
    }
    let _ =
        tokio::time::timeout(max, futures::future::join_all(all.iter().map(|c| c.wait()))).await;
    all.iter().filter(|c| !c.has_exited()).count()
}

/// Code de sortie à la manière de Dart : négatif (−signal) pour un
/// processus tué par un signal.
fn exit_code(status: std::process::ExitStatus) -> i32 {
    if let Some(code) = status.code() {
        return code;
    }
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        if let Some(signal) = status.signal() {
            return -signal;
        }
    }
    -1
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    fn sleeper(script: &str) -> Child {
        tokio::process::Command::new("sh")
            .args(["-c", script])
            .spawn()
            .expect("sh")
    }

    #[tokio::test]
    async fn sigterm_suffit_pour_un_processus_docile() {
        let child = ManagedChild::spawn_with_grace(sleeper("sleep 30"), Duration::from_secs(5));
        child.terminate();
        let code = tokio::time::timeout(Duration::from_secs(3), child.wait())
            .await
            .expect("arrêt rapide");
        assert_eq!(code, -libc::SIGTERM);
    }

    #[tokio::test]
    async fn sigkill_si_sigterm_est_ignore() {
        // `trap ''` : le shell ignore SIGTERM ; `sleep` est son enfant, la
        // boucle garde le shell lui-même en vie.
        let child = ManagedChild::spawn_with_grace(
            sleeper("trap '' TERM; while true; do sleep 1; done"),
            Duration::from_millis(400),
        );
        tokio::time::sleep(Duration::from_millis(200)).await;
        child.terminate();
        tokio::time::sleep(Duration::from_millis(150)).await;
        assert!(!child.has_exited(), "SIGTERM ignoré : encore vivant");
        let code = tokio::time::timeout(Duration::from_secs(3), child.wait())
            .await
            .expect("SIGKILL après le délai");
        assert_eq!(code, -libc::SIGKILL);
    }

    #[tokio::test]
    async fn arret_de_tous_attend_la_fin_reelle() {
        let a = ManagedChild::spawn_with_grace(sleeper("sleep 30"), Duration::from_secs(5));
        let b = ManagedChild::spawn_with_grace(
            sleeper("trap '' TERM; while true; do sleep 1; done"),
            Duration::from_millis(300),
        );
        tokio::time::sleep(Duration::from_millis(200)).await;
        let left = terminate_and_wait(&[a.clone(), b.clone()], Duration::from_secs(5)).await;
        assert_eq!(left, 0);
        assert!(a.has_exited() && b.has_exited());
    }

    #[tokio::test]
    async fn plafond_de_temps_respecte() {
        let c = ManagedChild::spawn_with_grace(
            sleeper("trap '' TERM; while true; do sleep 1; done"),
            Duration::from_secs(30),
        );
        tokio::time::sleep(Duration::from_millis(200)).await;
        let left = terminate_and_wait(std::slice::from_ref(&c), Duration::from_millis(300)).await;
        assert_eq!(left, 1);
        c.kill();
        c.wait().await;
    }
}

//! Own the transport independently of the worker blocked in read/write.
//! The UI may interrupt the child at any time; only the worker reaps it.
use std::{
    io,
    process::Child,
    sync::{Arc, Mutex},
};

#[derive(Default)]
struct State {
    cancelled: bool,
    child: Option<Child>,
}
#[derive(Clone, Default)]
pub struct XSftpCancel(Arc<Mutex<State>>);

impl XSftpCancel {
    pub(super) fn attach(&self, mut child: Child) -> io::Result<()> {
        let mut state = self.0.lock().unwrap();
        if state.cancelled || state.child.is_some() {
            drop(state);
            let _ = child.kill();
            let _ = child.wait();
            return Err(io::Error::other("SFTP connection closed or already in use"));
        }
        state.child = Some(child);
        Ok(())
    }
    pub(super) fn cancel(&self) {
        let mut state = self.0.lock().unwrap();
        state.cancelled = true;
        if let Some(child) = &mut state.child {
            let _ = child.kill();
        }
    }
    pub(super) fn reap(&self) {
        let child = self.0.lock().unwrap().child.take();
        if let Some(mut child) = child {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::sftp::XSftp;
    use std::{
        process::Command,
        sync::mpsc,
        thread,
        time::{Duration, Instant},
    };

    #[test]
    fn closing_window_interrupts_stalled_handshake_and_reaps_transport() {
        let token = XSftpCancel::default();
        let worker = token.clone();
        let (done, closed) = mpsc::channel();
        let thread = thread::spawn(move || {
            let mut cmd = Command::new("/bin/sleep");
            cmd.arg("60");
            let result = XSftp::start_with_token(cmd, worker);
            done.send(result.is_err()).unwrap();
        });
        let deadline = Instant::now() + Duration::from_secs(3);
        while token.0.lock().unwrap().child.is_none() && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(5));
        }
        token.cancel();
        assert!(closed.recv_timeout(Duration::from_secs(3)).unwrap());
        thread.join().unwrap();
        assert!(token.0.lock().unwrap().child.is_none());
    }
}

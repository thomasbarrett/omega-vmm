use super::Vfio;
use crate::pci::msix::Msix;
use log::warn;
use std::io;
use std::os::fd::AsRawFd;
use std::sync::{Arc, Mutex};
use std::thread;
use vmm_sys_util::epoll::{ControlOperation, Epoll, EpollEvent, EventSet};
use vmm_sys_util::eventfd::{EFD_NONBLOCK, EventFd};

/// The eventfds a device signals MSI-X on, and the thread that turns them
/// into messages.
#[derive(Debug)]
pub(super) struct Irqs {
    stop: EventFd,
    thread: Option<thread::JoinHandle<()>>,
}

impl Irqs {
    pub(super) fn start(dev: &mut dyn Vfio, msix: Arc<Mutex<Msix>>) -> io::Result<Self> {
        let vectors = msix.lock().unwrap().vectors();
        let fds = (0..vectors)
            .map(|_| EventFd::new(EFD_NONBLOCK))
            .collect::<io::Result<Vec<_>>>()?;
        let stop = EventFd::new(EFD_NONBLOCK)?;
        let epoll = Epoll::new()?;
        let watch = |fd: &EventFd, token: u64| {
            let event = EpollEvent::new(EventSet::IN, token);
            epoll.ctl(ControlOperation::Add, fd.as_raw_fd(), event)
        };
        for (i, fd) in fds.iter().enumerate() {
            watch(fd, i as u64)?;
        }
        watch(&stop, u64::MAX)?;
        dev.set_msix(&fds.iter().map(AsRawFd::as_raw_fd).collect::<Vec<_>>())?;
        let thread = thread::spawn(move || {
            let mut events = [EpollEvent::default(); 16];
            loop {
                let n = match epoll.wait(-1, &mut events) {
                    Ok(n) => n,
                    Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                    Err(e) => return warn!("MSI-X eventfds: {e}"),
                };
                for e in &events[..n] {
                    let vector = e.data() as usize;
                    let Some(fd) = fds.get(vector) else {
                        return;
                    };
                    drop(fd.read());
                    msix.lock().unwrap().trigger(vector);
                }
            }
        });
        Ok(Self {
            stop,
            thread: Some(thread),
        })
    }
}

impl Drop for Irqs {
    fn drop(&mut self) {
        drop(self.stop.write(1));
        if let Some(t) = self.thread.take() {
            drop(t.join());
        }
    }
}

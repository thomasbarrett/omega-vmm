use crate::backend::{self, Backend, CONFIG_REGION, MSIX_IRQ};
use crate::chip::Chip;
use crate::rc::{MSI_WINDOW, RootComplex};
use pcie_spec::{CAP_MSIX, CMD_BUS_MASTER, CMD_MEM, COMMAND, find_cap, msix};
use std::fs::{File, OpenOptions};
use std::io::{PipeReader, Read};
use std::os::fd::{AsRawFd, RawFd};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::thread::JoinHandle;
use vfio_bindings::bindings::vfio::{VFIO_IRQ_SET_ACTION_TRIGGER, VFIO_IRQ_SET_DATA_EVENTFD};
use vfio_user::Client;

pub const BAR0: u64 = 0x8000_0000;
/// Host RAM that `master` gives the device.
pub const HOST: u64 = 0x1000_0000;
pub const HOST_SIZE: u64 = 4 << 20;
pub const NOWHERE: u64 = HOST + HOST_SIZE;
pub const PAGE: u64 = 4096;

pub fn enable_bar0<C: Chip>(rc: &mut RootComplex<C>) {
    rc.cfg_write(pcie_spec::BAR0, 0xf, BAR0 as u32);
    rc.cfg_write(COMMAND, 0x3, CMD_MEM);
}

pub fn endpoint<C: Chip>() -> RootComplex<C> {
    let mut rc = RootComplex::new(C::new(None));
    enable_bar0(&mut rc);
    rc
}

pub fn master<C: Chip>() -> RootComplex<C> {
    let mut rc = endpoint();
    rc.cfg_write(COMMAND, 0x3, CMD_MEM | CMD_BUS_MASTER);
    rc.memory.map_ram(HOST, HOST_SIZE);
    rc
}

pub fn msix_cap<C: Chip>(rc: &mut RootComplex<C>) -> u16 {
    find_cap(|reg| rc.cfg_read(reg), CAP_MSIX).expect("an MSI-X capability")
}

pub fn msix_vectors<C: Chip>(rc: &mut RootComplex<C>) -> u32 {
    let cap = msix_cap(rc);
    (rc.cfg_read(cap) >> 16 & 0x7ff) + 1
}

pub fn enable_msix<C: Chip>(rc: &mut RootComplex<C>) {
    let cap = msix_cap(rc);
    let table = BAR0 + u64::from(rc.cfg_read(cap + msix::TABLE) & !7);
    for v in 0..msix_vectors(rc) {
        rc.set_msix_entry(table, v, MSI_WINDOW.start, v, false);
    }
    rc.cfg_write(cap, 0x8, msix::ENABLE);
}

pub fn pattern(seed: u64, len: usize) -> Vec<u8> {
    let mut x = seed | 1;
    (0..len)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            x as u8
        })
        .collect()
}

pub struct TestServer {
    pub client: Client,
    sock: PathBuf,
    thread: Option<JoinHandle<()>>,
    vectors: u32,
    msix: Vec<PipeReader>,
}

impl std::fmt::Debug for TestServer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TestServer")
            .field("sock", &self.sock)
            .finish_non_exhaustive()
    }
}

impl TestServer {
    pub fn new<C: Chip>() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let sock = std::env::temp_dir().join(format!(
            "pcie-bridge-{}-{}.sock",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        drop(std::fs::remove_file(&sock));
        let server = backend::listen(&sock, &C::IDENTITY).unwrap();
        let thread = std::thread::spawn(move || {
            let mut backend = Backend::new(C::new(None));
            server.run(&mut backend).unwrap();
        });
        let client = Client::new(&sock).unwrap();
        Self {
            client,
            sock,
            thread: Some(thread),
            vectors: C::IDENTITY.msix_vectors,
            msix: Vec::new(),
        }
    }

    pub fn read32(&mut self, region: u32, offset: u64) -> u32 {
        let mut b = [0_u8; 4];
        self.client.region_read(region, offset, &mut b).unwrap();
        u32::from_le_bytes(b)
    }

    pub fn write32(&mut self, region: u32, offset: u64, v: u32) {
        self.client
            .region_write(region, offset, &v.to_le_bytes())
            .unwrap();
    }

    pub fn enable(&mut self) {
        self.write32(CONFIG_REGION, pcie_spec::BAR0.into(), BAR0 as u32);
        self.write32(CONFIG_REGION, COMMAND.into(), CMD_MEM | CMD_BUS_MASTER);
    }

    pub fn map_memory(&mut self, addr: u64, size: u64) -> File {
        let path = self.sock.with_extension(format!("{addr:x}.mem"));
        let file = OpenOptions::new()
            .read(true)
            .write(true)
            .create_new(true)
            .open(&path)
            .unwrap();
        std::fs::remove_file(&path).unwrap();
        file.set_len(size).unwrap();
        self.client
            .dma_map(0, addr, size, file.as_raw_fd())
            .unwrap();
        file
    }

    /// Pipes stand in for the hypervisor's eventfds.
    pub fn enable_msix(&mut self) {
        let (readers, writers): (Vec<_>, Vec<_>) =
            (0..self.vectors).map(|_| std::io::pipe().unwrap()).unzip();
        let fds: Vec<RawFd> = writers.iter().map(AsRawFd::as_raw_fd).collect();
        let flags = VFIO_IRQ_SET_DATA_EVENTFD | VFIO_IRQ_SET_ACTION_TRIGGER;
        self.client
            .set_irqs(MSIX_IRQ, flags, 0, self.vectors, &fds)
            .unwrap();
        let cap = find_cap(|reg| self.read32(CONFIG_REGION, reg.into()), CAP_MSIX).unwrap();
        self.client
            .region_write(
                CONFIG_REGION,
                u64::from(cap) + 3,
                &[(msix::ENABLE >> 24) as u8],
            )
            .unwrap();
        self.msix = readers;
    }

    /// Stops the server; returns the message count on each vector.
    pub fn finish(mut self) -> Vec<usize> {
        let pipes = std::mem::take(&mut self.msix);
        drop(self);
        pipes
            .into_iter()
            .map(|mut pipe| {
                let mut b = Vec::new();
                pipe.read_to_end(&mut b).unwrap();
                b.len() / size_of::<u64>()
            })
            .collect()
    }
}

impl Drop for TestServer {
    fn drop(&mut self) {
        let shutdown = self.client.shutdown();
        let joined = self.thread.take().map(JoinHandle::join);
        drop(std::fs::remove_file(&self.sock));
        if !std::thread::panicking() {
            shutdown.unwrap();
            assert!(joined.unwrap().is_ok(), "server thread panicked");
        }
    }
}

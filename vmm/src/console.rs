//! virtio-console over virtio-pci 1.2: one port, its receive queue fed by
//! `input`, its transmit queue written to `out`.

use crate::pci::config_space::{ConfigSpace, PciId, PortType};
use crate::pci::msix::{Location, Msix};
use crate::pci::{Access, Cfg, Device, Irq};
use log::warn;
use pcie_spec as spec;
use pcie_spec::virtio::{
    self, NO_VECTOR,
    common::{
        CONFIG_MSIX_VECTOR, DEVICE_FEATURE, DEVICE_FEATURE_SELECT, DEVICE_STATUS, DRIVER_FEATURE,
        DRIVER_FEATURE_SELECT, LEN, NUM_QUEUES, QUEUE_DESC, QUEUE_DEVICE, QUEUE_DRIVER,
        QUEUE_ENABLE, QUEUE_MSIX_VECTOR, QUEUE_NOTIFY_OFF, QUEUE_SELECT, QUEUE_SIZE,
    },
};
use std::collections::VecDeque;
use std::fmt;
use std::io::{IsTerminal, Read, Write};
use std::sync::{Arc, Mutex};
use virtio_bindings::virtio_config::VIRTIO_F_VERSION_1;
use virtio_bindings::virtio_ids::VIRTIO_ID_CONSOLE;
use virtio_queue::{Queue, QueueT};
use vm_memory::{Bytes, GuestMemoryMmap};
use vmm_sys_util::terminal::Terminal;

const ID: PciId = PciId {
    vendor: 0x1af4,
    device: 0x1040 + VIRTIO_ID_CONSOLE as u16,
    class: 0x0007_8000,
    revision: 1,
};
const QUEUES: usize = 2;
const QUEUE_MAX: u16 = 256;

const BAR_SIZE: u64 = 0x8000;
const COMMON: u64 = 0x0000;
const ISR: u64 = 0x1000;
const DEVICE: u64 = 0x2000;
const NOTIFY: u64 = 0x3000;
const NOTIFY_MULTIPLIER: u64 = 4;
const MSIX_TABLE: Location = Location {
    bar: 0,
    offset: 0x4000,
};
const MSIX_PBA: Location = Location {
    bar: 0,
    offset: 0x5000,
};

pub(crate) struct Console(Arc<Mutex<Inner>>);

impl fmt::Debug for Console {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Console")
    }
}

impl Console {
    pub(crate) fn new(mem: GuestMemoryMmap, out: Box<dyn Write + Send>, irq: Irq) -> Self {
        let mut cfg = ConfigSpace::endpoint(ID, ID.vendor, 0x0003);
        cfg.pcie_cap(PortType::Integrated, 0, None);
        cfg.bar(spec::BAR0, BAR_SIZE, 0);
        for (kind, off, len) in [
            (virtio::COMMON_CFG, COMMON, LEN),
            (
                virtio::NOTIFY_CFG,
                NOTIFY,
                NOTIFY_MULTIPLIER * QUEUES as u64,
            ),
            (virtio::ISR_CFG, ISR, 4),
            (virtio::DEVICE_CFG, DEVICE, 12),
        ] {
            let notify = kind == virtio::NOTIFY_CFG;
            let cap_len = if notify {
                virtio::NOTIFY_CAP_LEN
            } else {
                virtio::CAP_LEN
            };
            let c = cfg.cap(spec::CAP_VENDOR, cap_len);
            let header = cfg.u32(c) | u32::from(cap_len) << 16 | u32::from(kind) << 24;
            cfg.reg(c, header, 0);
            cfg.reg(c + virtio::CAP_OFFSET, off as u32, 0);
            cfg.reg(c + virtio::CAP_LENGTH, len as u32, 0);
            if notify {
                cfg.reg(
                    c + virtio::CAP_NOTIFY_MULTIPLIER,
                    NOTIFY_MULTIPLIER as u32,
                    0,
                );
            }
        }
        let vectors = QUEUES as u16 + 1;
        let (table, pba) = (MSIX_TABLE.offset as u32, MSIX_PBA.offset as u32);
        let msix_cap = cfg.msix_cap(vectors, 0, table, pba);
        let mut inner = Inner {
            cfg,
            msix_cap,
            msix: Msix::new(vectors, MSIX_TABLE, MSIX_PBA, irq),
            mem,
            out,
            input: VecDeque::new(),
            regs: Regs::default(),
            queues: std::array::from_fn(|_| Queue::new(QUEUE_MAX).unwrap()),
        };
        inner.reset();
        Self(Arc::new(Mutex::new(inner)))
    }

    /// A handle that feeds the receive queue.
    pub(crate) fn input(&self) -> Input {
        Input(Arc::clone(&self.0))
    }
}

#[derive(Clone)]
pub(crate) struct Input(Arc<Mutex<Inner>>);

impl fmt::Debug for Input {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Input")
    }
}

impl Input {
    pub(crate) fn push(&self, data: &[u8]) {
        let mut c = self.0.lock().unwrap();
        c.input.extend(data);
        c.receive();
    }
}

/// Feeds stdin to the console until it closes. A terminal is raw while
/// this lives: Ctrl-A x quits, and Ctrl-A Ctrl-A sends Ctrl-A.
#[derive(Debug)]
pub(crate) struct Stdin {
    tty: bool,
}

impl Stdin {
    pub(crate) fn start(input: Input) -> std::io::Result<Self> {
        let tty = std::io::stdin().is_terminal();
        if tty {
            std::io::stdin().lock().set_raw_mode()?;
        }
        std::thread::spawn(move || read_stdin(&input, tty));
        Ok(Self { tty })
    }
}

impl Drop for Stdin {
    fn drop(&mut self) {
        if self.tty {
            _ = std::io::stdin().lock().set_canon_mode();
        }
    }
}

#[expect(clippy::exit, reason = "Ctrl-A x quits the VMM")]
fn read_stdin(input: &Input, tty: bool) {
    const CTRL_A: u8 = 1;
    let mut buf = [0; 256];
    let mut escape = false;
    loop {
        let n = match std::io::stdin().read(&mut buf) {
            Ok(0) | Err(_) => return,
            Ok(n) => n,
        };
        let mut data = &buf[..n];
        if tty {
            if escape && data[0] == b'x' {
                _ = std::io::stdin().lock().set_canon_mode();
                std::process::exit(0);
            }
            if escape {
                input.push(&[CTRL_A]);
            }
            escape = data.ends_with(&[CTRL_A]);
            if escape {
                data = &data[..n - 1];
            }
        }
        input.push(data);
    }
}

#[derive(Debug, Default)]
struct Regs {
    device_feature_select: u32,
    driver_feature_select: u32,
    driver_features: u64,
    config_vector: u16,
    status: u8,
    queue_select: u16,
    queue_vectors: [u16; QUEUES],
}

struct Inner {
    cfg: ConfigSpace,
    msix_cap: u16,
    msix: Msix,
    mem: GuestMemoryMmap,
    out: Box<dyn Write + Send>,
    input: VecDeque<u8>,
    regs: Regs,
    queues: [Queue; QUEUES],
}

impl Inner {
    fn reset(&mut self) {
        self.regs = Regs {
            config_vector: NO_VECTOR,
            queue_vectors: [NO_VECTOR; QUEUES],
            ..Regs::default()
        };
        self.queues.iter_mut().for_each(Queue::reset);
    }

    fn queue(&mut self) -> Option<&mut Queue> {
        self.queues.get_mut(usize::from(self.regs.queue_select))
    }

    fn common_read(&self, off: u64, data: &mut [u8]) {
        let r = &self.regs;
        let features: u32 = if r.device_feature_select == 1 {
            1 << (VIRTIO_F_VERSION_1 - 32)
        } else {
            0
        };
        let q = self.queues.get(usize::from(r.queue_select));
        let qv = r.queue_vectors.get(usize::from(r.queue_select));
        let mut b = [0_u8; LEN as usize];
        let mut put = |field: u64, v: &[u8]| {
            let at = field as usize;
            b[at..at + v.len()].copy_from_slice(v);
        };
        put(
            DEVICE_FEATURE_SELECT,
            &r.device_feature_select.to_le_bytes(),
        );
        put(DEVICE_FEATURE, &features.to_le_bytes());
        put(
            DRIVER_FEATURE_SELECT,
            &r.driver_feature_select.to_le_bytes(),
        );
        let driver = (r.driver_features >> (32 * r.driver_feature_select.min(1))) as u32;
        put(DRIVER_FEATURE, &driver.to_le_bytes());
        put(CONFIG_MSIX_VECTOR, &r.config_vector.to_le_bytes());
        put(NUM_QUEUES, &(QUEUES as u16).to_le_bytes());
        put(DEVICE_STATUS, &[r.status]);
        put(QUEUE_SELECT, &r.queue_select.to_le_bytes());
        if let (Some(q), Some(v)) = (q, qv) {
            put(QUEUE_SIZE, &q.size().to_le_bytes());
            put(QUEUE_MSIX_VECTOR, &v.to_le_bytes());
            put(QUEUE_ENABLE, &u16::from(q.ready()).to_le_bytes());
            put(QUEUE_NOTIFY_OFF, &r.queue_select.to_le_bytes());
            put(QUEUE_DESC, &q.desc_table().to_le_bytes());
            put(QUEUE_DRIVER, &q.avail_ring().to_le_bytes());
            put(QUEUE_DEVICE, &q.used_ring().to_le_bytes());
        }
        let at = off as usize;
        match b.get(at..at + data.len()) {
            Some(src) => data.copy_from_slice(src),
            None => data.fill(0),
        }
    }

    fn common_write(&mut self, off: u64, data: &[u8]) {
        let mut b = [0; 4];
        b[..data.len().min(4)].copy_from_slice(&data[..data.len().min(4)]);
        let v = u32::from_le_bytes(b);
        let r = &mut self.regs;
        match off {
            DEVICE_FEATURE_SELECT => r.device_feature_select = v,
            DRIVER_FEATURE_SELECT => r.driver_feature_select = v,
            DRIVER_FEATURE => {
                let shift = 32 * r.driver_feature_select.min(1);
                r.driver_features =
                    r.driver_features & !(0xffff_ffff << shift) | u64::from(v) << shift;
            }
            CONFIG_MSIX_VECTOR => r.config_vector = v as u16,
            DEVICE_STATUS if v == 0 => self.reset(),
            DEVICE_STATUS => r.status = v as u8,
            QUEUE_SELECT => r.queue_select = v as u16,
            QUEUE_MSIX_VECTOR => {
                if let Some(qv) = r.queue_vectors.get_mut(usize::from(r.queue_select)) {
                    *qv = v as u16;
                }
            }
            _ => {
                let Some(q) = self.queue() else { return };
                match off {
                    QUEUE_SIZE => q.set_size(v as u16),
                    QUEUE_ENABLE => q.set_ready(v == 1),
                    QUEUE_DESC => q.set_desc_table_address(Some(v), None),
                    QUEUE_DRIVER => q.set_avail_ring_address(Some(v), None),
                    QUEUE_DEVICE => q.set_used_ring_address(Some(v), None),
                    _ if off == QUEUE_DESC + 4 => q.set_desc_table_address(None, Some(v)),
                    _ if off == QUEUE_DRIVER + 4 => q.set_avail_ring_address(None, Some(v)),
                    _ if off == QUEUE_DEVICE + 4 => q.set_used_ring_address(None, Some(v)),
                    _ => {}
                }
            }
        }
    }

    fn interrupt(&mut self, queue: usize) {
        let v = self.regs.queue_vectors[queue];
        if v != NO_VECTOR {
            self.msix.trigger(usize::from(v));
        }
    }

    fn receive(&mut self) {
        let Self {
            queues, mem, input, ..
        } = self;
        let q = &mut queues[0];
        let mut used = false;
        while !input.is_empty() && q.ready() {
            let Some(chain) = q.pop_descriptor_chain(&*mem) else {
                break;
            };
            let head = chain.head_index();
            let mut n = 0;
            for d in chain.filter(virtio_queue::desc::split::Descriptor::is_write_only) {
                let take = (d.len() as usize).min(input.len());
                let bytes: Vec<u8> = input.drain(..take).collect();
                if let Err(e) = mem.write_slice(&bytes, d.addr()) {
                    warn!("console receive: {e}");
                }
                n += take as u32;
            }
            if let Err(e) = q.add_used(&*mem, head, n) {
                warn!("console receive: {e}");
            }
            used = true;
        }
        if used {
            self.interrupt(0);
        }
    }

    fn transmit(&mut self) {
        let Self {
            queues, mem, out, ..
        } = self;
        let q = &mut queues[1];
        let mut used = false;
        while let Some(chain) = q.pop_descriptor_chain(&*mem) {
            let head = chain.head_index();
            for d in chain.filter(|d| !d.is_write_only()) {
                let mut buf = vec![0; d.len() as usize];
                match mem.read_slice(&mut buf, d.addr()) {
                    Ok(()) => {
                        drop(out.write_all(&buf));
                    }
                    Err(e) => warn!("console transmit: {e}"),
                }
            }
            drop(out.flush());
            if let Err(e) = q.add_used(&*mem, head, 0) {
                warn!("console transmit: {e}");
            }
            used = true;
        }
        if used {
            self.interrupt(1);
        }
    }
}

impl Device for Console {
    fn cfg(&mut self, to: Cfg, off: u16, access: Access<'_>) -> bool {
        if to != (Cfg::Type0 { function: 0 }) {
            return false;
        }
        let mut c = self.0.lock().unwrap();
        let write = access.is_write();
        c.cfg.access(off, access);
        if write {
            let ctl = c.cfg.u32(c.msix_cap);
            c.msix.set_control(ctl);
        }
        true
    }

    fn mem(&mut self, addr: u64, mut access: Access<'_>) -> bool {
        let mut c = self.0.lock().unwrap();
        let Some(off) = c.cfg.decode(spec::BAR0, BAR_SIZE, addr, access.size()) else {
            return false;
        };
        if c.msix.bar_access(0, off, access.reborrow()) {
            return true;
        }
        match (off, access) {
            (COMMON..ISR, Access::Read(data)) => c.common_read(off - COMMON, data),
            (COMMON..ISR, Access::Write(data)) => c.common_write(off - COMMON, data),
            (NOTIFY.., Access::Write(_)) => match (off - NOTIFY) / NOTIFY_MULTIPLIER {
                0 => c.receive(),
                1 => c.transmit(),
                _ => {}
            },
            (_, Access::Read(data)) => data.fill(0),
            (_, Access::Write(_)) => {}
        }
        true
    }
}

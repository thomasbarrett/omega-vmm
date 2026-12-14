//! The function as the device at the end of a TLP link. VFIO keeps its
//! configuration space and decodes its BARs by offset, so a memory request
//! goes to whichever BAR its configuration space places at the address.
//! The device's MSI and MSI-X go up the link as memory writes: VFIO signals
//! eventfds, and this end, which keeps the MSI-X table, sends the messages.
//! Its DMA reaches the guest memory each `Map` shares.

use crate::Function;
use anyhow::Result;
use log::{debug, info, warn};
use pci_irq::eventfd_irqs::EventfdIrqs;
use pci_irq::{Access, Irq};
use pci_spec::{self as spec, Bdf};
use pcie_link::tlp::{Completion, CplStatus, Request};
use pcie_link::{Message, Stream};
use std::sync::atomic::{AtomicU16, Ordering};
use std::sync::{Arc, Mutex};
use vfio_bindings::bindings::vfio::VFIO_PCI_CONFIG_REGION_INDEX as CONFIG;
use vfio_cdev::Access as Dma;

pub(crate) fn serve(stream: Stream, f: Function) -> Result<()> {
    let mut rx = stream.try_clone()?;
    let mut ep = Endpoint::new(f, Arc::new(Mutex::new(stream)));
    loop {
        let m = match Message::read(&mut rx) {
            Ok(Some(m)) => m,
            Ok(None) => return Ok(()),
            Err(e) => {
                info!("link: {e}");
                return Ok(());
            }
        };
        if let Err(e) = ep.message(m) {
            info!("link: {e}");
            return Ok(());
        }
    }
}

#[derive(Debug)]
struct Endpoint {
    f: Function,
    link: Arc<Mutex<Stream>>,
    /// The Requester ID, which configuration requests set.
    id: Arc<AtomicU16>,
    bars: [Option<(u64, u64)>; 6],
    irqs: EventfdIrqs,
}

impl Endpoint {
    fn new(mut f: Function, link: Arc<Mutex<Stream>>) -> Self {
        let id = Arc::new(AtomicU16::new(0));
        let irq = {
            let (link, id) = (Arc::clone(&link), Arc::clone(&id));
            Irq::new(move |addr, data| {
                let requester = Bdf::from_id(id.load(Ordering::Relaxed));
                let tlp = Request::MemWr {
                    addr,
                    be: 0xf,
                    data,
                }
                .encode(requester, 0);
                let sent = Message::Tlp(tlp).write(&mut link.lock().unwrap());
                if let Err(e) = sent {
                    warn!("MSI to {addr:#x}: {e}");
                }
            })
        };
        let irqs = EventfdIrqs::new(&mut f, &irq);
        let mut ep = Self {
            f,
            link,
            id,
            bars: [None; 6],
            irqs,
        };
        ep.place_bars();
        ep
    }

    fn send(&self, m: &Message) -> std::io::Result<()> {
        m.write(&mut self.link.lock().unwrap())
    }

    fn message(&mut self, m: Message) -> std::io::Result<()> {
        match m {
            Message::Tlp(tlp) => match Request::decode(&tlp) {
                Ok((req, requester, tag)) => {
                    debug!("<- {req}");
                    if let Some(cpl) = self.request(req, requester, tag) {
                        self.send(&Message::Tlp(cpl.encode()))?;
                    }
                }
                Err(e) => warn!("dropped: {e}"),
            },
            Message::Reset => {
                info!("reset");
                self.reset();
                self.send(&Message::Reset)?;
            }
            Message::Map(m) if m.function == 0 => {
                let access = match (m.read, m.write) {
                    (true, false) => Dma::Read,
                    (false, true) => Dma::Write,
                    _ => Dma::ReadWrite,
                };
                let mapped = self
                    .f
                    .ioas()
                    .map_file(m.iova, &m.memory, m.offset, m.len, access);
                if let Err(e) = mapped {
                    warn!("DMA map {:#x}+{:#x}: {e}", m.iova, m.len);
                }
            }
            Message::Map(m) => warn!("DMA map for function {}", m.function),
            Message::Unmap(u) => {
                if u.function == 0
                    && let Err(e) = self.f.ioas().unmap(u.iova, u.len)
                {
                    warn!("DMA unmap {:#x}+{:#x}: {e}", u.iova, u.len);
                }
                self.send(&Message::Unmap(u))?;
            }
        }
        Ok(())
    }

    /// The completion, for a non-posted request.
    fn request(&mut self, req: Request, requester: Bdf, tag: u8) -> Option<Completion> {
        let mut cpl = Completion {
            completer: Bdf::from_id(self.id.load(Ordering::Relaxed)),
            status: CplStatus::Success,
            byte_count: 4,
            requester,
            tag,
            lower_addr: 0,
            data: None,
        };
        match req {
            Request::CfgRd { bdf, reg, .. } | Request::CfgWr { bdf, reg, .. } if bdf.devfn != 0 => {
                debug!("no function {bdf} for reg {reg:#x}");
                cpl.completer = bdf;
                cpl.status = CplStatus::UnsupportedRequest;
            }
            Request::CfgRd { bdf, reg, .. } => {
                self.id.store(bdf.id(), Ordering::Relaxed);
                cpl.completer = bdf;
                cpl.data = Some(self.config_read(reg));
            }
            Request::CfgWr { bdf, reg, be, data } => {
                self.id.store(bdf.id(), Ordering::Relaxed);
                cpl.completer = bdf;
                self.config_write(reg, be, data);
            }
            Request::MemRd { addr, be } => {
                let (at, n) = bytes(be);
                let mut b = [0; 4];
                if self.mem(addr + at as u64, Access::Read(&mut b[at..at + n])) {
                    cpl.data = Some(u32::from_le_bytes(b));
                    cpl.byte_count = n as u16;
                    cpl.lower_addr = (addr as u8 & 0x7c) | at as u8;
                } else {
                    cpl.status = CplStatus::UnsupportedRequest;
                }
            }
            Request::MemWr { addr, be, data } => {
                let (at, n) = bytes(be);
                let b = data.to_le_bytes();
                if !self.mem(addr + at as u64, Access::Write(&b[at..at + n])) {
                    debug!("MWr {addr:#x}: no BAR");
                }
                return None;
            }
        }
        Some(cpl)
    }

    /// Configuration space as VFIO has it, but with software's MSI and
    /// MSI-X enables, which VFIO does not keep, and without a ROM.
    fn config_read(&self, reg: u16) -> u32 {
        match reg {
            spec::ROM => 0,
            _ => self.irqs.config_u32(reg, self.f.config_u32(reg)),
        }
    }

    fn config_write(&mut self, reg: u16, be: u8, data: u32) {
        if reg == spec::ROM {
            return;
        }
        let (at, n) = bytes(be);
        let b = data.to_le_bytes();
        let written = self
            .f
            .dev()
            .write(CONFIG, u64::from(reg) + at as u64, &b[at..at + n]);
        if let Err(e) = written {
            warn!("config write at {reg:#x}: {e}");
        }
        if let spec::COMMAND | spec::BAR0..=spec::BAR5 = reg {
            self.place_bars();
        }
        let mask = u32::from_le_bytes(std::array::from_fn(
            |i| if be >> i & 1 != 0 { 0xff } else { 0 },
        ));
        self.irqs.config_write(&mut self.f, reg, data, mask);
    }

    /// The memory BARs' addresses and sizes, as configuration space places
    /// them, while memory decode is on.
    fn place_bars(&mut self) {
        let f = &self.f;
        let on = f.config_u32(spec::COMMAND) & spec::CMD_MEM != 0;
        let mut upper_half = false;
        for (i, bar) in (0..).zip(&mut self.bars) {
            *bar = None;
            let reg = spec::BAR0 + 4 * i as u16;
            let lo = f.config_u32(reg);
            if std::mem::take(&mut upper_half) || lo & spec::BAR_IO != 0 {
                continue;
            }
            let mut base = u64::from(lo & !0xf);
            if lo & spec::BAR_64 != 0 {
                base |= u64::from(f.config_u32(reg + 4)) << 32;
                upper_half = true;
            }
            let size = f.dev().region(i).size;
            if on && base != 0 && size != 0 {
                *bar = Some((base, size));
            }
        }
    }

    /// False if no BAR holds `addr`.
    fn mem(&self, addr: u64, mut access: Access<'_>) -> bool {
        let len = access.size() as u64;
        let Some((bar, off)) = self.bars.iter().enumerate().find_map(|(i, b)| {
            let (base, size) = (*b)?;
            let off = addr.checked_sub(base)?;
            (off + len <= size).then_some((i, off))
        }) else {
            return false;
        };
        if self.irqs.bar_access(bar, off, access.reborrow()) {
            return true;
        }
        let index = bar as u32;
        let done = match access {
            Access::Read(data) => self.f.dev().read(index, off, data),
            Access::Write(data) => self.f.dev().write(index, off, data),
        };
        if let Err(e) = done {
            warn!("BAR{bar} at {off:#x}: {e}");
        }
        true
    }

    fn reset(&mut self) {
        self.irqs.reset(&mut self.f);
        match self.f.dev().reset() {
            Ok(true) => {}
            Ok(false) => warn!("the function cannot be reset alone"),
            Err(e) => warn!("{e}"),
        }
        self.place_bars();
    }
}

/// The first byte and number of bytes that byte enables `be` select.
const fn bytes(be: u8) -> (usize, usize) {
    if be == 0 {
        return (0, 0);
    }
    let at = be.trailing_zeros() as usize;
    (at, 8 - be.leading_zeros() as usize - at)
}

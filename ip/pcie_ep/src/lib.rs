pub mod conformance;

use pcie_sim::Identity;
use pcie_sim::chip::{Chip, ChipIn, ChipOut};
use std::collections::VecDeque;
use std::path::Path;

verilate::include_model!(pcie_ep_tb);

/// Where `pcie_ep` puts its capabilities: PCI Express, MSI-X, then the
/// chip's own from `Identity::caps`.
pub const PCIE_CAP: u16 = 0x40;
pub const MSIX_CAP: u16 = 0x80;
pub const CAPS: u16 = 0x90;
/// With VFs: ARI in every function, SR-IOV in the PF.
pub const ARI_CAP: u16 = 0x100;
pub const SRIOV_CAP: u16 = 0x110;
/// With ATS: in every function, after SR-IOV if there are VFs.
pub const ATS_CAP: u16 = 0x100;
pub const ATS_SRIOV_CAP: u16 = 0x150;
/// The Pending Bit Array, past the MSI-X table in the same page.
pub const MSIX_PBA_OFFSET: u64 = 0x800;

pub const IDENTITY: Identity = Identity {
    vendor_id: 0x1234,
    device_id: 0x0e90,
    revision: 0x02,
    class_code: 0x00ff_0000,
    subsys_vendor_id: 0x1234,
    subsys_id: 0x0001,
    bar0_size: 1 << 16,
    bar2_size: 1 << 16,
    msix_vectors: 4,
    msix_offset: 0xe000,
    total_vfs: 2,
    vf_device_id: 0x0e91,
    ats: true,
    caps: &[0x0008_9809, 0x0001_e000, 0x0008_0009, 0xdead_beef],
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct AppReq {
    pub func: u8,
    pub write: bool,
    pub addr: u16,
    /// 0 for a read, as is `biten`.
    pub data: u32,
    pub biten: u32,
}

impl AppReq {
    const fn sample(m: &PcieEpTb) -> Self {
        let write = m.app_req_is_wr;
        Self {
            func: m.app_fn,
            write,
            addr: m.app_addr,
            data: if write { m.app_wr_data } else { 0 },
            biten: if write { m.app_wr_biten } else { 0 },
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Dma {
    Read {
        addr: u64,
        len: u8,
    },
    /// `be` enables bytes of the first and last DW.
    Write {
        addr: u64,
        data: Vec<u32>,
        be: [u8; 2],
    },
}

#[derive(Debug)]
pub struct App {
    pub mem: Vec<u32>,
    /// BAR2, which answers each access at once.
    pub bar2: Vec<u32>,
    pub latency: u32,
    pub err: bool,
    pub requests: Vec<AppReq>,
    pending: Option<(AppReq, u32)>,
    pub dma: VecDeque<Dma>,
    wdata: VecDeque<u32>,
    /// None for a failed read.
    pub reads: Vec<Option<Vec<u32>>>,
    read: Vec<u32>,
    /// Vectors to request, one a cycle.
    pub msix: VecDeque<u8>,
    /// The function that makes DMA requests and sends `msix`.
    pub func: u8,
    /// `fn_active` as last sampled.
    pub active: u8,
    /// The vectors each function's MSI-X capability offers.
    pub vectors: [u8; 8],
}

impl App {
    /// Answers the endpoint's access to BAR2, if it asks for one.
    fn bar2(&mut self, m: &mut PcieEpTb) -> bool {
        m.mem_ack = m.mem_req;
        m.mem_rd_data = 0;
        if m.mem_req {
            let dw = m.mem_addr as usize / 4;
            if m.mem_we {
                let biten = m.mem_wr_biten;
                self.bar2[dw] = self.bar2[dw] & !biten | m.mem_wr_data & biten;
            } else {
                m.mem_rd_data = self.bar2[dw];
            }
        }
        m.mem_req
    }
}

impl Default for App {
    fn default() -> Self {
        Self {
            mem: vec![0; IDENTITY.bar0_size as usize / 4],
            bar2: vec![0; IDENTITY.bar2_size as usize / 4],
            latency: 0,
            err: false,
            requests: Vec::new(),
            pending: None,
            dma: VecDeque::new(),
            wdata: VecDeque::new(),
            reads: Vec::new(),
            read: Vec::new(),
            msix: VecDeque::new(),
            func: 0,
            active: 0,
            vectors: [IDENTITY.msix_vectors as u8; 8],
        }
    }
}

#[derive(Debug)]
pub struct Ep {
    model: PcieEpTb,
    pub app: App,
}

impl Chip for Ep {
    const IDENTITY: Identity = IDENTITY;

    fn new(trace: Option<&Path>, plusargs: &[&str]) -> Self {
        Self {
            model: PcieEpTb::new(trace, plusargs),
            app: App::default(),
        }
    }

    fn cycle(&mut self, input: &ChipIn) -> ChipOut {
        let m = &mut self.model;
        m.rst_n = input.rst_n;
        m.rx_valid = input.rx_valid;
        m.rx_sop = input.rx_sop;
        m.rx_eop = input.rx_eop;
        m.rx_data = input.rx_data;
        m.tx_ready = input.tx_ready;
        m.app_rd_ack = false;
        m.app_rd_err = false;
        m.app_rd_data = 0;
        m.app_wr_ack = false;
        m.app_wr_err = false;

        let app = &mut self.app;
        if !input.rst_n {
            app.pending = None;
        }
        let dma = app.dma.front();
        m.rq_valid = dma.is_some();
        m.rq_we = matches!(dma, Some(Dma::Write { .. }));
        (m.rq_addr, m.rq_len, [m.rq_first_be, m.rq_last_be]) = match dma {
            Some(Dma::Read { addr, len }) => (addr >> 2, *len, [0; 2]),
            Some(Dma::Write { addr, data, be }) => (addr >> 2, data.len() as u8, *be),
            None => (0, 0, [0; 2]),
        };
        m.rq_fn = app.func;
        m.msix_vectors = (app.vectors.iter().rev()).fold(0, |all, &v| all << 6 | u64::from(v));
        m.msix_fn = app.func;
        m.wd_valid = !app.wdata.is_empty();
        m.wd_data = app.wdata.front().copied().unwrap_or(0);
        let vector = app.msix.pop_front();
        m.msix_req = vector.is_some();
        m.msix_vector = vector.unwrap_or(0);
        m.app_clkreq = !app.wdata.is_empty() || !app.msix.is_empty();
        m.eval();

        app.active = m.fn_active;
        if let Some((req, _)) = app.pending {
            assert!(!m.app_req, "app_req with a request outstanding");
            assert_eq!(AppReq::sample(m), req, "app_* changed before app_ack");
        } else if m.app_req {
            let req = AppReq::sample(m);
            app.requests.push(req);
            app.pending = Some((req, app.latency));
        }
        match app.pending {
            Some((req, 0)) => {
                app.pending = None;
                let dw = usize::from(req.addr / 4);
                if req.write {
                    if !app.err {
                        app.mem[dw] = app.mem[dw] & !req.biten | req.data & req.biten;
                    }
                    m.app_wr_ack = true;
                    m.app_wr_err = app.err;
                } else {
                    m.app_rd_ack = true;
                    m.app_rd_err = app.err;
                    m.app_rd_data = app.mem[dw];
                }
                m.eval();
            }
            Some((req, n)) => app.pending = Some((req, n - 1)),
            None => {}
        }

        if app.bar2(m) {
            m.eval();
        }

        if m.rq_valid
            && m.rq_ready
            && let Some(Dma::Write { data, .. }) = app.dma.pop_front()
        {
            app.wdata.extend(data);
        }
        if m.wd_valid && m.wd_ready {
            app.wdata.pop_front();
        }
        if m.rd_valid {
            if !m.rd_err {
                app.read.push(m.rd_data);
            }
            if m.rd_last {
                let data = std::mem::take(&mut app.read);
                app.reads.push((!m.rd_err).then_some(data));
            }
        }

        let out = ChipOut {
            rx_ready: m.rx_ready,
            tx_valid: m.tx_valid,
            tx_sop: m.tx_sop,
            tx_eop: m.tx_eop,
            tx_data: m.tx_data,
            clkreq: m.clkreq,
            ..Default::default()
        };
        m.tick();
        out
    }

    fn flush_trace(&mut self) {
        self.model.flush_trace();
    }
}

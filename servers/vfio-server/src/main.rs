//! `omega-vfio`: one of the host's PCI functions, bound to vfio-pci, served
//! to a VMM over vfio-user or as the device at the end of a TLP link. Its
//! DMA goes through an iommufd I/O address space holding the guest memory
//! the VMM shares, so over a TLP link the link must be a Unix socket.

mod link;
mod vfio_user;

use anyhow::{Context, Result, bail};
use clap::{ArgGroup, Parser};
use log::{info, warn};
use pci_irq::eventfd_irqs::{self, Kind};
use pcie_link::Addr;
use std::io;
use std::os::fd::BorrowedFd;
use std::path::PathBuf;
use vfio_bindings::bindings::vfio::{VFIO_PCI_MSI_IRQ_INDEX, VFIO_PCI_MSIX_IRQ_INDEX};
use vfio_cdev::{Device, Ioas};

#[derive(Parser)]
#[command(
    about = "Serve a host PCI function, bound to vfio-pci, on a TLP link or over vfio-user",
    version = option_env!("OMEGA_VERSION").unwrap_or("dev"),
    group(ArgGroup::new("listen").required(true).args(["tlp", "vfio_user"]))
)]
struct Args {
    /// The function, as DOMAIN:BUS:DEVICE.FUNCTION
    #[arg(long, value_name = "BDF")]
    device: String,
    /// Serve a TLP link on unix:PATH
    #[arg(long, value_name = "ADDR")]
    tlp: Option<Addr>,
    /// Serve vfio-user on this Unix socket
    #[arg(long, value_name = "PATH")]
    vfio_user: Option<PathBuf>,
}

/// The function, as this server serves it.
#[derive(Debug)]
struct Function(vfio_cdev::Function);

impl Function {
    const fn dev(&self) -> &Device {
        self.0.device()
    }

    const fn ioas(&self) -> &Ioas {
        self.0.ioas()
    }

    /// The DW of configuration space at `reg`; all ones if it cannot be
    /// read.
    fn config_u32(&self, reg: u16) -> u32 {
        self.0.config_u32(reg).unwrap_or_else(|e| {
            warn!("config read at {reg:#x}: {e}");
            !0
        })
    }
}

impl eventfd_irqs::Function for Function {
    fn config_u32(&mut self, reg: u16) -> u32 {
        Self::config_u32(self, reg)
    }

    fn set_irqs(&mut self, kind: Kind, fds: &[BorrowedFd<'_>]) -> io::Result<()> {
        let index = match kind {
            Kind::Msi => VFIO_PCI_MSI_IRQ_INDEX,
            Kind::Msix => VFIO_PCI_MSIX_IRQ_INDEX,
        };
        self.dev().set_irqs(index, fds).map_err(io::Error::other)
    }
}

fn main() -> Result<()> {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let args = Args::parse();
    if let Some(Addr::Tcp(_)) = args.tlp {
        bail!("a host device shares guest memory, which needs a unix: link");
    }
    let sysfs = PathBuf::from("/sys/bus/pci/devices").join(&args.device);
    let f = Function(vfio_cdev::Function::open(&sysfs).context(args.device.clone())?);
    if let Some(addr) = args.tlp {
        let listener = addr.listen().with_context(|| addr.to_string())?;
        info!("{}: listening on {addr}", args.device);
        link::serve(listener.accept().context("accept")?, f)?;
    } else if let Some(socket) = args.vfio_user {
        pcie_link::remove_stale_socket(&socket)?;
        info!("{}: listening on {}", args.device, socket.display());
        vfio_user::serve(&socket, f)?;
    }
    info!("client disconnected");
    Ok(())
}

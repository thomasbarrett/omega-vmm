//! A PCI function bound to vfio-pci, driven from here through its VFIO
//! character device, its DMA translated through an iommufd I/O address
//! space.

use crate::mem::Pages;
use crate::sys::names;
use anyhow::{Context, Result, anyhow};
use iommufd_bindings::iommufd::{
    iommu_ioas_map, iommufd_ioas_map_flags_IOMMU_IOAS_MAP_FIXED_IOVA as FIXED_IOVA,
    iommufd_ioas_map_flags_IOMMU_IOAS_MAP_READABLE as READABLE,
    iommufd_ioas_map_flags_IOMMU_IOAS_MAP_WRITEABLE as WRITEABLE,
};
use iommufd_ioctls::{IommuFd, IommufdIoas};
use std::fs::{File, OpenOptions};
use std::io;
use std::os::fd::AsRawFd;
use std::os::unix::fs::FileExt;
use std::path::Path;
use std::sync::Arc;
use vfio_bindings::bindings::vfio::{
    VFIO_BASE, VFIO_PCI_CONFIG_REGION_INDEX, VFIO_TYPE, vfio_device_attach_iommufd_pt,
    vfio_device_bind_iommufd, vfio_device_detach_iommufd_pt, vfio_region_info,
};
use vmm_sys_util::ioctl::ioctl_with_mut_ref;
use vmm_sys_util::ioctl_io_nr;

ioctl_io_nr!(VFIO_DEVICE_GET_REGION_INFO, VFIO_TYPE.into(), VFIO_BASE + 8);
ioctl_io_nr!(VFIO_DEVICE_BIND_IOMMUFD, VFIO_TYPE.into(), VFIO_BASE + 18);
ioctl_io_nr!(
    VFIO_DEVICE_ATTACH_IOMMUFD_PT,
    VFIO_TYPE.into(),
    VFIO_BASE + 19
);
ioctl_io_nr!(
    VFIO_DEVICE_DETACH_IOMMUFD_PT,
    VFIO_TYPE.into(),
    VFIO_BASE + 20
);

/// An I/O address space.
pub(crate) struct Ioas {
    iommufd: Arc<IommuFd>,
    ioas: IommufdIoas,
}

impl Ioas {
    pub(crate) fn new(iommufd: &Arc<IommuFd>) -> Result<Self> {
        let ioas = IommufdIoas::new(Arc::clone(iommufd))?;
        let iommufd = Arc::clone(iommufd);
        Ok(Self { iommufd, ioas })
    }

    /// Lets a device read and write `pages` at `iova`.
    pub(crate) fn map(&self, iova: u64, pages: &Pages) -> Result<()> {
        let map = iommu_ioas_map {
            size: size_of::<iommu_ioas_map>() as u32,
            flags: FIXED_IOVA | READABLE | WRITEABLE,
            ioas_id: self.ioas.id(),
            user_va: pages.addr(),
            length: pages.len(),
            iova,
            ..Default::default()
        };
        let mapped = self.iommufd.map_iommu_ioas(&map);
        mapped.map_err(|e| anyhow!("map {iova:#x}: {e}"))
    }

    pub(crate) fn unmap(&self, iova: u64, len: u64) -> Result<()> {
        let unmapped = self.ioas.unmap(iova, len);
        unmapped.map_err(|e| anyhow!("unmap {iova:#x}: {e}"))
    }
}

/// A function's VFIO device, bound to an iommufd.
#[derive(Debug)]
pub(crate) struct Vfio {
    file: File,
    config: u64,
    bars: [u64; 6],
}

impl Vfio {
    /// `dev`'s device, once vfio-pci has it.
    pub(crate) fn open(dev: &Path, iommufd: &IommuFd) -> Result<Self> {
        let cdev = names(&dev.join("vfio-dev")).into_iter().next();
        let cdev = cdev.context("no VFIO device")?;
        let path = Path::new("/dev/vfio/devices").join(cdev);
        let file = OpenOptions::new().read(true).write(true).open(&path);
        let file = file.with_context(|| path.display().to_string())?;
        let mut bind = vfio_device_bind_iommufd {
            argsz: size_of::<vfio_device_bind_iommufd>() as u32,
            iommufd: iommufd.as_raw_fd(),
            ..Default::default()
        };
        ioctl(&file, VFIO_DEVICE_BIND_IOMMUFD(), &mut bind).context("bind to iommufd")?;
        let region = |index| -> Result<u64> {
            let mut info = vfio_region_info {
                argsz: size_of::<vfio_region_info>() as u32,
                index,
                ..Default::default()
            };
            ioctl(&file, VFIO_DEVICE_GET_REGION_INFO(), &mut info)?;
            Ok(info.offset)
        };
        let config = region(VFIO_PCI_CONFIG_REGION_INDEX)?;
        let mut bars = [0; 6];
        for (i, bar) in (0..).zip(&mut bars) {
            *bar = region(i)?;
        }
        Ok(Self { file, config, bars })
    }

    /// Puts the device's DMA in `ioas`. Linux 6.8 cannot move a device
    /// from one virtio-iommu domain to another, laying out the new one
    /// before the device has given it its input range, so `detach` first.
    pub(crate) fn attach(&self, ioas: &Ioas) -> Result<()> {
        let mut attach = vfio_device_attach_iommufd_pt {
            argsz: size_of::<vfio_device_attach_iommufd_pt>() as u32,
            pt_id: ioas.ioas.id(),
            ..Default::default()
        };
        let attached = ioctl(&self.file, VFIO_DEVICE_ATTACH_IOMMUFD_PT(), &mut attach);
        attached.context("attach")
    }

    pub(crate) fn detach(&self) -> Result<()> {
        let mut detach = vfio_device_detach_iommufd_pt {
            argsz: size_of::<vfio_device_detach_iommufd_pt>() as u32,
            ..Default::default()
        };
        let detached = ioctl(&self.file, VFIO_DEVICE_DETACH_IOMMUFD_PT(), &mut detach);
        detached.context("detach")
    }

    /// The function's configuration space header and capabilities.
    pub(crate) fn config(&self) -> Result<[u8; 256]> {
        let mut cfg = [0; 256];
        self.file.read_exact_at(&mut cfg, self.config)?;
        Ok(cfg)
    }

    pub(crate) fn set_config(&self, reg: u16, data: &[u8]) -> Result<()> {
        let written = self.file.write_all_at(data, self.config + u64::from(reg));
        written.context("configuration write")
    }

    /// Reads `data.len()` bytes at `at` in BAR `bar`, as one access.
    pub(crate) fn read(&self, bar: u8, at: u64, data: &mut [u8]) -> Result<()> {
        let read = self
            .file
            .read_exact_at(data, self.bars[usize::from(bar)] + at);
        read.with_context(|| format!("BAR{bar} read at {at:#x}"))
    }

    pub(crate) fn write(&self, bar: u8, at: u64, data: &[u8]) -> Result<()> {
        let written = self
            .file
            .write_all_at(data, self.bars[usize::from(bar)] + at);
        written.with_context(|| format!("BAR{bar} write at {at:#x}"))
    }
}

fn ioctl<T>(file: &File, request: libc::c_ulong, arg: &mut T) -> io::Result<()> {
    // SAFETY: `arg` is the struct `request` takes, its size in `argsz`.
    if unsafe { ioctl_with_mut_ref(file, request, arg) } < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

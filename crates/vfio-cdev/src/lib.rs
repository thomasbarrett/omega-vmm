//! A PCI function bound to vfio-pci, through its VFIO character device,
//! with its DMA translated by an iommufd I/O address space. Neither VFIO
//! containers nor groups are used.
//!
//! `Device` and `Ioas` are VFIO and iommufd as the kernel has them;
//! `Function` is a function as a guest gets it: alone in an address space,
//! without its VFs.

#![deny(missing_docs)]

mod function;

pub use function::Function;

use ioctls::{
    VFIO_DEVICE_ATTACH_IOMMUFD_PT, VFIO_DEVICE_BIND_IOMMUFD, VFIO_DEVICE_DETACH_IOMMUFD_PT,
    VFIO_DEVICE_GET_INFO, VFIO_DEVICE_GET_IRQ_INFO, VFIO_DEVICE_GET_REGION_INFO, VFIO_DEVICE_RESET,
    VFIO_DEVICE_SET_IRQS,
};
use iommufd_bindings::iommufd::{
    iommu_ioas_map, iommufd_ioas_map_flags_IOMMU_IOAS_MAP_FIXED_IOVA as FIXED_IOVA,
    iommufd_ioas_map_flags_IOMMU_IOAS_MAP_READABLE as READABLE,
    iommufd_ioas_map_flags_IOMMU_IOAS_MAP_WRITEABLE as WRITEABLE,
};
use iommufd_ioctls::{IommuFd, IommufdError, IommufdIoas};
use std::collections::BTreeMap;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io;
use std::os::fd::{AsFd, AsRawFd, BorrowedFd, RawFd};
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::ptr::NonNull;
use std::sync::{Arc, Mutex};
use vfio_bindings::bindings::vfio::{
    VFIO_DEVICE_FLAGS_RESET, VFIO_IRQ_SET_ACTION_TRIGGER, VFIO_IRQ_SET_DATA_EVENTFD,
    VFIO_IRQ_SET_DATA_NONE, vfio_device_attach_iommufd_pt, vfio_device_bind_iommufd,
    vfio_device_detach_iommufd_pt, vfio_device_info, vfio_irq_info, vfio_irq_set, vfio_region_info,
};
use vmm_sys_util::ioctl::{ioctl, ioctl_with_mut_ref, ioctl_with_ref};
mod ioctls {
    use vfio_bindings::bindings::vfio::{VFIO_BASE, VFIO_TYPE};
    use vmm_sys_util::ioctl_io_nr;

    ioctl_io_nr!(VFIO_DEVICE_GET_INFO, VFIO_TYPE.into(), VFIO_BASE + 7);
    ioctl_io_nr!(VFIO_DEVICE_GET_REGION_INFO, VFIO_TYPE.into(), VFIO_BASE + 8);
    ioctl_io_nr!(VFIO_DEVICE_GET_IRQ_INFO, VFIO_TYPE.into(), VFIO_BASE + 9);
    ioctl_io_nr!(VFIO_DEVICE_SET_IRQS, VFIO_TYPE.into(), VFIO_BASE + 10);
    ioctl_io_nr!(VFIO_DEVICE_RESET, VFIO_TYPE.into(), VFIO_BASE + 11);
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
}

/// What failed, and why.
#[derive(Debug)]
#[non_exhaustive]
pub enum VfioError {
    /// The function at this sysfs path has no VFIO character device:
    /// vfio-pci is not its driver.
    NotBound(PathBuf),
    /// Opening this device node failed.
    Open(PathBuf, io::Error),
    /// The named VFIO ioctl failed.
    Vfio(&'static str, io::Error),
    /// An iommufd operation failed.
    Iommufd(IommufdError),
    /// Mapping a file into this process, to map it for DMA, failed.
    Mmap(io::Error),
    /// Reading or writing region `region` at `offset` failed.
    Access {
        /// The region's VFIO index.
        region: u32,
        /// The offset into the region.
        offset: u64,
        /// Why.
        source: io::Error,
    },
}

impl fmt::Display for VfioError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotBound(dev) => write!(f, "{}: not bound to vfio-pci", dev.display()),
            Self::Open(path, e) => write!(f, "{}: {e}", path.display()),
            Self::Vfio(op, e) => write!(f, "{op}: {e}"),
            Self::Iommufd(e) => e.fmt(f),
            Self::Mmap(e) => write!(f, "mmap: {e}"),
            Self::Access {
                region,
                offset,
                source,
            } => write!(f, "region {region} at {offset:#x}: {source}"),
        }
    }
}

impl std::error::Error for VfioError {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::NotBound(_) => None,
            Self::Open(_, e)
            | Self::Vfio(_, e)
            | Self::Mmap(e)
            | Self::Access { source: e, .. } => Some(e),
            Self::Iommufd(e) => Some(e),
        }
    }
}

impl From<IommufdError> for VfioError {
    fn from(e: IommufdError) -> Self {
        Self::Iommufd(e)
    }
}

/// The result of this crate's operations.
pub type Result<T> = std::result::Result<T, VfioError>;

/// An open `/dev/iommu`.
#[derive(Clone)]
pub struct Iommufd(Arc<IommuFd>);

impl fmt::Debug for Iommufd {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Iommufd({})", self.0.as_raw_fd())
    }
}

impl Iommufd {
    /// Opens `/dev/iommu`.
    pub fn open() -> Result<Self> {
        Ok(Self(Arc::new(IommuFd::new()?)))
    }
}

impl AsRawFd for Iommufd {
    fn as_raw_fd(&self) -> RawFd {
        self.0.as_raw_fd()
    }
}

/// Who may do what through a DMA mapping.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Access {
    /// The device reads memory.
    Read,
    /// The device writes memory.
    Write,
    /// The device reads and writes memory.
    ReadWrite,
}

impl Access {
    const fn flags(self) -> u32 {
        match self {
            Self::Read => READABLE,
            Self::Write => WRITEABLE,
            Self::ReadWrite => READABLE | WRITEABLE,
        }
    }
}

/// An I/O address space: what the devices attached to it reach by DMA.
pub struct Ioas {
    iommufd: Iommufd,
    inner: IommufdIoas,
    /// What `map_file` mapped into this process, by IOVA.
    mmaps: Mutex<BTreeMap<u64, Mmap>>,
}

impl fmt::Debug for Ioas {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Ioas({})", self.inner.id())
    }
}

impl Ioas {
    /// An empty address space.
    pub fn new(iommufd: &Iommufd) -> Result<Self> {
        Ok(Self {
            iommufd: iommufd.clone(),
            inner: IommufdIoas::new(Arc::clone(&iommufd.0))?,
            mmaps: Mutex::default(),
        })
    }

    /// Maps `len` bytes of this process's memory at `addr` to `iova`.
    ///
    /// # Safety
    ///
    /// `addr..addr + len` must stay mapped, and be used only by volatile
    /// accesses or as shared memory, until `unmap` removes it: the device
    /// changes it whenever it likes.
    pub unsafe fn map(&self, iova: u64, addr: *mut u8, len: u64, access: Access) -> Result<()> {
        let map = iommu_ioas_map {
            size: size_of::<iommu_ioas_map>() as u32,
            flags: FIXED_IOVA | access.flags(),
            ioas_id: self.inner.id(),
            user_va: addr as u64,
            length: len,
            iova,
            ..Default::default()
        };
        Ok(self.iommufd.0.map_iommu_ioas(&map)?)
    }

    /// Maps `len` bytes of `file` from `offset` to `iova`, sharing them
    /// with whoever else maps the file.
    pub fn map_file(
        &self,
        iova: u64,
        file: &File,
        offset: u64,
        len: u64,
        access: Access,
    ) -> Result<()> {
        let mmap = Mmap::new(file, offset, len, access)?;
        // SAFETY: the file stays mapped, as shared memory, until `unmap`
        // takes it out of `mmaps`.
        unsafe { self.map(iova, mmap.addr.as_ptr(), len, access)? };
        self.mmaps.lock().unwrap().insert(iova, mmap);
        Ok(())
    }

    /// Unmaps `iova..iova + len`, which must cover whole mappings.
    pub fn unmap(&self, iova: u64, len: u64) -> Result<()> {
        self.inner.unmap(iova, len)?;
        let mut files = self.mmaps.lock().unwrap();
        let end = iova.saturating_add(len);
        files.retain(|&at, _| !(iova..end).contains(&at));
        Ok(())
    }
}

/// A shared mapping of part of a file.
#[derive(Debug)]
struct Mmap {
    addr: NonNull<u8>,
    len: usize,
}

// SAFETY: the mapping is only an address range; nothing aliases it as a
// Rust reference.
unsafe impl Send for Mmap {}

impl Mmap {
    fn new(file: &File, offset: u64, len: u64, access: Access) -> Result<Self> {
        let prot = match access {
            Access::Read => libc::PROT_READ,
            Access::Write | Access::ReadWrite => libc::PROT_READ | libc::PROT_WRITE,
        };
        let len = usize::try_from(len).map_err(|e| VfioError::Mmap(io::Error::other(e)))?;
        let offset =
            libc::off_t::try_from(offset).map_err(|e| VfioError::Mmap(io::Error::other(e)))?;
        // SAFETY: a new shared mapping, at an address the kernel chooses,
        // of a file that the mapping keeps open.
        let addr = unsafe {
            libc::mmap(
                std::ptr::null_mut(),
                len,
                prot,
                libc::MAP_SHARED,
                file.as_raw_fd(),
                offset,
            )
        };
        if addr == libc::MAP_FAILED {
            return Err(VfioError::Mmap(io::Error::last_os_error()));
        }
        let addr =
            NonNull::new(addr.cast()).ok_or_else(|| VfioError::Mmap(io::Error::other("null")))?;
        Ok(Self { addr, len })
    }
}

impl Drop for Mmap {
    fn drop(&mut self) {
        // SAFETY: the mapping `new` made, which nothing uses any more.
        unsafe { libc::munmap(self.addr.as_ptr().cast(), self.len) };
    }
}

/// A region of a device: its configuration space, a BAR, or its ROM.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Region {
    /// Its size in bytes; 0 if the device has no such region.
    pub size: u64,
    /// `VFIO_REGION_INFO_FLAG_*`.
    pub flags: u32,
    offset: u64,
}

/// A PCI function's VFIO device, bound to an iommufd.
#[derive(Debug)]
pub struct Device {
    file: File,
    flags: u32,
    regions: Vec<Region>,
    irqs: Vec<u32>,
}

impl Device {
    /// Opens the device of the function at sysfs path `dev`, such as
    /// `/sys/bus/pci/devices/0000:01:00.0`, and binds it to `iommufd`.
    pub fn open(dev: &Path, iommufd: &Iommufd) -> Result<Self> {
        let cdev = fs::read_dir(dev.join("vfio-dev"))
            .ok()
            .and_then(|mut d| d.next()?.ok())
            .ok_or_else(|| VfioError::NotBound(dev.into()))?;
        let path = Path::new("/dev/vfio/devices").join(cdev.file_name());
        let file = OpenOptions::new().read(true).write(true).open(&path);
        let file = file.map_err(|e| VfioError::Open(path, e))?;
        let mut bind = vfio_device_bind_iommufd {
            argsz: size_of::<vfio_device_bind_iommufd>() as u32,
            iommufd: iommufd.as_raw_fd(),
            ..Default::default()
        };
        vfio(
            &file,
            "bind to iommufd",
            VFIO_DEVICE_BIND_IOMMUFD(),
            &mut bind,
        )?;
        let mut info = vfio_device_info {
            argsz: size_of::<vfio_device_info>() as u32,
            ..Default::default()
        };
        vfio(&file, "get device info", VFIO_DEVICE_GET_INFO(), &mut info)?;
        let regions = (0..info.num_regions)
            .map(|index| {
                let mut r = vfio_region_info {
                    argsz: size_of::<vfio_region_info>() as u32,
                    index,
                    ..Default::default()
                };
                let info = VFIO_DEVICE_GET_REGION_INFO();
                match vfio(&file, "get region info", info, &mut r) {
                    // A region the device lacks, such as VGA's, is EINVAL.
                    Err(VfioError::Vfio(_, e)) if e.raw_os_error() == Some(libc::EINVAL) => {
                        return Ok(Region::default());
                    }
                    result => result?,
                }
                Ok(Region {
                    size: r.size,
                    flags: r.flags,
                    offset: r.offset,
                })
            })
            .collect::<Result<_>>()?;
        let irqs = (0..info.num_irqs)
            .map(|index| {
                let mut i = vfio_irq_info {
                    argsz: size_of::<vfio_irq_info>() as u32,
                    index,
                    ..Default::default()
                };
                vfio(&file, "get IRQ info", VFIO_DEVICE_GET_IRQ_INFO(), &mut i)?;
                Ok(i.count)
            })
            .collect::<Result<_>>()?;
        Ok(Self {
            file,
            flags: info.flags,
            regions,
            irqs,
        })
    }

    /// Puts the device's DMA in `ioas`.
    pub fn attach(&self, ioas: &Ioas) -> Result<()> {
        let mut attach = vfio_device_attach_iommufd_pt {
            argsz: size_of::<vfio_device_attach_iommufd_pt>() as u32,
            pt_id: ioas.inner.id(),
            ..Default::default()
        };
        vfio(
            &self.file,
            "attach",
            VFIO_DEVICE_ATTACH_IOMMUFD_PT(),
            &mut attach,
        )
    }

    /// Takes the device's DMA out of its address space: it reaches nothing.
    pub fn detach(&self) -> Result<()> {
        let mut detach = vfio_device_detach_iommufd_pt {
            argsz: size_of::<vfio_device_detach_iommufd_pt>() as u32,
            ..Default::default()
        };
        vfio(
            &self.file,
            "detach",
            VFIO_DEVICE_DETACH_IOMMUFD_PT(),
            &mut detach,
        )
    }

    /// Region `index`, as `VFIO_PCI_*_REGION_INDEX` numbers them.
    pub fn region(&self, index: u32) -> Region {
        self.regions
            .get(index as usize)
            .copied()
            .unwrap_or_default()
    }

    /// Reads `data.len()` bytes at `offset` in region `index`, as one access.
    pub fn read(&self, index: u32, offset: u64, data: &mut [u8]) -> Result<()> {
        let at = self.at(index, offset)?;
        let read = self.file.read_exact_at(data, at);
        read.map_err(|source| VfioError::Access {
            region: index,
            offset,
            source,
        })
    }

    /// Writes `data` at `offset` in region `index`, as one access.
    pub fn write(&self, index: u32, offset: u64, data: &[u8]) -> Result<()> {
        let at = self.at(index, offset)?;
        let written = self.file.write_all_at(data, at);
        written.map_err(|source| VfioError::Access {
            region: index,
            offset,
            source,
        })
    }

    fn at(&self, index: u32, offset: u64) -> Result<u64> {
        let r = self.region(index);
        if r.size == 0 {
            return Err(VfioError::Access {
                region: index,
                offset,
                source: io::ErrorKind::NotFound.into(),
            });
        }
        Ok(r.offset + offset)
    }

    /// How many interrupts of `index`, as `VFIO_PCI_*_IRQ_INDEX` numbers
    /// them, the device has.
    pub fn irqs(&self, index: u32) -> u32 {
        self.irqs.get(index as usize).copied().unwrap_or(0)
    }

    /// Signals interrupt `n` of `index` on `fds[n]`; none disables them.
    pub fn set_irqs(&self, index: u32, fds: &[BorrowedFd<'_>]) -> Result<()> {
        let n = fds.len();
        let head = size_of::<vfio_irq_set>();
        let words = (head + 4 * n).div_ceil(4);
        let mut buf = vec![0_u32; words];
        let set = vfio_irq_set {
            argsz: (4 * words) as u32,
            flags: VFIO_IRQ_SET_ACTION_TRIGGER
                | if n == 0 {
                    VFIO_IRQ_SET_DATA_NONE
                } else {
                    VFIO_IRQ_SET_DATA_EVENTFD
                },
            index,
            start: 0,
            count: n as u32,
            ..Default::default()
        };
        // SAFETY: `buf` has room for a `vfio_irq_set`, and u32 alignment
        // suits it.
        unsafe { buf.as_mut_ptr().cast::<vfio_irq_set>().write(set) };
        for (word, fd) in buf[head / 4..].iter_mut().zip(fds) {
            *word = fd.as_raw_fd().cast_unsigned();
        }
        // SAFETY: the ioctl reads `argsz` bytes of `buf`.
        let ret = unsafe { ioctl_with_ref(&self.file, VFIO_DEVICE_SET_IRQS(), &buf[0]) };
        check(ret).map_err(|e| VfioError::Vfio("set IRQs", e))
    }

    /// Resets the function, if it can be reset alone; false if it cannot.
    pub fn reset(&self) -> Result<bool> {
        if self.flags & VFIO_DEVICE_FLAGS_RESET == 0 {
            return Ok(false);
        }
        // SAFETY: the ioctl takes no argument.
        let ret = unsafe { ioctl(&self.file, VFIO_DEVICE_RESET()) };
        check(ret).map_err(|e| VfioError::Vfio("reset", e))?;
        Ok(true)
    }
}

impl AsFd for Device {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.file.as_fd()
    }
}

fn vfio<T>(file: &File, op: &'static str, request: libc::c_ulong, arg: &mut T) -> Result<()> {
    // SAFETY: `arg` is the struct `request` takes, its size in `argsz`.
    let ret = unsafe { ioctl_with_mut_ref(file, request, arg) };
    check(ret).map_err(|e| VfioError::Vfio(op, e))
}

fn check(ret: i32) -> io::Result<()> {
    if ret < 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

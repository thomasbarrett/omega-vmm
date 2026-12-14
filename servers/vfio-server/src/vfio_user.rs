//! vfio-user requests, nearly as VFIO takes them: the client keeps the BARs
//! and the MSI-X table, and hands over its interrupt eventfds and guest
//! memory, so they go straight to the device.

use crate::Function;
use anyhow::{Result, anyhow};
use log::debug;
use std::fs::File;
use std::io;
use std::os::fd::AsFd;
use std::path::Path;
use vfio_bindings::bindings::vfio::{
    VFIO_IRQ_INFO_EVENTFD, VFIO_IRQ_SET_ACTION_TRIGGER, VFIO_IRQ_SET_DATA_EVENTFD,
    VFIO_IRQ_SET_DATA_NONE, VFIO_PCI_CONFIG_REGION_INDEX as CONFIG, VFIO_PCI_NUM_IRQS,
    VFIO_PCI_NUM_REGIONS, VFIO_REGION_INFO_FLAG_READ, VFIO_REGION_INFO_FLAG_WRITE,
    vfio_region_info,
};
use vfio_cdev::Access;
use vfio_user::{DmaMapFlags, DmaUnmapFlags, IrqInfo, Server, ServerBackend, ServerRegion};

pub(crate) fn serve(socket: &Path, mut f: Function) -> Result<()> {
    let regions = (0..VFIO_PCI_NUM_REGIONS)
        .map(|index| {
            let r = f.dev().region(index);
            let rw = VFIO_REGION_INFO_FLAG_READ | VFIO_REGION_INFO_FLAG_WRITE;
            ServerRegion {
                region_info: vfio_region_info {
                    argsz: size_of::<vfio_region_info>() as u32,
                    index,
                    size: r.size,
                    flags: r.flags & rw,
                    ..Default::default()
                },
                sparse_areas: Vec::new(),
                mmap_fd: None,
            }
        })
        .collect();
    let irqs = (0..VFIO_PCI_NUM_IRQS)
        .map(|index| {
            let count = f.dev().irqs(index);
            IrqInfo {
                index,
                count,
                flags: if count == 0 { 0 } else { VFIO_IRQ_INFO_EVENTFD },
            }
        })
        .collect();
    let resettable = true;
    let server = Server::new(socket, resettable, irqs, regions)
        .map_err(|e| anyhow!("creating vfio-user server: {e:?}"))?;
    server
        .run(&mut f)
        .map_err(|e| anyhow!("vfio-user server: {e:?}"))
}

impl ServerBackend for Function {
    fn region_read(&mut self, index: u32, offset: u64, data: &mut [u8]) -> io::Result<()> {
        let read = if index == CONFIG {
            self.0.read_config(offset, data)
        } else {
            self.dev().read(index, offset, data)
        };
        read.map_err(io::Error::other)
    }

    fn region_write(&mut self, index: u32, offset: u64, data: &[u8]) -> io::Result<()> {
        self.dev()
            .write(index, offset, data)
            .map_err(io::Error::other)
    }

    fn dma_map(
        &mut self,
        flags: DmaMapFlags,
        offset: u64,
        address: u64,
        size: u64,
        fd: Option<File>,
    ) -> io::Result<()> {
        debug!("dma_map {flags:?} iova {address:#x} size {size:#x} offset {offset:#x}");
        let fd = fd.ok_or_else(|| io::Error::other("DMA without a file descriptor"))?;
        let access = match (
            flags.contains(DmaMapFlags::READ),
            flags.contains(DmaMapFlags::WRITE),
        ) {
            (true, false) => Access::Read,
            (false, true) => Access::Write,
            _ => Access::ReadWrite,
        };
        self.ioas()
            .map_file(address, &fd, offset, size, access)
            .map_err(io::Error::other)
    }

    fn dma_unmap(&mut self, flags: DmaUnmapFlags, address: u64, size: u64) -> io::Result<()> {
        debug!("dma_unmap {flags:?} iova {address:#x} size {size:#x}");
        self.ioas().unmap(address, size).map_err(io::Error::other)
    }

    fn reset(&mut self) -> io::Result<()> {
        self.dev().reset().map_err(io::Error::other)?;
        Ok(())
    }

    fn set_irqs(
        &mut self,
        index: u32,
        flags: u32,
        start: u32,
        count: u32,
        fds: Vec<File>,
    ) -> io::Result<()> {
        debug!("set_irqs index {index} flags {flags:#x} start {start} count {count}");
        let none = VFIO_IRQ_SET_DATA_NONE | VFIO_IRQ_SET_ACTION_TRIGGER;
        let eventfds = VFIO_IRQ_SET_DATA_EVENTFD | VFIO_IRQ_SET_ACTION_TRIGGER;
        let fds = match flags {
            _ if start != 0 => return Err(io::Error::other("set_irqs from a nonzero start")),
            f if f == none && count == 0 => Vec::new(),
            f if f == eventfds && fds.len() == count as usize => {
                fds.iter().map(AsFd::as_fd).collect()
            }
            _ => return Err(io::Error::other(format!("set_irqs flags {flags:#x}"))),
        };
        self.dev().set_irqs(index, &fds).map_err(io::Error::other)
    }
}

use std::fs::File;
use std::io;
use std::os::unix::fs::FileExt;

/// The regions the client mapped for DMA.
#[derive(Debug, Default)]
pub struct Memory {
    regions: Vec<Region>,
}

#[derive(Debug)]
struct Region {
    addr: u64,
    size: u64,
    backing: Backing,
}

#[derive(Debug)]
enum Backing {
    File { file: File, offset: u64 },
    Ram(Vec<u8>),
}

impl Memory {
    pub fn map_file(&mut self, addr: u64, size: u64, file: File, offset: u64) {
        self.insert(addr, size, Backing::File { file, offset });
    }

    pub fn map_ram(&mut self, addr: u64, size: u64) {
        self.insert(addr, size, Backing::Ram(vec![0; size as usize]));
    }

    fn insert(&mut self, addr: u64, size: u64, backing: Backing) {
        self.unmap(addr, size);
        self.regions.push(Region {
            addr,
            size,
            backing,
        });
    }

    /// Removes every region that overlaps [addr, addr + size).
    pub fn unmap(&mut self, addr: u64, size: u64) {
        self.regions
            .retain(|r| r.addr + r.size <= addr || addr + size <= r.addr);
    }

    fn find(&mut self, addr: u64, len: usize) -> io::Result<(&mut Region, u64)> {
        let end = addr.checked_add(len as u64);
        self.regions
            .iter_mut()
            .find(|r| r.addr <= addr && end.is_some_and(|end| end <= r.addr + r.size))
            .map(|r| {
                let at = addr - r.addr;
                (r, at)
            })
            .ok_or_else(|| io::Error::other(format!("{len} bytes at {addr:#x} are not mapped")))
    }

    pub fn read(&mut self, addr: u64, buf: &mut [u8]) -> io::Result<()> {
        let (region, at) = self.find(addr, buf.len())?;
        match &region.backing {
            Backing::File { file, offset } => file.read_exact_at(buf, offset + at),
            Backing::Ram(ram) => {
                buf.copy_from_slice(&ram[at as usize..at as usize + buf.len()]);
                Ok(())
            }
        }
    }

    pub fn write(&mut self, addr: u64, data: &[u8]) -> io::Result<()> {
        let (region, at) = self.find(addr, data.len())?;
        match &mut region.backing {
            Backing::File { file, offset } => file.write_all_at(data, *offset + at),
            Backing::Ram(ram) => {
                ram[at as usize..at as usize + data.len()].copy_from_slice(data);
                Ok(())
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accesses_stay_within_one_region() {
        let mut mem = Memory::default();
        mem.map_ram(0x1000, 0x1000);
        mem.map_ram(0x2000, 0x1000);
        mem.write(0x1ffc, &[1, 2, 3, 4]).unwrap();
        let mut b = [0; 4];
        mem.read(0x1ffc, &mut b).unwrap();
        assert_eq!(b, [1, 2, 3, 4]);
        assert!(mem.read(0x1ffe, &mut b).is_err(), "spans two regions");
        assert!(mem.read(0x3000, &mut b).is_err(), "unmapped");
        mem.unmap(0x1000, 1);
        assert!(mem.read(0x1ffc, &mut b).is_err(), "unmapped region");
        assert!(mem.read(0x2000, &mut b).is_ok());
    }
}

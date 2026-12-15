// Generated from chips/accel0/accel0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.

pub const SIZE: u64 = 0x1c;

pub const IDENTITY: pcie_sim::Identity = pcie_sim::Identity {
    vendor_id: 0x1234,
    device_id: 0xbeef,
    revision: 0x01,
    class_code: 0x12_0000,
    subsys_vendor_id: 0x1234,
    subsys_id: 0xbeef,
    bar0_size: 0x0000_1000,
    bar2_size: 0x0000_0000_0000_0000,
    msix_vectors: 0x00,
    msix_offset: 0x0000_0000,
    total_vfs: 0x0,
    vf_device_id: 0xbeef,
    ats: false,
    caps: &[],
};

/// Identifies the device: ASCII "PCIE".
pub const MAGIC: u64 = 0x00;
pub const MAGIC_RESET: u32 = 0x5043_4945;

pub const VERSION: u64 = 0x04;
pub const VERSION_RESET: u32 = 0x0001_0000;
pub const VERSION_MINOR_SHIFT: u32 = 0;
pub const VERSION_MINOR_MASK: u32 = 0x0000_ffff;
pub const VERSION_MAJOR_SHIFT: u32 = 16;
pub const VERSION_MAJOR_MASK: u32 = 0xffff_0000;

pub const SCRATCH: u64 = 0x08;
pub const SCRATCH_RESET: u32 = 0x0000_0000;

/// Free-running clock counter. In simulation the clock only runs while a transaction is in flight.
pub const CYCLES: u64 = 0x0c;

pub const OP_A: u64 = 0x10;
pub const OP_A_RESET: u32 = 0x0000_0000;

pub const OP_B: u64 = 0x14;
pub const OP_B_RESET: u32 = 0x0000_0000;

pub const SUM: u64 = 0x18;

pub const ID: u16 = 0;
pub const COMMAND: u16 = 1;
pub const CLASS: u16 = 2;
pub const HEADER: u16 = 3;
pub const BAR0: u16 = 4;
pub const BAR5: u16 = 9;
pub const SUBSYS: u16 = 11;
pub const CAP_PTR: u16 = 13;
pub const INTERRUPT: u16 = 15;

pub const PCIE_CAP: u16 = 16;
pub const DEVCAP: u16 = 17;
pub const DEVCTL: u16 = 18;
pub const LINKCAP: u16 = 19;
pub const LINKCTL: u16 = 20;
pub const LINKCAP2: u16 = 27;
pub const LINKCTL2: u16 = 28;
pub const MSIX_CAP: u16 = 32;
pub const MSIX_TABLE: u16 = 33;
pub const MSIX_PBA: u16 = 34;
pub const CAPS: u16 = 36;

pub const EXT: u16 = 64;

pub const CMD_MEM_ENABLE: u32 = 1 << 1;
pub const CMD_BUS_MASTER: u32 = 1 << 2;
pub const MSIX_ENABLE: u32 = 1 << 31;
pub const MSIX_FUNCTION_MASK: u32 = 1 << 30;
/// Offset of the Pending Bit Array from the MSI-X table, in the same page.
pub const MSIX_PBA_OFFSET: u64 = 0x800;
pub const STATUS_CAP_LIST: u32 = 1 << 20;
pub const HEADER_TYPE_MASK: u32 = 0x7f << 16;

pub const CAP_ID_PCIE: u32 = 0x10;
pub const CAP_ID_MSIX: u32 = 0x11;

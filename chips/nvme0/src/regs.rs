// Generated from chips/nvme0/nvme0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.

pub const SIZE: u64 = 0x1020;

pub const IDENTITY: pcie_sim::Identity = pcie_sim::Identity {
    vendor_id: 0x1234,
    device_id: 0x0e01,
    revision: 0x01,
    class_code: 0x01_0802,
    subsys_vendor_id: 0x1234,
    subsys_id: 0x0e01,
    bar0_size: 0x0000_4000,
    bar2_size: 0x0000_0000_0020_0000,
    msix_vectors: 0x04,
    msix_offset: 0x0000_2000,
    total_vfs: 0x2,
    vf_device_id: 0x0e11,
    ats: true,
    caps: &[],
};

/// Doorbells of one queue pair. Cleared while the controller is
/// disabled and when the queue is created.
pub const DB_COUNT: u64 = 4;
pub const DB_STRIDE: u64 = 0x8;

/// Controller Capabilities, low
pub const CAP_LO: u64 = 0x00;
pub const CAP_LO_RESET: u32 = 0x1401_00ff;
/// Maximum Queue Entries Supported, 0-based.
pub const CAP_LO_MQES_SHIFT: u32 = 0;
pub const CAP_LO_MQES_MASK: u32 = 0x0000_ffff;
pub const CAP_LO_CQR_SHIFT: u32 = 16;
pub const CAP_LO_CQR_MASK: u32 = 0x0001_0000;
/// Timeout for CSTS.RDY, in 500 ms units.
pub const CAP_LO_TO_SHIFT: u32 = 24;
pub const CAP_LO_TO_MASK: u32 = 0xff00_0000;

/// Controller Capabilities, high
pub const CAP_HI: u64 = 0x04;
pub const CAP_HI_RESET: u32 = 0x0000_0020;
/// Doorbell Stride: 4 bytes.
pub const CAP_HI_DSTRD_SHIFT: u32 = 0;
pub const CAP_HI_DSTRD_MASK: u32 = 0x0000_000f;
/// Command Sets Supported: NVM.
pub const CAP_HI_CSS_SHIFT: u32 = 5;
pub const CAP_HI_CSS_MASK: u32 = 0x0000_1fe0;
/// Memory Page Size Minimum: 4 KiB.
pub const CAP_HI_MPSMIN_SHIFT: u32 = 16;
pub const CAP_HI_MPSMIN_MASK: u32 = 0x000f_0000;
/// Memory Page Size Maximum: 4 KiB.
pub const CAP_HI_MPSMAX_SHIFT: u32 = 20;
pub const CAP_HI_MPSMAX_MASK: u32 = 0x00f0_0000;

/// Version
pub const VS: u64 = 0x08;
pub const VS_RESET: u32 = 0x0001_0200;
pub const VS_MNR_SHIFT: u32 = 8;
pub const VS_MNR_MASK: u32 = 0x0000_ff00;
pub const VS_MJR_SHIFT: u32 = 16;
pub const VS_MJR_MASK: u32 = 0xffff_0000;

/// Controller Configuration
pub const CC: u64 = 0x14;
pub const CC_RESET: u32 = 0x0000_0000;
pub const CC_EN_SHIFT: u32 = 0;
pub const CC_EN_MASK: u32 = 0x0000_0001;
pub const CC_CSS_SHIFT: u32 = 4;
pub const CC_CSS_MASK: u32 = 0x0000_0070;
pub const CC_MPS_SHIFT: u32 = 7;
pub const CC_MPS_MASK: u32 = 0x0000_0780;
pub const CC_AMS_SHIFT: u32 = 11;
pub const CC_AMS_MASK: u32 = 0x0000_3800;
pub const CC_SHN_SHIFT: u32 = 14;
pub const CC_SHN_MASK: u32 = 0x0000_c000;
pub const CC_IOSQES_SHIFT: u32 = 16;
pub const CC_IOSQES_MASK: u32 = 0x000f_0000;
pub const CC_IOCQES_SHIFT: u32 = 20;
pub const CC_IOCQES_MASK: u32 = 0x00f0_0000;

/// Controller Status
pub const CSTS: u64 = 0x1c;
pub const CSTS_RDY_SHIFT: u32 = 0;
pub const CSTS_RDY_MASK: u32 = 0x0000_0001;
pub const CSTS_CFS_SHIFT: u32 = 1;
pub const CSTS_CFS_MASK: u32 = 0x0000_0002;
pub const CSTS_SHST_SHIFT: u32 = 2;
pub const CSTS_SHST_MASK: u32 = 0x0000_000c;

/// Admin Queue Attributes
pub const AQA: u64 = 0x24;
pub const AQA_RESET: u32 = 0x0000_0000;
/// Admin Submission Queue Size, 0-based.
pub const AQA_ASQS_SHIFT: u32 = 0;
pub const AQA_ASQS_MASK: u32 = 0x0000_0fff;
/// Admin Completion Queue Size, 0-based.
pub const AQA_ACQS_SHIFT: u32 = 16;
pub const AQA_ACQS_MASK: u32 = 0x0fff_0000;

/// Admin Submission Queue Base Address, low
pub const ASQ_LO: u64 = 0x28;
pub const ASQ_LO_RESET: u32 = 0x0000_0000;
pub const ASQ_LO_ASQB_SHIFT: u32 = 12;
pub const ASQ_LO_ASQB_MASK: u32 = 0xffff_f000;

/// Admin Submission Queue Base Address, high
pub const ASQ_HI: u64 = 0x2c;
pub const ASQ_HI_RESET: u32 = 0x0000_0000;

/// Admin Completion Queue Base Address, low
pub const ACQ_LO: u64 = 0x30;
pub const ACQ_LO_RESET: u32 = 0x0000_0000;
pub const ACQ_LO_ACQB_SHIFT: u32 = 12;
pub const ACQ_LO_ACQB_MASK: u32 = 0xffff_f000;

/// Admin Completion Queue Base Address, high
pub const ACQ_HI: u64 = 0x34;
pub const ACQ_HI_RESET: u32 = 0x0000_0000;

/// Controller Memory Buffer Location
pub const CMBLOC: u64 = 0x38;
/// Base Indicator Register: BAR2.
pub const CMBLOC_BIR_SHIFT: u32 = 0;
pub const CMBLOC_BIR_MASK: u32 = 0x0000_0007;
/// Offset into the BAR, in CMBSZ.SZU units.
pub const CMBLOC_OFST_SHIFT: u32 = 12;
pub const CMBLOC_OFST_MASK: u32 = 0xffff_f000;

/// Controller Memory Buffer Size
///
/// 0 for a controller without one.
pub const CMBSZ: u64 = 0x3c;
/// Submission Queue Support.
pub const CMBSZ_SQS_SHIFT: u32 = 0;
pub const CMBSZ_SQS_MASK: u32 = 0x0000_0001;
/// Completion Queue Support.
pub const CMBSZ_CQS_SHIFT: u32 = 1;
pub const CMBSZ_CQS_MASK: u32 = 0x0000_0002;
/// PRP SGL List Support.
pub const CMBSZ_LISTS_SHIFT: u32 = 2;
pub const CMBSZ_LISTS_MASK: u32 = 0x0000_0004;
/// Read Data Support: data of commands that read from the host.
pub const CMBSZ_RDS_SHIFT: u32 = 3;
pub const CMBSZ_RDS_MASK: u32 = 0x0000_0008;
/// Write Data Support: data of commands that write to the host.
pub const CMBSZ_WDS_SHIFT: u32 = 4;
pub const CMBSZ_WDS_MASK: u32 = 0x0000_0010;
/// Size Units: 1 MiB.
pub const CMBSZ_SZU_SHIFT: u32 = 8;
pub const CMBSZ_SZU_MASK: u32 = 0x0000_0f00;
/// Size, in SZU units.
pub const CMBSZ_SZ_SHIFT: u32 = 12;
pub const CMBSZ_SZ_MASK: u32 = 0xffff_f000;

/// Submission Queue Tail Doorbell
pub const DB_SQTDBL: u64 = 0x1000;
pub const DB_SQTDBL_RESET: u32 = 0x0000_0000;
pub const DB_SQTDBL_SQT_SHIFT: u32 = 0;
pub const DB_SQTDBL_SQT_MASK: u32 = 0x0000_ffff;

/// Completion Queue Head Doorbell
pub const DB_CQHDBL: u64 = 0x1004;
pub const DB_CQHDBL_RESET: u32 = 0x0000_0000;
pub const DB_CQHDBL_CQH_SHIFT: u32 = 0;
pub const DB_CQHDBL_CQH_MASK: u32 = 0x0000_ffff;

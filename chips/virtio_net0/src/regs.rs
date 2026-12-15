// Generated from chips/virtio_net0/virtio_net0.rdl by tools/rdlgen.py. Do not edit; run `make regs`.

pub const SIZE: u64 = 0x50;

pub const IDENTITY: pcie_sim::Identity = pcie_sim::Identity {
    vendor_id: 0x1af4,
    device_id: 0x1041,
    revision: 0x01,
    class_code: 0x02_0000,
    subsys_vendor_id: 0x1234,
    subsys_id: 0x1041,
    bar0_size: 0x0000_2000,
    bar2_size: 0x0000_0000_0000_0000,
    msix_vectors: 0x03,
    msix_offset: 0x0000_1000,
    total_vfs: 0x0,
    vf_device_id: 0x1041,
    ats: false,
    caps: &[
        0x0110_a009,
        0x0000_0000,
        0x0000_0000,
        0x0000_0038,
        0x0214_b409,
        0x0000_0000,
        0x0000_0040,
        0x0000_0004,
        0x0000_0000,
        0x0310_c409,
        0x0000_0000,
        0x0000_0044,
        0x0000_0004,
        0x0410_d409,
        0x0000_0000,
        0x0000_0048,
        0x0000_0008,
        0x0514_0009,
        0x0000_0000,
        0x0000_0000,
        0x0000_0000,
        0x0000_0000,
    ],
};

pub const COMMON_DEVICE_FEATURE_SELECT: u64 = 0x00;

pub const COMMON_DEVICE_FEATURE: u64 = 0x04;

pub const COMMON_DRIVER_FEATURE_SELECT: u64 = 0x08;

pub const COMMON_DRIVER_FEATURE: u64 = 0x0c;

pub const COMMON_CONFIG_MSIX_VECTOR: u64 = 0x10;
pub const COMMON_CONFIG_MSIX_VECTOR_VECTOR_SHIFT: u32 = 0;
pub const COMMON_CONFIG_MSIX_VECTOR_VECTOR_MASK: u32 = 0x0000_ffff;
pub const COMMON_CONFIG_MSIX_VECTOR_NUM_QUEUES_SHIFT: u32 = 16;
pub const COMMON_CONFIG_MSIX_VECTOR_NUM_QUEUES_MASK: u32 = 0xffff_0000;

pub const COMMON_DEVICE_STATUS: u64 = 0x14;
pub const COMMON_DEVICE_STATUS_STATUS_SHIFT: u32 = 0;
pub const COMMON_DEVICE_STATUS_STATUS_MASK: u32 = 0x0000_00ff;
pub const COMMON_DEVICE_STATUS_CONFIG_GENERATION_SHIFT: u32 = 8;
pub const COMMON_DEVICE_STATUS_CONFIG_GENERATION_MASK: u32 = 0x0000_ff00;
pub const COMMON_DEVICE_STATUS_QUEUE_SELECT_SHIFT: u32 = 16;
pub const COMMON_DEVICE_STATUS_QUEUE_SELECT_MASK: u32 = 0xffff_0000;

pub const COMMON_QUEUE_SIZE: u64 = 0x18;
pub const COMMON_QUEUE_SIZE_SIZE_SHIFT: u32 = 0;
pub const COMMON_QUEUE_SIZE_SIZE_MASK: u32 = 0x0000_ffff;
pub const COMMON_QUEUE_SIZE_MSIX_VECTOR_SHIFT: u32 = 16;
pub const COMMON_QUEUE_SIZE_MSIX_VECTOR_MASK: u32 = 0xffff_0000;

pub const COMMON_QUEUE_ENABLE: u64 = 0x1c;
pub const COMMON_QUEUE_ENABLE_ENABLE_SHIFT: u32 = 0;
pub const COMMON_QUEUE_ENABLE_ENABLE_MASK: u32 = 0x0000_ffff;
pub const COMMON_QUEUE_ENABLE_NOTIFY_OFF_SHIFT: u32 = 16;
pub const COMMON_QUEUE_ENABLE_NOTIFY_OFF_MASK: u32 = 0xffff_0000;

pub const COMMON_QUEUE_DESC_LO: u64 = 0x20;

pub const COMMON_QUEUE_DESC_HI: u64 = 0x24;

pub const COMMON_QUEUE_DRIVER_LO: u64 = 0x28;

pub const COMMON_QUEUE_DRIVER_HI: u64 = 0x2c;

pub const COMMON_QUEUE_DEVICE_LO: u64 = 0x30;

pub const COMMON_QUEUE_DEVICE_HI: u64 = 0x34;

/// Queue notification
pub const NOTIFY: u64 = 0x40;
pub const NOTIFY_RESET: u32 = 0x0000_0000;
pub const NOTIFY_QUEUE_SHIFT: u32 = 0;
pub const NOTIFY_QUEUE_MASK: u32 = 0x0000_ffff;

/// ISR status
pub const ISR: u64 = 0x44;
pub const ISR_RESET: u32 = 0x0000_0000;
pub const ISR_QUEUE_SHIFT: u32 = 0;
pub const ISR_QUEUE_MASK: u32 = 0x0000_0001;
/// Device configuration change.
pub const ISR_CONFIG_SHIFT: u32 = 1;
pub const ISR_CONFIG_MASK: u32 = 0x0000_0002;

pub const DEVICE_MAC_LO: u64 = 0x48;
pub const DEVICE_MAC_LO_RESET: u32 = 0x0000_0000;

pub const DEVICE_MAC_HI: u64 = 0x4c;
pub const DEVICE_MAC_HI_RESET: u32 = 0x0000_0000;
pub const DEVICE_MAC_HI_MAC_SHIFT: u32 = 0;
pub const DEVICE_MAC_HI_MAC_MASK: u32 = 0x0000_ffff;
pub const DEVICE_MAC_HI_STATUS_SHIFT: u32 = 16;
pub const DEVICE_MAC_HI_STATUS_MASK: u32 = 0xffff_0000;

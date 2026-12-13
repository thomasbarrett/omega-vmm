use crate::{Buf, Driver};
use pcie_bridge::chip::Chip;
use pcie_bridge::testing::{NOWHERE, msix_vectors};
use pcie_spec::virtio::common::{
    CONFIG_GENERATION, CONFIG_MSIX_VECTOR, DEVICE_FEATURE, DEVICE_FEATURE_SELECT, DRIVER_FEATURE,
    DRIVER_FEATURE_SELECT, NUM_QUEUES, QUEUE_DESC, QUEUE_DEVICE, QUEUE_DRIVER, QUEUE_ENABLE,
    QUEUE_MSIX_VECTOR, QUEUE_NOTIFY_OFF, QUEUE_SELECT, QUEUE_SIZE,
};
use pcie_spec::virtio::{ISR_CONFIG, ISR_QUEUE, NO_VECTOR};
use virtio_bindings::virtio_config::{
    VIRTIO_CONFIG_S_ACKNOWLEDGE, VIRTIO_CONFIG_S_DRIVER, VIRTIO_CONFIG_S_DRIVER_OK,
    VIRTIO_CONFIG_S_NEEDS_RESET, VIRTIO_F_VERSION_1,
};
use virtio_bindings::virtio_ring::{
    VRING_AVAIL_F_NO_INTERRUPT, VRING_DESC_F_INDIRECT, VRING_DESC_F_NEXT,
};

#[derive(Debug)]
pub struct Virtio<C: Chip> {
    pub features: u64,
    pub queues: u16,
    pub qsize: u16,
    pub nop_queue: u16,
    /// A request with no effect: its buffers and used length.
    pub nop: fn(&mut Driver<C>) -> (Vec<Buf>, u32),
}

impl<C: Chip> Virtio<C> {
    fn driver(&self) -> Driver<C> {
        Driver::new(self.features)
    }

    fn ready(&self, size: u16) -> Driver<C> {
        let mut d = self.driver();
        d.vqs[usize::from(self.nop_queue)] = d.ring(size);
        d.start();
        d
    }

    fn add_nop(&self, d: &mut Driver<C>) -> (u16, u32) {
        let (bufs, len) = (self.nop)(d);
        (d.add(self.nop_queue, &bufs), len)
    }

    fn assert_nop(&self, d: &mut Driver<C>) {
        let (bufs, len) = (self.nop)(d);
        assert_eq!(d.run(self.nop_queue, &bufs), len);
    }

    fn assert_needs_reset(&self, d: &mut Driver<C>) {
        let q = self.nop_queue;
        d.kick(q);
        assert_ne!(d.status() & VIRTIO_CONFIG_S_NEEDS_RESET, 0, "needs reset");
        assert_eq!(d.rc.take_msis(), [0], "the configuration vector");
        assert_eq!(d.isr(), ISR_CONFIG);
        assert_eq!(d.take_used(q), None);
        d.restart();
        self.assert_nop(d);
    }
}

pub fn common_configuration<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.driver();
    assert_eq!(d.device_features(), chip.features);
    d.set_common(DEVICE_FEATURE_SELECT, 2);
    assert_eq!(d.common(DEVICE_FEATURE), 0, "no third word");
    assert_eq!(d.common(NUM_QUEUES), u64::from(chip.queues));
    for q in 0..chip.queues {
        d.set_common(QUEUE_SELECT, u64::from(q));
        assert_eq!(d.common(QUEUE_SIZE), u64::from(chip.qsize), "queue {q}");
        assert_eq!(d.common(QUEUE_NOTIFY_OFF), 0);
        assert_eq!(d.common(QUEUE_MSIX_VECTOR), u64::from(NO_VECTOR));
        assert_eq!(d.common(QUEUE_ENABLE), 0);
        assert_eq!(d.common(QUEUE_DESC), 0);
    }
    assert_eq!(d.common(CONFIG_GENERATION), 0);
    assert_eq!(d.common(CONFIG_MSIX_VECTOR), u64::from(NO_VECTOR));
    assert_eq!(d.status(), 0);
    assert_eq!(d.isr(), 0);
}

pub fn features_ok_needs_version_1_and_nothing_unoffered<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.driver();
    let unoffered = 1 << (!chip.features).trailing_zeros();
    for (features, ok) in [
        (chip.features, true),
        (1 << VIRTIO_F_VERSION_1, true),
        (chip.features & !(1 << VIRTIO_F_VERSION_1), false),
        (chip.features | unoffered, false),
    ] {
        d.reset();
        d.set_status(VIRTIO_CONFIG_S_ACKNOWLEDGE | VIRTIO_CONFIG_S_DRIVER);
        assert_eq!(d.negotiate(features), ok, "{features:#x}");
        assert_eq!(
            d.status() & (VIRTIO_CONFIG_S_ACKNOWLEDGE | VIRTIO_CONFIG_S_DRIVER),
            VIRTIO_CONFIG_S_ACKNOWLEDGE | VIRTIO_CONFIG_S_DRIVER
        );
        for sel in 0..2 {
            d.set_common(DRIVER_FEATURE_SELECT, sel);
            let half = features >> (32 * sel) & 0xffff_ffff;
            assert_eq!(d.common(DRIVER_FEATURE), half, "read back");
        }
    }
}

pub fn vectors_the_device_lacks_read_no_vector<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.driver();
    let vectors = u64::from(msix_vectors(&mut d.rc));
    d.set_common(QUEUE_SELECT, u64::from(chip.queues - 1));
    for reg in [CONFIG_MSIX_VECTOR, QUEUE_MSIX_VECTOR] {
        d.set_common(reg, vectors - 1);
        assert_eq!(d.common(reg), vectors - 1);
        d.set_common(reg, vectors);
        assert_eq!(d.common(reg), u64::from(NO_VECTOR));
    }
}

pub fn queues_past_the_last_read_zero<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.driver();
    let past = u64::from(chip.queues);
    d.set_common(QUEUE_SELECT, past);
    assert_eq!(d.common(QUEUE_SELECT), past);
    d.set_common(QUEUE_SIZE, 16);
    d.set_common(QUEUE_MSIX_VECTOR, 0);
    d.set_common(QUEUE_ENABLE, 1);
    d.set_common(QUEUE_DESC, 0x1000);
    for reg in [QUEUE_SIZE, QUEUE_MSIX_VECTOR, QUEUE_ENABLE, QUEUE_DESC] {
        assert_eq!(d.common(reg), 0, "{reg:#x}");
    }
    for q in 0..chip.queues {
        d.set_common(QUEUE_SELECT, u64::from(q));
        assert_eq!(d.common(QUEUE_SIZE), u64::from(chip.qsize));
        assert_eq!(d.common(QUEUE_MSIX_VECTOR), u64::from(NO_VECTOR));
        assert_eq!(d.common(QUEUE_DESC), 0);
    }
}

pub fn queue_registers_hold_what_the_driver_writes<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.driver();
    let regs = [QUEUE_DESC, QUEUE_DRIVER, QUEUE_DEVICE];
    let value = |q: u16, i: usize| 0x1111_1111_1111_1111 * (i as u64 + 1) + u64::from(q);
    for q in 0..chip.queues {
        d.set_common(QUEUE_SELECT, u64::from(q));
        d.set_common(QUEUE_SIZE, u64::from(q) + 16);
        for (i, &reg) in regs.iter().enumerate() {
            d.set_common(reg, value(q, i));
        }
    }
    for q in 0..chip.queues {
        d.set_common(QUEUE_SELECT, u64::from(q));
        assert_eq!(d.common(QUEUE_SIZE), u64::from(q) + 16);
        for (i, &reg) in regs.iter().enumerate() {
            assert_eq!(d.common(reg), value(q, i), "queue {q} {reg:#x}");
        }
    }
}

pub fn reset_restores_the_device<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.ready(8);
    chip.assert_nop(&mut d);
    d.set_common(DEVICE_FEATURE_SELECT, 1);
    d.reset();
    assert_eq!(d.common(DEVICE_FEATURE_SELECT), 0);
    assert_eq!(d.common(CONFIG_MSIX_VECTOR), u64::from(NO_VECTOR));
    for q in 0..chip.queues {
        d.set_common(QUEUE_SELECT, u64::from(q));
        assert_eq!(d.common(QUEUE_SIZE), u64::from(chip.qsize));
        assert_eq!(d.common(QUEUE_MSIX_VECTOR), u64::from(NO_VECTOR));
        assert_eq!(d.common(QUEUE_ENABLE), 0);
        assert_eq!(d.common(QUEUE_DESC), 0);
    }
    d.set_status(VIRTIO_CONFIG_S_ACKNOWLEDGE | VIRTIO_CONFIG_S_DRIVER);
    d.set_common(DRIVER_FEATURE_SELECT, 1);
    assert_eq!(d.common(DRIVER_FEATURE), 0);
    d.restart();
    chip.assert_nop(&mut d);
}

pub fn work_waits_for_driver_ok<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.driver();
    d.set_status(VIRTIO_CONFIG_S_ACKNOWLEDGE | VIRTIO_CONFIG_S_DRIVER);
    assert!(d.negotiate(chip.features));
    d.set_queue(q, u32::from(q) + 1);
    let (head, len) = chip.add_nop(&mut d);
    d.kick(q);
    assert_eq!(d.take_used(q), None);
    let status = d.status();
    d.set_status(status | VIRTIO_CONFIG_S_DRIVER_OK);
    assert_eq!(
        d.take_used(q),
        Some((u32::from(head), len)),
        "no kick needed"
    );
}

pub fn one_notification_serves_every_request_and_the_ring_wraps<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.ready(4);
    for round in 0..6 {
        let nops: Vec<(u16, u32)> = (0..3).map(|_| chip.add_nop(&mut d)).collect();
        d.kick(q);
        for &(head, len) in &nops {
            let used = Some((u32::from(head), len));
            assert_eq!(d.take_used(q), used, "round {round}");
        }
        assert_eq!(d.take_used(q), None);
    }
}

pub fn an_avail_ring_two_bytes_off_a_dw<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.driver();
    d.vqs[usize::from(chip.nop_queue)].avail += 2;
    d.start();
    for _ in 0..3 {
        chip.assert_nop(&mut d);
    }
}

pub fn completions_raise_the_queue_vector_unless_suppressed<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.ready(8);
    chip.assert_nop(&mut d);
    assert_eq!(d.rc.take_msis(), [u32::from(q) + 1]);
    assert_eq!(d.isr(), ISR_QUEUE);
    assert_eq!(d.isr(), 0, "read clears");

    d.set_avail_flags(q, VRING_AVAIL_F_NO_INTERRUPT);
    chip.assert_nop(&mut d);
    assert_eq!(d.rc.take_msis(), [0_u32; 0], "no interrupt asked for");
    assert_eq!(d.isr(), 0);

    d.set_avail_flags(q, 0);
    d.set_common(QUEUE_SELECT, u64::from(q));
    d.set_common(QUEUE_MSIX_VECTOR, u64::from(NO_VECTOR));
    chip.assert_nop(&mut d);
    assert_eq!(d.rc.take_msis(), [0_u32; 0], "no vector");
}

pub fn a_head_past_the_queue_needs_reset<C: Chip>(chip: &Virtio<C>) {
    let mut d = chip.ready(8);
    d.publish(chip.nop_queue, 8);
    chip.assert_needs_reset(&mut d);
}

pub fn a_descriptor_loop_needs_reset<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.ready(8);
    let buf = d.buffer(16, false);
    d.set_desc(q, 0, buf, VRING_DESC_F_NEXT, 1);
    d.set_desc(q, 1, buf, VRING_DESC_F_NEXT, 0);
    d.publish(q, 0);
    chip.assert_needs_reset(&mut d);
}

pub fn a_next_past_the_queue_needs_reset<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.ready(8);
    let buf = d.buffer(16, false);
    d.set_desc(q, 0, buf, VRING_DESC_F_NEXT, 8);
    d.publish(q, 0);
    chip.assert_needs_reset(&mut d);
}

pub fn indirect_descriptors_need_reset<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.ready(8);
    let table = d.buffer(32, false);
    d.set_desc(q, 0, table, VRING_DESC_F_INDIRECT, 0);
    d.publish(q, 0);
    chip.assert_needs_reset(&mut d);
}

pub fn a_readable_descriptor_after_a_writable_one_needs_reset<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.ready(8);
    let w = d.buffer(16, true);
    let r = d.buffer(16, false);
    d.add(q, &[w, r]);
    chip.assert_needs_reset(&mut d);
}

pub fn an_unreadable_ring_needs_reset<C: Chip>(chip: &Virtio<C>) {
    let q = chip.nop_queue;
    let mut d = chip.ready(8);
    d.set_common(QUEUE_SELECT, u64::from(q));
    d.set_common(QUEUE_DESC, NOWHERE);
    chip.add_nop(&mut d);
    chip.assert_needs_reset(&mut d);
}

#[macro_export]
macro_rules! virtio_conformance {
    ($chip:expr) => {
        mod virtio_conformance {
            use super::*;

            $crate::virtio_conformance!(@tests $chip;
                common_configuration,
                features_ok_needs_version_1_and_nothing_unoffered,
                vectors_the_device_lacks_read_no_vector,
                queues_past_the_last_read_zero,
                queue_registers_hold_what_the_driver_writes,
                reset_restores_the_device,
                work_waits_for_driver_ok,
                one_notification_serves_every_request_and_the_ring_wraps,
                an_avail_ring_two_bytes_off_a_dw,
                completions_raise_the_queue_vector_unless_suppressed,
                a_head_past_the_queue_needs_reset,
                a_descriptor_loop_needs_reset,
                a_next_past_the_queue_needs_reset,
                indirect_descriptors_need_reset,
                a_readable_descriptor_after_a_writable_one_needs_reset,
                an_unreadable_ring_needs_reset,
            );
        }
    };
    (@tests $chip:expr; $($test:ident,)*) => {
        $(
            #[test]
            fn $test() {
                $crate::conformance::$test(&$chip);
            }
        )*
    };
}

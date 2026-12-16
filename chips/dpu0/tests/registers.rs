use dpu0::{Top, ecpf, regs};
use pci_host::{BAR0, Function, enable_bar0};
use pcie_sim::rc::Port;

/// The host's port and the eSwitch manager's, BAR0 on.
fn ports() -> [Port<Top>; 2] {
    let mut ports: [Port<Top>; 2] = pcie_sim::testing::ports().try_into().unwrap();
    ports.iter_mut().for_each(enable_bar0);
    ports
}

#[test]
fn each_link_has_its_registers() {
    let [mut host, mut ecpf] = ports();
    assert_eq!(host.mem_read(BAR0 + regs::ID, 0xf), regs::ID_RESET);
    assert_eq!(
        ecpf.mem_read(BAR0 + ecpf::regs::ID, 0xf),
        ecpf::regs::ID_RESET
    );

    host.mem_write(BAR0 + regs::SCRATCH, 0xf, 0xcafe);
    ecpf.mem_write(BAR0 + ecpf::regs::SCRATCH, 0xf, 0xf00d);
    assert_eq!(host.mem_read(BAR0 + regs::SCRATCH, 0xf), 0xcafe);
    assert_eq!(ecpf.mem_read(BAR0 + ecpf::regs::SCRATCH, 0xf), 0xf00d);
}

#[test]
fn a_host_reset_leaves_the_eswitch_manager() {
    let [mut host, mut ecpf] = ports();
    host.mem_write(BAR0 + regs::SCRATCH, 0xf, 0xcafe);
    ecpf.mem_write(BAR0 + ecpf::regs::SCRATCH, 0xf, 0xf00d);

    host.rc().reset_link();
    enable_bar0(&mut host);
    assert_eq!(host.mem_read(BAR0 + regs::SCRATCH, 0xf), 0);
    assert_eq!(ecpf.mem_read(BAR0 + ecpf::regs::SCRATCH, 0xf), 0xf00d);

    host.mem_write(BAR0 + regs::SCRATCH, 0xf, 0xcafe);
    ecpf.rc().reset_link();
    enable_bar0(&mut ecpf);
    assert_eq!(ecpf.mem_read(BAR0 + ecpf::regs::SCRATCH, 0xf), 0);
    assert_eq!(host.mem_read(BAR0 + regs::SCRATCH, 0xf), 0xcafe);
}

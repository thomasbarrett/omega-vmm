use virtio_net0::VirtioNet0Top;

pcie_sim::endpoint_conformance!(VirtioNet0Top);
chip_server::conformance!(VirtioNet0Top);

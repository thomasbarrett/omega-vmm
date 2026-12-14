use virtio_blk0::VirtioBlk0Top;

pcie_ep::endpoint_conformance!(VirtioBlk0Top);
chip_server::conformance!(VirtioBlk0Top);

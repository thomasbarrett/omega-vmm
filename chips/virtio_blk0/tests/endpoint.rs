use virtio_blk0::VirtioBlk0Top;

pcie_ep::endpoint_conformance!(VirtioBlk0Top);
vfio_user_chip::vfio_user_conformance!(VirtioBlk0Top);

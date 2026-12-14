use virtio_net0::VirtioNet0Top;

pcie_ep::endpoint_conformance!(VirtioNet0Top);
vfio_user_chip::vfio_user_conformance!(VirtioNet0Top);

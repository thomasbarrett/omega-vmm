"""Generate a chip's constants from its SystemRDL description."""

import argparse
import struct
import sys
from pathlib import Path

from systemrdl import RDLCompiler
from systemrdl.node import AddressableNode, AddrmapNode, FieldNode, Node, RegNode

IDENTITY = {
    "vendor_id": 16,
    "device_id": 16,
    "revision": 8,
    "class_code": 24,
    "subsys_vendor_id": 16,
    "subsys_id": 16,
    "bar0_size": 32,
    "msix_vectors": 6,
    "msix_offset": 32,
}

# Chip capabilities fill config space from CAPS to the end of its first 256 bytes.
CAPS = 0x90
CAPS_DWS = (0x100 - CAPS) // 4
VIRTIO_PCI_CAP_NOTIFY_CFG = 2


def hex_value(value: int, bits: int) -> str:
    return f"{value:#0{2 + (bits + 3) // 4}x}"


def rust_hex(value: int, bits: int = 32) -> str:
    digits = (bits + 3) // 4
    return f"{value:#0{2 + digits + (digits - 1) // 4}_x}"


def identity(top: AddrmapNode) -> dict[str, int]:
    ident = {}
    for name, width in IDENTITY.items():
        value = top.get_property(f"pci_{name}", default=None)
        if not isinstance(value, int):
            sys.exit(f"{top.inst_name}: pci_{name} is not set")
        if value >= 1 << width:
            sys.exit(f"{top.inst_name}: pci_{name} = {value:#x} does not fit in {width} bits")
        ident[name] = value
    size = ident["bar0_size"]
    if size < 0x1000 or size & (size - 1):
        sys.exit(f"{top.inst_name}: pci_bar0_size = {size:#x} is not a power of two >= 4 KiB")
    if top.size > size:
        sys.exit(f"{top.inst_name}: registers ({top.size:#x} bytes) exceed BAR0 ({size:#x})")
    vectors, offset = ident["msix_vectors"], ident["msix_offset"]
    if vectors > 32:
        sys.exit(f"{top.inst_name}: pci_msix_vectors = {vectors} is more than 32")
    if vectors and (offset % 0x1000 or offset + 0x1000 > size or offset < top.size):
        sys.exit(
            f"{top.inst_name}: pci_msix_offset = {offset:#x} is not a 4 KiB page of BAR0 "
            "after the registers"
        )
    if not vectors and offset:
        sys.exit(f"{top.inst_name}: pci_msix_offset is set without pci_msix_vectors")
    for reg in registers(top):
        if reg.get_property("regwidth") != 32:
            sys.exit(f"{reg.get_path()}: only 32-bit registers are supported")
    return ident


def caps(top: AddrmapNode) -> list[int]:
    """A virtio_pci_cap for each node with virtio_pci_cap set, linked in order, as
    config DWs from CAPS. A notify structure that is an array of doorbells has
    their stride as its multiplier."""
    nodes = [
        n
        for n in top.descendants()
        if isinstance(n, AddressableNode) and n.get_property("virtio_pci_cap", default=None)
    ]
    blob = bytearray()
    for i, node in enumerate(nodes):
        cfg_type = node.get_property("virtio_pci_cap")
        multiplier = node.array_stride if node.is_array else 0
        tail = struct.pack("<I", multiplier) if cfg_type == VIRTIO_PCI_CAP_NOTIFY_CFG else b""
        length = 16 + len(tail)
        nxt = CAPS + len(blob) + length if i + 1 < len(nodes) else 0
        head = (0x09, nxt, length, cfg_type, 0, 0)  # vendor-specific, BAR0
        blob += struct.pack("<6B2xII", *head, node.absolute_address, node.total_size) + tail
    if len(blob) > 4 * CAPS_DWS:
        sys.exit(f"{top.inst_name}: capabilities take {len(blob)} bytes, more than {4 * CAPS_DWS}")
    return [int.from_bytes(blob[i : i + 4], "little") for i in range(0, len(blob), 4)]


def doc(node: Node) -> str:
    lines: list[str] = []
    name = node.get_property("name", default=None)
    desc = node.get_property("desc", default=None)
    if name:
        lines.append(name)
    if desc:
        lines += ([""] if lines else []) + [line.strip() for line in desc.strip().splitlines()]
    return "".join(f"/// {line}".rstrip() + "\n" for line in lines)


def reset_value(reg: RegNode) -> int | None:
    value = 0
    for field in reg.fields():
        reset = field.get_property("reset")
        if not isinstance(reset, int):
            return None
        value |= reset << field.low
    return value


def registers(top: AddrmapNode) -> list[RegNode]:
    return [n for n in top.descendants() if isinstance(n, RegNode)]


def const_name(top: AddrmapNode, node: Node) -> str:
    names = []
    while node is not top:
        names.append(node.inst_name)
        node = node.parent
    return "_".join(reversed(names)).upper()


def field_consts(name: str, field: FieldNode) -> str:
    name = f"{name}_{field.inst_name}".upper()
    mask = ((1 << field.width) - 1) << field.low
    return (
        doc(field)
        + f"pub const {name}_SHIFT: u32 = {field.low};\n"
        + f"pub const {name}_MASK: u32 = {rust_hex(mask)};\n"
    )


def rust(top: AddrmapNode, ident: dict[str, int], dws: list[int], header: str) -> str:
    out = [
        f"// {header}\n",
        "\n",
        f"pub const SIZE: u64 = {top.size:#x};\n",
        "\n",
        "pub const IDENTITY: pcie_bridge::Identity = pcie_bridge::Identity {\n",
        *(f"    {name}: {rust_hex(ident[name], bits)},\n" for name, bits in IDENTITY.items()),
        "    caps: &[",
        *(f"\n        {rust_hex(dw)}," for dw in dws),
        "\n    ],\n" if dws else "],\n",
        "};\n",
    ]
    for node in top.descendants():
        if isinstance(node, AddressableNode) and node.is_array:
            name = const_name(top, node)
            out.append("\n" + doc(node))
            out.append(f"pub const {name}_COUNT: u64 = {node.array_dimensions[0]};\n")
            out.append(f"pub const {name}_STRIDE: u64 = {node.array_stride:#x};\n")
    for reg in registers(top):
        name = const_name(top, reg)
        out.append("\n")
        out.append(doc(reg))
        out.append(f"pub const {name}: u64 = {reg.raw_absolute_address:#04x};\n")
        reset = reset_value(reg)
        if reset is not None:
            out.append(f"pub const {name}_RESET: u32 = {rust_hex(reset)};\n")
        for field in reg.fields():
            if field.width < reg.get_property("regwidth"):
                out.append(field_consts(name, field))
    return "".join(out)


def sv(chip: str, ident: dict[str, int], dws: list[int], header: str) -> str:
    caps = "'0"
    if dws:
        entries = "".join(f"        {i}: 32'h{dw:08x},\n" for i, dw in enumerate(dws))
        caps = "'{\n" + entries + "        default: '0\n      }"
    fields = [
        f"vendor_id:        16'h{ident['vendor_id']:04x}",
        f"device_id:        16'h{ident['device_id']:04x}",
        f"revision:         8'h{ident['revision']:02x}",
        f"class_code:       24'h{ident['class_code']:06x}",
        f"subsys_vendor_id: 16'h{ident['subsys_vendor_id']:04x}",
        f"subsys_id:        16'h{ident['subsys_id']:04x}",
        f"bar0_size_log2:   6'd{ident['bar0_size'].bit_length() - 1}",
        f"msix_vectors:     6'd{ident['msix_vectors']}",
        f"msix_offset:      32'h{ident['msix_offset']:08x}",
        f"caps:             {caps}",
    ]
    body = ",\n".join(f"      {f}" for f in fields)
    return (
        f"// {header}\n"
        f"package {chip}_id_pkg;\n"
        "  localparam pcie_ep_pkg::ep_cfg_t PCIE_CFG = '{\n"
        f"{body}\n"
        "  };\n"
        "endpackage\n"
    )


def c(chip: str, ident: dict[str, int], header: str) -> str:
    guard = f"{chip.upper()}_ID_H"
    names = {name: f"{chip.upper()}_PCI_{name.upper()}" for name in IDENTITY}
    width = max(map(len, names.values()))
    defines = "".join(
        f"#define {names[name]:<{width}} {hex_value(ident[name], bits)}\n"
        for name, bits in IDENTITY.items()
    )
    return f"/* {header} */\n#ifndef {guard}\n#define {guard}\n\n{defines}\n#endif /* {guard} */\n"


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("rdl", type=Path, help="the chip's <chip>.rdl")
    ap.add_argument("-I", dest="incdirs", action="append", default=[], help="include directory")
    ap.add_argument("--rust", type=Path, help="register offsets, resets, field masks and IDENTITY")
    ap.add_argument("--sv", type=Path, help="package <chip>_id_pkg with the pcie_ep PCIE_CFG")
    ap.add_argument("--c", type=Path, help="<CHIP>_PCI_* identity defines for the driver")
    args = ap.parse_args()

    rdlc = RDLCompiler()
    rdlc.compile_file(str(args.rdl), incl_search_paths=args.incdirs)
    top = rdlc.elaborate().top
    chip = args.rdl.stem
    ident = identity(top)
    dws = caps(top)
    header = f"Generated from {args.rdl} by tools/rdlgen.py. Do not edit; run `make regs`."

    if args.rust:
        args.rust.write_text(rust(top, ident, dws, header))
    if args.sv:
        args.sv.write_text(sv(chip, ident, dws, header))
    if args.c:
        args.c.write_text(c(chip, ident, header))


if __name__ == "__main__":
    main()

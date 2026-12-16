/* Reserve DRAM for instructions and tohost. Copy test vectors into the
   lower 64 KiB of TCDM, leaving room for scratch and the stack. */
OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
  . = 0x80000000;
  .text : { *(.text.init) *(.text .text.*) }
  . = ALIGN(4096);
  .tohost : { KEEP(*(.tohost)) }
  ASSERT(. < 0x80040000, "code overflow")
  .globals 0x100000 : AT(0x80040000) {
    *(.rodata .rodata.* .srodata .srodata.*)
    *(.data .data.* .sdata .sdata.*)
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(8);
    end_data = .;
  }
  ASSERT(end_data <= 0x110000, "data overflow")
}

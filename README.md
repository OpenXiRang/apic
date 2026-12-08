# apic

x86 interrupt controller suite IP (`RegIf` APB4 slave) selectable between `ioapic`, `pic8259`, and `lapic` modes.

## Features

- `ioapic`: `IOREGSEL`/`IOWIN` indirect `IOAPICID`, `IOAPICVER`, `IOREDTBL[0..sources-1]` lo/hi pairs, mask gating, and `EOI`.
- `pic8259`: 8259A `ICW1..ICW4` initialization FSM, `OCW1` IMR mask, `OCW2` EOI, `OCW3` IRR/ISR readback.
- `lapic`: Local APIC ID/VER/TPR/SVR/EOI and programmable one-shot/periodic LVT timer.

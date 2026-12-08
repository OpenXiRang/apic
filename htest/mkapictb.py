"""apic behavior testbench: verifies ioapic IOREGSEL/IOWIN mask+vector, pic8259 ICW/OCW, and lapic LVT timer."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
sources = int(k.get("sources", 16))
mode = str(k.get("mode", "ioapic"))

txt = f'''package Apic{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Apic::*;

(* synthesize *)
module mkApic{label}Tb(Empty);
  ApicIfc#(8, 32, {sources}) dut <- mkApic(ApicCfg {{ mode: "{mode}" }});
  Reg#(Bit#(12)) cyc <- mkConfigReg(0);
  Reg#(Bool) bad <- mkReg(False);

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 1000) begin $display("TIMEOUT"); $finish(1); end
  endrule

  rule step (cyc >= 2 && cyc[0] == 0);
    Bool failNow = False;
    case (cyc >> 1)
      1: begin
        let x <- dut.regs.access(RegReq {{ addr: 8'hF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata != 32'h0600_0052) begin $display("FAIL arch_id=%08h", x.rdata); failNow = True; end
      end
      2: begin
        if ("{mode}" == "ioapic") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h50, write: True, wdata: 32'h0004, wstrb: 4'hF }});
        end else if ("{mode}" == "pic8259") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h11, wstrb: 4'hF }});
        end else begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'hF0, write: True, wdata: 32'h1FF, wstrb: 4'hF }});
        end
      end
      3: begin
        if ("{mode}" == "ioapic") begin
          if (dut.irq) begin $display("FAIL masked ioapic fired irq"); failNow = True; end
          let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h14, wstrb: 4'hF }});
        end else if ("{mode}" == "pic8259") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h28, wstrb: 4'hF }});
        end else begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'hC0, write: True, wdata: 32'h0000_0030, wstrb: 4'hF }});
        end
      end
      4: begin
        if ("{mode}" == "ioapic") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h0000_0045, wstrb: 4'hF }});
        end else if ("{mode}" == "pic8259") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h01, wstrb: 4'hF }});
        end else begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'hC4, write: True, wdata: 32'd5, wstrb: 4'hF }});
        end
      end
      5: begin
        if ("{mode}" == "pic8259") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h00, wstrb: 4'hF }});
        end
      end
      6: begin
        if ("{mode}" == "pic8259") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h50, write: True, wdata: 32'h08, wstrb: 4'hF }});
        end
      end
      11: begin
        if ("{mode}" == "ioapic") begin
          if (!dut.irq || dut.vec != 8'h45) begin $display("FAIL ioapic vec=%02h irq=%0d", dut.vec, dut.irq); failNow = True; end
        end else if ("{mode}" == "pic8259") begin
          if (!dut.irq || dut.vec != 8'h2B) begin $display("FAIL pic vec=%02h irq=%0d", dut.vec, dut.irq); failNow = True; end
        end else begin
          if (!dut.irq || dut.vec != 8'h30) begin $display("FAIL lapic tmr vec=%02h irq=%0d", dut.vec, dut.irq); failNow = True; end
        end
      end
      12: begin
        if ("{mode}" == "ioapic") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h40, write: True, wdata: 32'h0004, wstrb: 4'hF }});
        end else if ("{mode}" == "pic8259") begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h20, wstrb: 4'hF }});
        end else begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'hB0, write: True, wdata: 32'h0, wstrb: 4'hF }});
        end
      end
      14: begin
        if (dut.irq) begin $display("FAIL EOI did not clear irq"); failNow = True; end
        if (bad || failNow) $finish(1);
        $display("PASS apic");
        $finish(0);
      end
    endcase
    if (failNow) bad <= True;
  endrule
endmodule
endpackage
'''
(out / f"Apic{label}Tb.bsv").write_text(txt, encoding="utf-8")

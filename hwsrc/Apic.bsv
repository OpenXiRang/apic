package Apic;

import Vector::*;
import ConfigReg::*;
import RegIf::*;
import ApicRegs::*;

typedef struct {
  String mode;
} ApicCfg;

interface ApicPins#(numeric type sources);
  (* always_ready, always_enabled, prefix = "" *)
  method Action irqSrc((* port = "irq_in" *) Bit#(sources) v);
endinterface

interface ApicIfc#(numeric type aw, numeric type dw, numeric type sources);
  interface RegIf#(aw, dw) regs;
  interface ApicPins#(sources) pins;
  (* always_ready *) method Bool irq;
  (* always_ready *) method Bit#(8) vec;
endinterface

module mkApic#(ApicCfg cfg)(ApicIfc#(aw, dw, sources))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw),
              Add#(_w0, 8, dw), Add#(_w1, 32, dw), Add#(_s0, sources, 32));

  ApicRegsIfc#(aw, dw) r <- mkApicRegs;

  Integer nSrc = valueOf(sources);
  Bool isIoapic = (cfg.mode == "ioapic");
  Bool isPic    = (cfg.mode == "pic8259");
  Bool isLapic  = (cfg.mode == "lapic");

  Wire#(Bit#(sources)) srcIn <- mkDWire(0);

  // IOAPIC state: all redirection entries start masked (bit 16 = 1)
  Vector#(sources, Reg#(Bit#(32))) redLo <- replicateM(mkConfigReg(32'h0001_0020));
  Vector#(sources, Reg#(Bit#(32))) redHi <- replicateM(mkConfigReg(0));
  Reg#(Bit#(8))  ioIdR     <- mkConfigReg(0);
  Reg#(Bit#(24)) pendR     <- mkConfigReg(0);

  // PIC 8259 state
  Reg#(Bit#(3))  icwStepR  <- mkConfigReg(0);
  Reg#(Bit#(8))  picBaseR  <- mkConfigReg(8'h20);
  Reg#(Bit#(8))  picImrR   <- mkConfigReg(8'hFF);
  Reg#(Bit#(8))  picIrrR   <- mkConfigReg(0);
  Reg#(Bit#(8))  picIsrR   <- mkConfigReg(0);
  Reg#(Bool)     readIsrR  <- mkConfigReg(False);

  // LAPIC state
  Reg#(Bit#(32)) tmrCurrR  <- mkConfigReg(0);
  Reg#(Bit#(1))  tmrIrqR   <- mkConfigReg(0);
  Reg#(Bool)     tmrRunR   <- mkConfigReg(False);
  Reg#(Bool)     lapicEoiP[2]  <- mkCReg(2, False);
  Reg#(Bool)     lapicInitP[2] <- mkCReg(2, False);
  Reg#(Bit#(32)) lapicInitV[2] <- mkCReg(2, 0);

  Bit#(32) src32 = zeroExtend(srcIn);
  Bit#(24) src24 = src32[23:0];
  Bit#(24) ioAll = (pendR | src24);
  Bit#(8)  picAll = picIrrR | src24[7:0];

  Bool outIrq = False;
  Bit#(8) outVec = 0;

  if (isIoapic) begin
    for (Integer i = 0; i < nSrc; i = i + 1) begin
      if (ioAll[i] == 1'b1 && redLo[i][16] == 1'b0 && !outIrq) begin
        outIrq = True;
        outVec = redLo[i][7:0];
      end
    end
  end else if (isPic) begin
    Bit#(8) unmasked = picAll & ~picImrR & ~picIsrR;
    for (Integer i = 0; i < 8; i = i + 1) begin
      Bit#(3) picPin = fromInteger(i);
      if (unmasked[i] == 1'b1 && !outIrq) begin
        outIrq = True;
        outVec = { picBaseR[7:3], picPin };
      end
    end
  end else if (isLapic) begin
    Bit#(8) tVec = r.lapic_lvt_tmr[7:0];
    Bool swEn = (r.lapic_svr[8] == 1'b1);
    Bool tMasked = (r.lapic_lvt_tmr[16] == 1'b1);
    if (swEn && !tMasked && tmrIrqR == 1'b1 && (tVec[7:4] > r.lapic_tpr_tpr[7:4])) begin
      outIrq = True;
      outVec = tVec;
    end
  end

  function Bit#(32) readIoapicWin(Bit#(8) sel);
    if (sel == 8'h00) return { 4'b0, ioIdR, 20'b0 };
    else if (sel == 8'h01) begin
      Bit#(8) maxR = fromInteger(nSrc - 1);
      return { 8'b0, maxR, 8'h00, 8'h11 };
    end else if (sel >= 8'h10) begin
      Bit#(8) off = sel - 8'h10;
      Bit#(5) idx = off[5:1];
      Bit#(32) idx32 = zeroExtend(idx);
      if (idx32 < fromInteger(nSrc))
        return (off[0] == 1'b0) ? redLo[idx] : redHi[idx];
      else return 0;
    end else return 0;
  endfunction

  Bit#(32) winVal = isIoapic ? readIoapicWin(r.reg_sel[7:0])
                  : (isPic ? { 24'b0, (readIsrR ? picIsrR : picAll) } : { r.lapic_id_id, 24'b0 });

  (* no_implicit_conditions, fire_when_enabled *)
  rule drive_regs;
    Bit#(8) md = isIoapic ? 8'h01 : (isPic ? 8'h02 : 8'h03);
    Bit#(16) ns16 = fromInteger(nSrc);
    r.arch_id_in(32'h0600_0052);
    r.cap_in({ 8'b0, md, ns16 });
    r.version_in(32'h0001_0000);
    r.iowin_rd_in(winVal);
    r.lapic_ver_in(32'h0005_0014);
    r.irq_sts_in({ 15'b0, pack(outIrq), outVec, ioAll[7:0] });
    r.lapic_tmr_curr_in(tmrCurrR);
  endrule

  rule step_lapic (isLapic);
    Bool clrIrq = lapicEoiP[0];
    if (clrIrq) lapicEoiP[0] <= False;

    if (lapicInitP[0]) begin
      lapicInitP[0] <= False;
      tmrCurrR <= lapicInitV[0];
      tmrRunR  <= (lapicInitV[0] != 0);
      if (clrIrq) tmrIrqR <= 1'b0;
    end else if (tmrRunR) begin
      if (tmrCurrR <= 1) begin
        tmrIrqR <= 1'b1;
        if (r.lapic_lvt_tmr[17] == 1'b1) begin
          tmrCurrR <= r.lapic_tmr_init;
        end else begin
          tmrCurrR <= 0;
          tmrRunR  <= False;
        end
      end else begin
        tmrCurrR <= tmrCurrR - 1;
        if (clrIrq) tmrIrqR <= 1'b0;
      end
    end else if (clrIrq) begin
      tmrIrqR <= 1'b0;
    end
  endrule

  interface RegIf regs;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) req);
      Bit#(8) a = truncate(req.addr);
      if (req.write) begin
        Bit#(32) v = truncate(req.wdata);
        if (isIoapic) begin
          if (a == 8'h10) begin
            Bit#(8) sel = r.reg_sel[7:0];
            if (sel == 8'h00) ioIdR <= zeroExtend(v[27:24]);
            else if (sel >= 8'h10) begin
              Bit#(8) off = sel - 8'h10;
              Bit#(5) idx = off[5:1];
              Bit#(32) idx32 = zeroExtend(idx);
              if (idx32 < fromInteger(nSrc)) begin
                if (off[0] == 1'b0) redLo[idx] <= v;
                else redHi[idx] <= v;
              end
            end
          end else if (a == 8'h50) begin
            pendR <= pendR | v[23:0];
          end else if (a == 8'h40) begin
            pendR <= pendR & ~v[23:0];
          end
        end else if (isPic) begin
          if (a == 8'h00) begin
            Bit#(8) cmd = v[7:0];
            if (cmd[4] == 1'b1) begin
              icwStepR <= 1;
              picImrR  <= 0;
              picIsrR  <= 0;
            end else if (cmd[3] == 1'b1 && cmd[1] == 1'b1) begin
              readIsrR <= (cmd[0] == 1'b1);
            end else if (cmd[5] == 1'b1) begin
              picIsrR <= 0;
              picIrrR <= 0;
            end
          end else if (a == 8'h10) begin
            Bit#(8) d = v[7:0];
            if (icwStepR == 1) begin picBaseR <= d; icwStepR <= 2; end
            else if (icwStepR == 2) icwStepR <= 0;
            else picImrR <= d;
          end else if (a == 8'h50) begin
            picIrrR <= picIrrR | v[7:0];
          end else if (a == 8'h40) begin
            picIrrR <= picIrrR & ~v[7:0];
          end
        end else if (isLapic) begin
          if (a == 8'hB0 || a == 8'h40) begin
            lapicEoiP[1] <= True;
          end else if (a == 8'hC4) begin
            lapicInitP[1] <= True;
            lapicInitV[1] <= v;
          end
        end
      end
      let rsp <- r.regs.access(req);
      return rsp;
    endmethod
  endinterface
  interface ApicPins pins;
    method Action irqSrc(Bit#(sources) v); srcIn <= v; endmethod
  endinterface
  method Bool irq = outIrq;
  method Bit#(8) vec = outVec;
endmodule

endpackage

// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       tb_debug.v
// Descripción:  Testbench end-to-end JTAG -> DTM -> CDC -> DM -> SoC (TMR+ECC)
// Reloj/Reset:  clk (100 MHz) y jtag_tck (10 MHz) | resetn / jtag_trst_n bajos
// =============================================================================

`timescale 1 ns / 1 ps

module tb_debug;

  localparam [31:0] EXPECTED_IDCODE = 32'h1E20_0001;
  localparam [31:0] EXPECTED_DTMCS = 32'h0000_4071;
  localparam integer W_DMI = 41;  // 7b addr + 32b data + 2b op

  localparam [4:0] IR_IDCODE = 5'h01;
  localparam [4:0] IR_DTMCS = 5'h10;
  localparam [4:0] IR_DMI = 5'h11;

  localparam [1:0] DMI_OP_NOP = 2'b00;
  localparam [1:0] DMI_OP_READ = 2'b01;
  localparam [1:0] DMI_OP_WRITE = 2'b10;

  localparam [6:0] ADDR_DATA0 = 7'h04;
  localparam [6:0] ADDR_DMCONTROL = 7'h10;
  localparam [6:0] ADDR_DMSTATUS = 7'h11;
  localparam [6:0] ADDR_ABSTRACTCS = 7'h16;
  localparam [6:0] ADDR_COMMAND = 7'h17;
  localparam [6:0] ADDR_SBCS = 7'h38;
  localparam [6:0] ADDR_SBADDRESS0 = 7'h39;
  localparam [6:0] ADDR_SBDATA0 = 7'h3C;

  localparam integer CLK_HALF = 5;  // 100 MHz
  localparam integer TCK_HALF = 50;  // 10 MHz

  reg         clk = 1'b0;
  reg         resetn = 1'b0;
  wire        trap;
  wire [14:0] leds;
  wire        ser_tx;
  reg         ser_rx = 1'b1;

  reg         jtag_tck = 1'b0;
  reg         jtag_trst_n = 1'b0;
  reg         jtag_tms = 1'b1;
  reg         jtag_tdi = 1'b0;
  wire        jtag_tdo;

  always #(CLK_HALF) clk = ~clk;

  soc #(
      .IMEM_WORDS    (8192),
      .DMEM_WORDS    (2048),
      .ENABLE_TMR    (1'b1),
      .ENABLE_REG_ECC(1'b1),
      .ENABLE_MEM_ECC(1'b1),
      .ENABLE_DEBUG  (1'b1),
      .FIRMWARE_FILE ("build/firmware.hex")
  ) uut (
      .clk        (clk),
      .resetn     (resetn),
      .trap       (trap),
      .leds       (leds),
      .ser_tx     (ser_tx),
      .ser_rx     (ser_rx),
      .jtag_tck   (jtag_tck),
      .jtag_trst_n(jtag_trst_n),
      .jtag_tms   (jtag_tms),
      .jtag_tdi   (jtag_tdi),
      .jtag_tdo   (jtag_tdo)
  );

  // ---------------------------------------------------------------------------
  // Tareas JTAG / DMI / Abstract / SBA
  // ---------------------------------------------------------------------------
  integer errors = 0;

  task jtag_tick(input in_tms, input in_tdi, output out_tdo);
    begin
      jtag_tms = in_tms;
      jtag_tdi = in_tdi;
      #(TCK_HALF);
      out_tdo  = jtag_tdo;
      jtag_tck = 1'b1;
      #(TCK_HALF);
      jtag_tck = 1'b0;
    end
  endtask

  task jtag_reset_to_idle;
    integer i;
    reg     dummy;
    begin
      for (i = 0; i < 5; i = i + 1) jtag_tick(1'b1, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);
    end
  endtask

  task jtag_write_ir(input [4:0] ir_val);
    integer i;
    reg     dummy;
    begin
      jtag_tick(1'b1, 1'b0, dummy);
      jtag_tick(1'b1, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);
      for (i = 0; i < 5; i = i + 1) jtag_tick((i == 4) ? 1'b1 : 1'b0, ir_val[i], dummy);
      jtag_tick(1'b1, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);
    end
  endtask

  task jtag_rw_dr(input integer nbits, input [W_DMI-1:0] wdata, input integer idle_cycles,
                  output [W_DMI-1:0] rdata);
    integer i;
    reg     bit_out;
    reg     dummy;
    begin
      rdata = {W_DMI{1'b0}};
      jtag_tick(1'b1, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);
      for (i = 0; i < nbits; i = i + 1) begin
        jtag_tick((i == nbits - 1) ? 1'b1 : 1'b0, wdata[i], bit_out);
        rdata[i] = bit_out;
      end
      jtag_tick(1'b1, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);
      for (i = 0; i < idle_cycles; i = i + 1) jtag_tick(1'b0, 1'b0, dummy);
    end
  endtask

  task dmi_write(input [6:0] addr, input [31:0] data);
    reg [W_DMI-1:0] rx;
    begin
      jtag_rw_dr(W_DMI, {addr, data, DMI_OP_WRITE}, 6, rx);
      jtag_rw_dr(W_DMI, {7'h00, 32'h0, DMI_OP_NOP}, 2, rx);
      if (rx[1:0] !== 2'b00) begin
        $display("[FAIL] dmi_write(0x%02h) op=%b", addr, rx[1:0]);
        errors = errors + 1;
      end
    end
  endtask

  task dmi_read(input [6:0] addr, output [31:0] data);
    reg [W_DMI-1:0] rx;
    begin
      jtag_rw_dr(W_DMI, {addr, 32'h0, DMI_OP_READ}, 6, rx);
      jtag_rw_dr(W_DMI, {7'h00, 32'h0, DMI_OP_NOP}, 2, rx);
      if (rx[1:0] !== 2'b00) begin
        $display("[FAIL] dmi_read(0x%02h) op=%b", addr, rx[1:0]);
        errors = errors + 1;
      end
      data = rx[33:2];
    end
  endtask

  task acmd_read(input [15:0] regno, output [31:0] val);
    reg [31:0] st;
    begin
      dmi_write(ADDR_COMMAND, {8'h00, 1'b0, 3'd2, 1'b0, 1'b0, 1'b1, 1'b0, regno});
      dmi_read(ADDR_ABSTRACTCS, st);
      if (st[10:8] !== 3'd0) begin
        $display("[FAIL] acmd_read(0x%04h) cmderr=%0d", regno, st[10:8]);
        errors = errors + 1;
      end
      dmi_read(ADDR_DATA0, val);
    end
  endtask

  task acmd_write(input [15:0] regno, input [31:0] val);
    reg [31:0] st;
    begin
      dmi_write(ADDR_DATA0, val);
      dmi_write(ADDR_COMMAND, {8'h00, 1'b0, 3'd2, 1'b0, 1'b0, 1'b1, 1'b1, regno});
      dmi_read(ADDR_ABSTRACTCS, st);
      if (st[10:8] !== 3'd0) begin
        $display("[FAIL] acmd_write(0x%04h) cmderr=%0d", regno, st[10:8]);
        errors = errors + 1;
      end
    end
  endtask

  task sba_read32(input [31:0] addr, output [31:0] val, output [2:0] err);
    reg [31:0] st;
    begin
      dmi_write(ADDR_SBCS, 32'h0014_0000);  // sbreadonaddr=1, 32b
      dmi_write(ADDR_SBADDRESS0, addr);
      dmi_read(ADDR_SBCS, st);
      err = st[14:12];
      dmi_read(ADDR_SBDATA0, val);
    end
  endtask

  task sba_write32(input [31:0] addr, input [31:0] val);
    reg [31:0] st;
    begin
      dmi_write(ADDR_SBCS, 32'h0004_0000);  // 32b sin autoinc
      dmi_write(ADDR_SBADDRESS0, addr);
      dmi_write(ADDR_SBDATA0, val);
      dmi_read(ADDR_SBCS, st);
      if (st[14:12] !== 3'd0) begin
        $display("[FAIL] sba_write32(0x%08h) sberror=%0d", addr, st[14:12]);
        errors = errors + 1;
      end
    end
  endtask

  task wait_halted;
    integer    t;
    reg [31:0] st;
    begin
      st = 32'h0;
      for (t = 0; t < 40; t = t + 1) begin
        dmi_read(ADDR_DMSTATUS, st);
        if (st[9]) t = 40;
      end
      if (!st[9]) begin
        $display("[FAIL] Timeout esperando allhalted=1 (dmstatus=0x%08h)", st);
        errors = errors + 1;
      end
    end
  endtask

  task check_eq(input [8*34-1:0] label, input [31:0] got, input [31:0] exp);
    begin
      if (got !== exp) begin
        $display("[FAIL] %0s: leido=0x%08h esperado=0x%08h", label, got, exp);
        errors = errors + 1;
      end else begin
        $display("[PASS] %0s = 0x%08h", label, got);
      end
    end
  endtask

  // Inyección XOR de 1 bit físico en DMEM (estándar del proyecto)
  task inject_dmem_seu(input integer word_idx, input [38:0] bit_mask);
    begin
      uut.dmem.u_bram.mem[word_idx] = uut.dmem.u_bram.mem[word_idx] ^ bit_mask;
    end
  endtask

  // ---------------------------------------------------------------------------
  // Secuencia end-to-end por JTAG
  // ---------------------------------------------------------------------------
  reg [W_DMI-1:0] dr_out;
  reg [     31:0] val;
  reg [      2:0] sberr;

  initial begin
    $dumpfile("build/dump.vcd");
    $dumpvars(0, tb_debug);

    // 1. Esperar POR de 63 ciclos del SoC y liberar JTAG
    #40;
    resetn = 1'b1;
    wait (uut.por_resetn === 1'b1);
    #100;
    jtag_trst_n = 1'b1;
    jtag_reset_to_idle();

    // T1: Comprobar IDCODE, DTMCS y hacer reset halt por JTAG
    jtag_write_ir(IR_IDCODE);
    jtag_rw_dr(32, 41'd0, 2, dr_out);
    check_eq("T1a JTAG IDCODE", dr_out[31:0], EXPECTED_IDCODE);

    jtag_write_ir(IR_DTMCS);
    jtag_rw_dr(32, 41'd0, 2, dr_out);
    check_eq("T1b JTAG DTMCS", dr_out[31:0], EXPECTED_DTMCS);

    jtag_write_ir(IR_DMI);
    dmi_write(ADDR_DMCONTROL, 32'h0000_0001);  // dmactive=1
    dmi_write(ADDR_DMCONTROL, 32'h0000_000B);  // setresethaltreq=1 + ndmreset=1
    dmi_write(ADDR_DMCONTROL, 32'h0000_0001);  // soltar ndmreset
    wait_halted();
    acmd_read(16'h07B1, val);
    check_eq("T1c reset halt dpc=0x00", val, 32'h0000_0000);
    acmd_read(16'h07B0, val);
    check_eq("T1d dcsr cause=5 (resethalt)", val, 32'h4000_0143);

    // T2: Simular 'gdb load' cargando 9 instrucciones en IMEM (0x00..0x20) con sbautoincrement
    dmi_write(ADDR_SBCS, 32'h0005_0000);  // 32b + sbautoincrement=1
    dmi_write(ADDR_SBADDRESS0, 32'h0000_0000);
    dmi_write(ADDR_SBDATA0, 32'h0000_8537);  // 0x00: lui  x10, 0x8       (DMEM_BASE=0x8000)
    dmi_write(ADDR_SBDATA0, 32'h0550_0093);  // 0x04: addi x1, x0, 0x55
    dmi_write(ADDR_SBDATA0, 32'h0015_2023);  // 0x08: sw   x1, 0(x10)     (DMEM[0] = 0x55)
    dmi_write(ADDR_SBDATA0, 32'h0005_2103);  // 0x0C: lw   x2, 0(x10)     (objetivo bp0)
    dmi_write(ADDR_SBDATA0, 32'h1000_05b7);  // 0x10: lui  x11, 0x10000   (REG_LEDS)
    dmi_write(ADDR_SBDATA0, 32'h0025_a023);  // 0x14: sw   x2, 0(x11)     (LEDs = x2)
    dmi_write(ADDR_SBDATA0, 32'h0010_0073);  // 0x18: ebreak
    dmi_write(ADDR_SBDATA0, 32'hffdf_f06f);  // 0x1C: jal  x0, -4
    dmi_write(ADDR_SBDATA0, 32'h0010_2023);  // 0x20: sw   x1, 0(x0)      (ilegal W^X para T5)

    sba_read32(32'h0000_0000, val, sberr);
    check_eq("T2a gdb load IMEM[0] ok", val, 32'h0000_8537);
    check_eq("T2b SBA write IMEM sin harv_err", {31'd0, uut.harv_fault_r}, 32'd0);
    check_eq("T2c IMEM ECC SBU=0 tras load", uut.count_ecc_imem_sbu, 32'd0);

    // T3: Breakpoint en 0x0C + bit-flip en DMEM[0x8000] (0x55 -> 0x45) + resume hasta ebreak
    acmd_write(16'h07A0, 32'd0);
    acmd_write(16'h07A2, 32'h0000_000C);  // bp0 = 0x0C (antes de lw x2, 0(x10))
    acmd_write(16'h07A1, 32'h0800_0044);  // dmode=1, m=1, execute=1
    acmd_write(16'h07B0, 32'h0000_8000);  // ebreakm=1, step=0

    dmi_write(ADDR_DMCONTROL, 32'h4000_0001);  // resume
    wait_halted();
    acmd_read(16'h07B1, val);
    check_eq("T3a bp0 parado en 0x0C", val, 32'h0000_000C);

    sba_read32(32'h0000_8000, val, sberr);
    check_eq("T3b DMEM[0x8000] original", val, 32'h0000_0055);
    // Flip bit 4 desde GDB (0x55 ^ 0x10 = 0x45)
    sba_write32(32'h0000_8000, val ^ 32'h0000_0010);

    dmi_write(ADDR_DMCONTROL, 32'h4000_0001);  // resume -> lw lee 0x45 -> LEDs=0x45 -> ebreak
    wait_halted();
    acmd_read(16'h07B1, val);
    check_eq("T3c ebreak parado en 0x18", val, 32'h0000_0018);
    acmd_read(16'h1002, val);
    check_eq("T3d x2 capturo bit-flip 0x45", val, 32'h0000_0045);
    check_eq("T3e LEDs fisicos = 0x0045", {17'd0, leds}, 32'h0000_0045);
    check_eq("T3f trap=0 tras flujo GDB", {31'd0, trap}, 32'd0);

    // T4: SEU físico de 1 bit en DMEM[0] -> SBA dispara ST_SCRUB ECC y lee contador MMIO 0x30000008
    inject_dmem_seu(0, 39'h00_0000_0080);
    sba_read32(32'h0000_8000, val, sberr);
    check_eq("T4a SBA lee DMEM corregido ECC", val, 32'h0000_0045);
    sba_read32(32'h3000_0008, val, sberr);  // MMIO count_ecc_dmem_sbu
    check_eq("T4b MMIO DMEM_SBU = 1 via JTAG", val, 32'd1);

    // T5: Dirección no mapeada en SBA (sberror=2) + W^X intacto si la CPU escribe IMEM
    sba_read32(32'h4000_0000, val, sberr);
    check_eq("T5a SBA dir invalida -> err=2", {29'd0, sberr}, 32'd2);
    dmi_write(ADDR_SBCS, 32'h0004_7000);  // limpiar sberror W1C

    // Desactivar bp0 y hacer que la CPU ejecute 0x20 (sw x1, 0(x0)) -> debe disparar W^X
    acmd_write(16'h07A0, 32'd0);
    acmd_write(16'h07A1, 32'h0000_0000);
    acmd_write(16'h07B1, 32'h0000_0020);
    dmi_write(ADDR_DMCONTROL, 32'h4000_0001);  // resume
    #2000;
    dmi_write(ADDR_DMCONTROL, 32'h8000_0001);  // haltreq para inspeccionar
    wait_halted();
    check_eq("T5b CPU write IMEM -> harv_fault", {31'd0, uut.harv_fault_r}, 32'd1);
    sba_read32(32'h0000_0000, val, sberr);
    check_eq("T5c IMEM[0] intacta tras W^X", val, 32'h0000_8537);

    $display("=====================================================================");
    if (errors == 0) $display("RESULTADO tb_debug (Paso 4B): PASS (0 errores)");
    else $display("RESULTADO tb_debug (Paso 4B): FAIL (%0d errores)", errors);
    $display("=====================================================================");
    $finish;
  end

endmodule

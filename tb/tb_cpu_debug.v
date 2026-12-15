// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       tb_cpu_debug.v
// Descripción:  Testbench de integración picorv32 (TMR+ECC+DEBUG) + hpicorv32_dm
// Reloj/Reset:  clk (100 MHz, período 10 ns) | rst_n (activo bajo)
// =============================================================================

`timescale 1 ns / 1 ps

module tb_cpu_debug;

  localparam [6:0] ADDR_DATA0 = 7'h04;
  localparam [6:0] ADDR_DMCONTROL = 7'h10;
  localparam [6:0] ADDR_DMSTATUS = 7'h11;
  localparam [6:0] ADDR_ABSTRACTCS = 7'h16;
  localparam [6:0] ADDR_COMMAND = 7'h17;

  reg clk = 1'b0;
  always #5 clk = ~clk;

  reg         rst_n = 1'b0;
  reg         dmi_psel = 1'b0;
  reg         dmi_penable = 1'b0;
  reg         dmi_pwrite = 1'b0;
  reg  [ 8:0] dmi_paddr = 9'd0;
  reg  [31:0] dmi_pwdata = 32'h0;
  wire [31:0] dmi_prdata;
  wire        dmi_pready;
  wire        dmi_pslverr;

  // Separación de dominios de reset: ndmreset solo resetea la CPU, nunca el DM
  wire        sys_reset_req;
  wire        sys_resetn = rst_n && !sys_reset_req;

  // Cables DM <-> picorv32
  wire        hart_req_halt;
  wire        hart_req_halt_on_reset;
  wire        hart_req_resume;
  wire        hart_step;
  wire        hart_ebreak_halt;
  wire        hart_halted;
  wire [ 2:0] hart_halt_cause;
  wire        hart_reg_en;
  wire        hart_reg_we;
  wire [ 4:0] hart_reg_addr;
  wire [31:0] hart_reg_wdata;
  wire [31:0] hart_reg_rdata;
  wire        hart_pc_we;
  wire [31:0] hart_pc_wdata;
  wire [31:0] hart_pc_rdata;
  wire bp0_en, bp1_en;
  wire [31:0] bp0_addr, bp1_addr;

  // Bus de memoria simple de la CPU (ROM de 16 palabras con latencia 1 ciclo)
  wire        mem_valid;
  wire        mem_instr;
  reg         mem_ready = 1'b0;
  wire [31:0] mem_addr;
  wire [31:0] mem_wdata;
  wire [ 3:0] mem_wstrb;
  reg  [31:0] mem_rdata = 32'h0;
  wire        cpu_trap;

  hpicorv32_dm u_dm (
      .clk                     (clk),
      .rst_n                   (rst_n),
      .dmi_psel                (dmi_psel),
      .dmi_penable             (dmi_penable),
      .dmi_pwrite              (dmi_pwrite),
      .dmi_paddr               (dmi_paddr),
      .dmi_pwdata              (dmi_pwdata),
      .dmi_prdata              (dmi_prdata),
      .dmi_pready              (dmi_pready),
      .dmi_pslverr             (dmi_pslverr),
      .sys_reset_req_o         (sys_reset_req),
      .sys_reset_done_i        (sys_resetn),
      .hart_req_halt_o         (hart_req_halt),
      .hart_req_halt_on_reset_o(hart_req_halt_on_reset),
      .hart_req_resume_o       (hart_req_resume),
      .hart_step_o             (hart_step),
      .hart_ebreak_halt_o      (hart_ebreak_halt),
      .hart_halted_i           (hart_halted),
      .hart_halt_cause_i       (hart_halt_cause),
      .hart_reg_en_o           (hart_reg_en),
      .hart_reg_we_o           (hart_reg_we),
      .hart_reg_addr_o         (hart_reg_addr),
      .hart_reg_wdata_o        (hart_reg_wdata),
      .hart_reg_rdata_i        (hart_reg_rdata),
      .hart_pc_we_o            (hart_pc_we),
      .hart_pc_wdata_o         (hart_pc_wdata),
      .hart_pc_rdata_i         (hart_pc_rdata),
      .bp0_en_o                (bp0_en),
      .bp0_addr_o              (bp0_addr),
      .bp1_en_o                (bp1_en),
      .bp1_addr_o              (bp1_addr),
      .sbus_valid_o            (),
      .sbus_addr_o             (),
      .sbus_wdata_o            (),
      .sbus_wstrb_o            (),
      .sbus_ready_i            (1'b0),
      .sbus_rdata_i            (32'h0),
      .sbus_err_i              (1'b0)
  );

  picorv32 #(
      .ENABLE_COUNTERS     (1),
      .ENABLE_COUNTERS64   (0),
      .ENABLE_REGS_16_31   (1),
      .ENABLE_REGS_DUALPORT(1),
      .TWO_STAGE_SHIFT     (1),
      .BARREL_SHIFTER      (1),
      .COMPRESSED_ISA      (0),
      .CATCH_MISALIGN      (1),
      .CATCH_ILLINSN       (1),
      .REGS_INIT_ZERO      (1),
      .ENABLE_TMR          (1),
      .ENABLE_ECC          (1),
      .ENABLE_DEBUG        (1)
  ) u_cpu (
      .clk                    (clk),
      .resetn                 (sys_resetn),
      .trap                   (cpu_trap),
      .mem_valid              (mem_valid),
      .mem_instr              (mem_instr),
      .mem_ready              (mem_ready),
      .mem_addr               (mem_addr),
      .mem_wdata              (mem_wdata),
      .mem_wstrb              (mem_wstrb),
      .mem_rdata              (mem_rdata),
      .mem_la_read            (),
      .mem_la_write           (),
      .mem_la_addr            (),
      .mem_la_wdata           (),
      .mem_la_wstrb           (),
      .pcpi_valid             (),
      .pcpi_insn              (),
      .pcpi_rs1               (),
      .pcpi_rs2               (),
      .pcpi_wr                (1'b0),
      .pcpi_rd                (32'h0),
      .pcpi_wait              (1'b0),
      .pcpi_ready             (1'b0),
      .irq                    (32'h0),
      .eoi                    (),
      .trace_valid            (),
      .trace_data             (),
      .bus_harv_err_i         (1'b0),
      .bus_imem_dbe_i         (1'b0),
      .bus_dmem_dbe_i         (1'b0),
      .trap_active_o          (),
      .trap_cause_o           (),
      .trap_epc_o             (),
      .hard_trap_pulse_o      (),
      .hard_trap_force_o      (),
      .dbg_req_halt_i         (hart_req_halt),
      .dbg_req_halt_on_reset_i(hart_req_halt_on_reset),
      .dbg_req_resume_i       (hart_req_resume),
      .dbg_step_i             (hart_step),
      .dbg_ebreak_halt_i      (hart_ebreak_halt),
      .dbg_halted_o           (hart_halted),
      .dbg_halt_cause_o       (hart_halt_cause),
      .dbg_reg_en_i           (hart_reg_en),
      .dbg_reg_we_i           (hart_reg_we),
      .dbg_reg_addr_i         (hart_reg_addr),
      .dbg_reg_wdata_i        (hart_reg_wdata),
      .dbg_reg_rdata_o        (hart_reg_rdata),
      .dbg_pc_we_i            (hart_pc_we),
      .dbg_pc_wdata_i         (hart_pc_wdata),
      .dbg_pc_rdata_o         (hart_pc_rdata),
      .dbg_bp0_en_i           (bp0_en),
      .dbg_bp0_addr_i         (bp0_addr),
      .dbg_bp1_en_i           (bp1_en),
      .dbg_bp1_addr_i         (bp1_addr)
  );

  // ---------------------------------------------------------------------------
  // Mini-programa RV32I en ROM (respuesta síncrona de 1 ciclo como bram_ecc)
  // ---------------------------------------------------------------------------
  reg [31:0] rom [0:15];
  integer    k;

  initial begin
    for (k = 0; k < 16; k = k + 1) rom[k] = 32'h0000_0013;  // nop
    rom[0] = 32'h00a0_0093;  // 0x00: addi x1, x0, 10
    rom[1] = 32'h0140_0113;  // 0x04: addi x2, x0, 20
    rom[2] = 32'h0020_81b3;  // 0x08: add  x3, x1, x2     (x3 = 30)
    rom[3] = 32'h0080_02ef;  // 0x0C: jal  x5, +8       (salta a 0x14, x5 = 0x10)
    rom[4] = 32'h0630_0313;  // 0x10: addi x6, x0, 99   (saltada por jal)
    rom[5] = 32'h0020_8233;  // 0x14: add  x4, x1, x2   (tras DM x1=100 -> x4 = 120)
    rom[6] = 32'h0013_8393;  // 0x18: addi x7, x7, 1    (objetivo bp0)
    rom[7] = 32'h0010_0073;  // 0x1C: ebreak            (parada por dcsr.ebreakm=1)
    rom[8] = 32'h0014_0413;  // 0x20: addi x8, x8, 1    (bucle libre)
    rom[9] = 32'hffdff06f;  // 0x24: jal  x0, -4       (salta a 0x20)
  end

  always @(posedge clk) begin
    if (!sys_resetn) begin
      mem_ready <= 1'b0;
      mem_rdata <= 32'h0;
    end else if (mem_valid && !mem_ready) begin
      mem_ready <= 1'b1;
      mem_rdata <= rom[mem_addr[5:2]];
    end else begin
      mem_ready <= 1'b0;
    end
  end

  // ---------------------------------------------------------------------------
  // Tareas APB-DMI y auxiliares de verificación
  // ---------------------------------------------------------------------------
  integer errors = 0;

  task apb_write(input [6:0] regaddr, input [31:0] wdata);
    begin
      @(negedge clk);
      dmi_psel    = 1'b1;
      dmi_penable = 1'b0;
      dmi_pwrite  = 1'b1;
      dmi_paddr   = {regaddr, 2'b00};
      dmi_pwdata  = wdata;
      @(posedge clk);
      @(negedge clk);
      dmi_penable = 1'b1;
      @(posedge clk);
      @(negedge clk);
      dmi_psel    = 1'b0;
      dmi_penable = 1'b0;
      dmi_pwrite  = 1'b0;
    end
  endtask

  task apb_read(input [6:0] regaddr, output [31:0] rdata);
    begin
      @(negedge clk);
      dmi_psel    = 1'b1;
      dmi_penable = 1'b0;
      dmi_pwrite  = 1'b0;
      dmi_paddr   = {regaddr, 2'b00};
      @(posedge clk);
      @(negedge clk);
      dmi_penable = 1'b1;
      #1;
      rdata = dmi_prdata;
      @(posedge clk);
      @(negedge clk);
      dmi_psel    = 1'b0;
      dmi_penable = 1'b0;
    end
  endtask

  task acmd_read(input [15:0] regno, output [31:0] val);
    reg [31:0] st;
    begin
      apb_write(ADDR_COMMAND, {8'h00, 1'b0, 3'd2, 1'b0, 1'b0, 1'b1, 1'b0, regno});
      repeat (2) @(posedge clk);
      apb_read(ADDR_ABSTRACTCS, st);
      if (st[10:8] !== 3'd0) begin
        $display("[FAIL] acmd_read(0x%04h) cmderr=%0d", regno, st[10:8]);
        errors = errors + 1;
      end
      apb_read(ADDR_DATA0, val);
    end
  endtask

  task acmd_write(input [15:0] regno, input [31:0] val);
    reg [31:0] st;
    begin
      apb_write(ADDR_DATA0, val);
      apb_write(ADDR_COMMAND, {8'h00, 1'b0, 3'd2, 1'b0, 1'b0, 1'b1, 1'b1, regno});
      repeat (2) @(posedge clk);
      apb_read(ADDR_ABSTRACTCS, st);
      if (st[10:8] !== 3'd0) begin
        $display("[FAIL] acmd_write(0x%04h) cmderr=%0d", regno, st[10:8]);
        errors = errors + 1;
      end
    end
  endtask

  task wait_halted;
    integer    t;
    reg [31:0] st;
    begin
      st = 32'h0;
      for (t = 0; t < 200; t = t + 1) begin
        apb_read(ADDR_DMSTATUS, st);
        if (st[9]) t = 200;  // allhalted=1
        else @(posedge clk);
      end
      if (!st[9]) begin
        $display("[FAIL] Timeout esperando allhalted=1 (dmstatus=0x%08h)", st);
        errors = errors + 1;
      end
    end
  endtask

  task step_once;
    begin
      apb_write(ADDR_DMCONTROL, 32'h4000_0001);  // resumereq=1, haltreq=0
      wait_halted();
    end
  endtask

  // Inyección XOR de 1 bit en cpuregs (estándar del proyecto)
  task inject_reg_seu(input [4:0] reg_idx, input [38:0] bit_mask);
    begin
      u_cpu.cpuregs[reg_idx] = u_cpu.cpuregs[reg_idx] ^ bit_mask;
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

  // ---------------------------------------------------------------------------
  // Secuencia de pruebas sobre la CPU real (TMR + ECC + DEBUG)
  // ---------------------------------------------------------------------------
  reg [31:0] val;

  initial begin
    $dumpfile("build/dump.vcd");
    $dumpvars(0, tb_cpu_debug);

    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // T1: Activar DM y ejecutar reset halt (parada en PC=0x00 antes de ejecutar nada)
    apb_write(ADDR_DMCONTROL, 32'h0000_0001);  // dmactive=1
    apb_write(ADDR_DMCONTROL, 32'h0000_000B);  // setresethaltreq=1, ndmreset=1
    repeat (3) @(posedge clk);
    apb_write(ADDR_DMCONTROL, 32'h0000_0001);  // soltar ndmreset
    wait_halted();
    acmd_read(16'h07B1, val);
    check_eq("T1a reset halt dpc=0x00", val, 32'h0000_0000);
    acmd_read(16'h07B0, val);
    check_eq("T1b dcsr cause=5 (resethalt)", val, 32'h4000_0143);
    check_eq("T1c mem_valid=0 en halt", {31'd0, mem_valid}, 32'd0);

    // T2: Single-step de 3 instrucciones (addi x1=10, addi x2=20, add x3=30)
    acmd_write(16'h07B0, 32'h0000_0004);  // dcsr.step=1
    step_once();
    step_once();
    step_once();
    acmd_read(16'h07B1, val);
    check_eq("T2a dpc tras 3 steps (0x0C)", val, 32'h0000_000C);
    acmd_read(16'h1001, val);
    check_eq("T2b x1 = 10", val, 32'd10);
    acmd_read(16'h1002, val);
    check_eq("T2c x2 = 20", val, 32'd20);
    acmd_read(16'h1003, val);
    check_eq("T2d x3 = 30", val, 32'd30);
    acmd_read(16'h07B0, val);
    check_eq("T2e dcsr cause=4 (step)", val, 32'h4000_0107);

    // T3: Single-step sobre jal x5, +8 (0x0C -> 0x14, x5=0x10, x6=0)
    step_once();
    acmd_read(16'h07B1, val);
    check_eq("T3a dpc tras jal (0x14)", val, 32'h0000_0014);
    acmd_read(16'h1005, val);
    check_eq("T3b x5 = 0x10 (link)", val, 32'h0000_0010);
    acmd_read(16'h1006, val);
    check_eq("T3c x6 = 0 (0x10 saltada)", val, 32'd0);

    // T4: Modificar x1=100 desde DM (debe generar ECC Hsiao válido) y ejecutar add x4,x1,x2
    acmd_write(16'h1001, 32'd100);
    step_once();
    acmd_read(16'h1004, val);
    check_eq("T4a x4 = 120 tras DM write x1", val, 32'd120);
    check_eq("T4b 0 SBE en cpuregs", u_cpu.count_ecc_reg_sbu, 32'd0);
    check_eq("T4c 0 DBE en cpuregs", u_cpu.count_ecc_reg_dbu, 32'd0);

    // T5: Inyectar SEU de 1 bit en cpuregs[4] y leer x4 por DM -> corregido sin tocar SBU
    inject_reg_seu(5'd4, 39'h00_0000_0020);
    acmd_read(16'h1004, val);
    check_eq("T5a DM lee x4 corregido ECC", val, 32'd120);
    check_eq("T5b sin efecto observador SBU", u_cpu.count_ecc_reg_sbu, 32'd0);

    // T6: Escribir dpc=0x14 (3 réplicas TMR), poner bp0=0x18 y probar bp0 + ebreak (0x1C)
    acmd_write(16'h07A0, 32'd0);  // tselect=0
    acmd_write(16'h07A2, 32'h0000_0018);  // tdata2 = 0x18
    acmd_write(16'h07A1, 32'h0800_0044);  // dmode=1, m=1, execute=1
    acmd_write(16'h07B0, 32'h0000_8000);  // ebreakm=1, step=0
    acmd_write(16'h07B1, 32'h0000_0014);  // dpc = 0x14
    check_eq("T6a TMR reg_pc_r0=0x14", u_cpu.reg_pc_r0, 32'h0000_0014);
    check_eq("T6b TMR reg_pc_r1=0x14", u_cpu.reg_pc_r1, 32'h0000_0014);
    check_eq("T6c TMR reg_pc_r2=0x14", u_cpu.reg_pc_r2, 32'h0000_0014);
    check_eq("T6d 0 falsos fallos TMR PC", u_cpu.count_tmr_pc, 32'd0);

    // Resume desde 0x14 -> debe parar en bp0 (0x18) con cause=2
    apb_write(ADDR_DMCONTROL, 32'h4000_0001);
    wait_halted();
    acmd_read(16'h07B1, val);
    check_eq("T6e parada en bp0 (0x18)", val, 32'h0000_0018);
    acmd_read(16'h07B0, val);
    check_eq("T6f dcsr cause=2 (trigger)", val, 32'h4000_8083);

    // Resume desde bp0 -> ejecuta 0x18 (x7=1) y para en ebreak (0x1C) sin disparar trap
    apb_write(ADDR_DMCONTROL, 32'h4000_0001);
    wait_halted();
    acmd_read(16'h07B1, val);
    check_eq("T6g parada en ebreak (0x1C)", val, 32'h0000_001C);
    acmd_read(16'h07B0, val);
    check_eq("T6h dcsr cause=1 (ebreak)", val, 32'h4000_8043);
    acmd_read(16'h1007, val);
    check_eq("T6i x7 incrementado a 1", val, 32'd1);
    check_eq("T6j trap=0 tras ebreak dbg", {31'd0, cpu_trap}, 32'd0);

    // T7: Desactivar bp0, saltar a bucle libre (0x20), correr 40 ciclos y parar con haltreq=1
    acmd_write(16'h07A0, 32'd0);
    acmd_write(16'h07A1, 32'h0000_0000);  // desactiva bp0
    acmd_write(16'h07B1, 32'h0000_0020);  // dpc = 0x20
    apb_write(ADDR_DMCONTROL, 32'h4000_0001);  // resume libre
    repeat (40) @(posedge clk);
    apb_write(ADDR_DMCONTROL, 32'h8000_0001);  // haltreq=1
    wait_halted();
    acmd_read(16'h07B0, val);
    check_eq("T7a dcsr cause=3 (haltreq)", val, 32'h4000_80C3);
    acmd_read(16'h1008, val);
    if (val == 32'd0) begin
      $display("[FAIL] T7b x8 no avanzó en ejecución libre (x8=0)");
      errors = errors + 1;
    end else begin
      $display("[PASS] T7b x8 avanzó en ejecución libre (x8=%0d)", val);
    end
    check_eq("T7c mem_valid=0 en halt", {31'd0, mem_valid}, 32'd0);
    check_eq("T7d 0 falsos TMR PC", u_cpu.count_tmr_pc, 32'd0);
    check_eq("T7e 0 falsos TMR CTRL", u_cpu.count_tmr_ctrl, 32'd0);

    $display("=====================================================================");
    if (errors == 0) $display("RESULTADO tb_cpu_debug (Fase 4): PASS (0 errores)");
    else $display("RESULTADO tb_cpu_debug (Fase 4): FAIL (%0d errores)", errors);
    $display("=====================================================================");
    $finish;
  end

endmodule

// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       tb_jtag_dtm.v
// Descripción:  Testbench unitario del JTAG-DTM + puente CDC APB de Hazard3
// Reloj/Reset:  clk (100 MHz) y tck (~7.14 MHz asíncrono) | rst_n / trst_n bajos
// =============================================================================

`timescale 1 ns / 1 ps

module tb_jtag_dtm;

  // Parámetros del DTM (W_PADDR=9 -> ABITS=7 -> registro DMI de 7+32+2 = 41 bits)
  localparam [31:0] EXPECTED_IDCODE = 32'h1E20_0001;
  localparam [31:0] EXPECTED_DTMCS = 32'h0000_4071;  // version=1, abits=7, idle=4
  localparam integer W_PADDR = 9;
  localparam integer ABITS = W_PADDR - 2;
  localparam integer W_DMI = ABITS + 32 + 2;  // 41 bits

  // Instrucciones estándar del registro IR (5 bits) del JTAG-DTM RISC-V
  localparam [4:0] IR_IDCODE = 5'h01;
  localparam [4:0] IR_DTMCS = 5'h10;
  localparam [4:0] IR_DMI = 5'h11;

  // Operaciones DMI (bits [1:0] del registro DR cuando IR = IR_DMI)
  localparam [1:0] DMI_OP_NOP = 2'b00;
  localparam [1:0] DMI_OP_READ = 2'b01;
  localparam [1:0] DMI_OP_WRITE = 2'b10;

  // Semi-períodos: clk = 100 MHz (10 ns), tck = ~7.14 MHz (140 ns, asíncrono)
  localparam integer CLK_HALF = 5;
  localparam integer TCK_HALF = 70;

  // Señales de reloj y reset
  reg                clk = 1'b0;
  reg                rst_n_dmi = 1'b0;
  reg                tck = 1'b0;
  reg                trst_n = 1'b0;
  reg                tms = 1'b1;
  reg                tdi = 1'b0;
  wire               tdo;
  wire               dmihardreset_req;

  // Bus APB-DMI en el dominio de reloj del sistema (clk = 100 MHz)
  wire               dmi_psel;
  wire               dmi_penable;
  wire               dmi_pwrite;
  wire [W_PADDR-1:0] dmi_paddr;
  wire [       31:0] dmi_pwdata;
  wire [       31:0] dmi_prdata;
  wire               dmi_pready;
  wire               dmi_pslverr;

  // Generador de reloj del sistema (100 MHz)
  always #(CLK_HALF) clk = ~clk;

  // Instancia bajo prueba: DTM JTAG estándar + CDC interno (TCK <-> clk)
  hazard3_jtag_dtm #(
      .IDCODE         (EXPECTED_IDCODE),
      .DTMCS_IDLE_HINT(3'd4),
      .W_PADDR        (W_PADDR)
  ) uut (
      .tck             (tck),
      .trst_n          (trst_n),
      .tms             (tms),
      .tdi             (tdi),
      .tdo             (tdo),
      .dmihardreset_req(dmihardreset_req),
      .clk_dmi         (clk),
      .rst_n_dmi       (rst_n_dmi),
      .dmi_psel        (dmi_psel),
      .dmi_penable     (dmi_penable),
      .dmi_pwrite      (dmi_pwrite),
      .dmi_paddr       (dmi_paddr),
      .dmi_pwdata      (dmi_pwdata),
      .dmi_prdata      (dmi_prdata),
      .dmi_pready      (dmi_pready),
      .dmi_pslverr     (dmi_pslverr)
  );

  // ---------------------------------------------------------------------------
  // Esclavo APB-DMI "mock" en el dominio de 100 MHz (sustituirá luego al DM real)
  // ---------------------------------------------------------------------------
  reg [31:0] mock_dm_regs[0:127];
  wire [6:0] dmi_word_addr = dmi_paddr[8:2];
  integer k;

  // Dirección 7'h7F devuelve error APB (pslverr=1) para probar recuperación de error
  assign dmi_pready  = 1'b1;
  assign dmi_pslverr = (dmi_word_addr == 7'h7F);
  assign dmi_prdata  = mock_dm_regs[dmi_word_addr];

  always @(posedge clk or negedge rst_n_dmi) begin
    if (!rst_n_dmi) begin
      for (k = 0; k < 128; k = k + 1) mock_dm_regs[k] <= 32'h0000_0000;
      mock_dm_regs[7'h11] <= 32'h0003_0C82;  // Valor fijo tipo dmstatus para lectura inicial
    end else if (dmi_psel && dmi_penable && dmi_pready && dmi_pwrite && !dmi_pslverr) begin
      mock_dm_regs[dmi_word_addr] <= dmi_pwdata;
    end
  end

  // ---------------------------------------------------------------------------
  // Tareas JTAG de bajo nivel (controlan TMS/TDI/TCK y capturan TDO)
  // ---------------------------------------------------------------------------
  integer errors = 0;

  // Un ciclo completo de TCK:
  // - Fija TMS/TDI antes del flanco de subida
  // - Muestrea TDO justo antes de posedge tck (fue actualizado en negedge previo)
  task jtag_tick(input in_tms, input in_tdi, output out_tdo);
    begin
      tms = in_tms;
      tdi = in_tdi;
      #(TCK_HALF);
      out_tdo = tdo;
      tck = 1'b1;
      #(TCK_HALF);
      tck = 1'b0;
    end
  endtask

  // Lleva el TAP a Test-Logic-Reset (5 ciclos con TMS=1) y luego a Run-Test/Idle
  task jtag_reset_to_idle;
    integer i;
    reg dummy;
    begin
      for (i = 0; i < 5; i = i + 1) jtag_tick(1'b1, 1'b0, dummy);
      jtag_tick(1'b0, 1'b0, dummy);  // -> RUN_TEST_IDLE
    end
  endtask

  // Carga el registro de instrucción IR (5 bits, LSB primero) desde RUN_TEST_IDLE
  task jtag_write_ir(input [4:0] ir_val);
    integer i;
    reg dummy;
    begin
      jtag_tick(1'b1, 1'b0, dummy);  // RUN_IDLE    -> SELECT_DR
      jtag_tick(1'b1, 1'b0, dummy);  // SELECT_DR   -> SELECT_IR
      jtag_tick(1'b0, 1'b0, dummy);  // SELECT_IR   -> CAPTURE_IR
      jtag_tick(1'b0, 1'b0, dummy);  // CAPTURE_IR  -> SHIFT_IR
      for (i = 0; i < 5; i = i + 1)
      jtag_tick((i == 4) ? 1'b1 : 1'b0, ir_val[i], dummy);  // último bit -> EXIT1_IR
      jtag_tick(1'b1, 1'b0, dummy);  // EXIT1_IR    -> UPDATE_IR
      jtag_tick(1'b0, 1'b0, dummy);  // UPDATE_IR   -> RUN_TEST_IDLE
    end
  endtask

  // Desplaza 'nbits' por el registro DR activo (hasta 41 bits) y espera 'idle_cycles'
  task jtag_rw_dr(input integer nbits, input [W_DMI-1:0] wdata, input integer idle_cycles,
                  output [W_DMI-1:0] rdata);
    integer i;
    reg bit_out;
    reg dummy;
    begin
      rdata = {W_DMI{1'b0}};
      jtag_tick(1'b1, 1'b0, dummy);  // RUN_IDLE   -> SELECT_DR
      jtag_tick(1'b0, 1'b0, dummy);  // SELECT_DR  -> CAPTURE_DR
      jtag_tick(1'b0, 1'b0, dummy);  // CAPTURE_DR -> SHIFT_DR (negedge pone bit 0 en TDO)
      for (i = 0; i < nbits; i = i + 1) begin
        jtag_tick((i == nbits - 1) ? 1'b1 : 1'b0, wdata[i], bit_out);
        rdata[i] = bit_out;
      end
      jtag_tick(1'b1, 1'b0, dummy);  // EXIT1_DR   -> UPDATE_DR
      jtag_tick(1'b0, 1'b0, dummy);  // UPDATE_DR  -> RUN_TEST_IDLE (lanza transacción DMI)
      for (i = 0; i < idle_cycles; i = i + 1)
      jtag_tick(1'b0, 1'b0, dummy);  // Ciclos en IDLE para que cruce el CDC
    end
  endtask

  // Helper de alto nivel: escritura DMI (envía WRITE y recoge estado con NOP)
  task dmi_write(input [6:0] addr, input [31:0] data, output [1:0] resp_op);
    reg [W_DMI-1:0] rx;
    begin
      jtag_write_ir(IR_DMI);
      jtag_rw_dr(W_DMI, {addr, data, DMI_OP_WRITE}, 6, rx);
      jtag_rw_dr(W_DMI, {7'h00, 32'h0, DMI_OP_NOP}, 2, rx);
      resp_op = rx[1:0];
    end
  endtask

  // Helper de alto nivel: lectura DMI (envía READ y recoge dato+estado con NOP)
  task dmi_read(input [6:0] addr, output [31:0] data, output [1:0] resp_op);
    reg [W_DMI-1:0] rx;
    begin
      jtag_write_ir(IR_DMI);
      jtag_rw_dr(W_DMI, {addr, 32'h0, DMI_OP_READ}, 6, rx);
      jtag_rw_dr(W_DMI, {7'h00, 32'h0, DMI_OP_NOP}, 2, rx);
      data    = rx[33:2];
      resp_op = rx[1:0];
    end
  endtask

  // ---------------------------------------------------------------------------
  // Secuencia de pruebas
  // ---------------------------------------------------------------------------
  reg [W_DMI-1:0] dr_out;
  reg [     31:0] val;
  reg [      1:0] op_stat;

  initial begin
    $dumpfile("build/dump.vcd");
    $dumpvars(0, tb_jtag_dtm);

    // 1. Liberar ambos resets de forma escalonada
    #35;
    rst_n_dmi = 1'b1;
    #50;
    trst_n = 1'b1;
    jtag_reset_to_idle();

    // Test 1: Leer IDCODE (tras reset el IR ya apunta a IDCODE, pero lo cargamos explícito)
    jtag_write_ir(IR_IDCODE);
    jtag_rw_dr(32, 41'd0, 2, dr_out);
    if (dr_out[31:0] !== EXPECTED_IDCODE) begin
      $display("[FAIL] Test 1 IDCODE: leido=0x%08h esperado=0x%08h", dr_out[31:0], EXPECTED_IDCODE);
      errors = errors + 1;
    end else begin
      $display("[PASS] Test 1 IDCODE = 0x%08h", dr_out[31:0]);
    end

    // Test 2: Leer DTMCS (version=1, abits=7, idle=4 -> 0x0000_4071)
    jtag_write_ir(IR_DTMCS);
    jtag_rw_dr(32, 41'd0, 2, dr_out);
    if (dr_out[31:0] !== EXPECTED_DTMCS) begin
      $display("[FAIL] Test 2 DTMCS: leido=0x%08h esperado=0x%08h", dr_out[31:0], EXPECTED_DTMCS);
      errors = errors + 1;
    end else begin
      $display("[PASS] Test 2 DTMCS  = 0x%08h (v1, abits=7, idle=4)", dr_out[31:0]);
    end

    // Test 3: Leer registro pre-inicializado (0x11) cruzando el CDC TCK -> 100 MHz
    dmi_read(7'h11, val, op_stat);
    if (op_stat !== 2'b00 || val !== 32'h0003_0C82) begin
      $display("[FAIL] Test 3 DMI READ 0x11: val=0x%08h op=%b", val, op_stat);
      errors = errors + 1;
    end else begin
      $display("[PASS] Test 3 DMI READ 0x11 = 0x%08h (op=%b)", val, op_stat);
    end

    // Test 4: Escribir y releer dos registros DMI distintos (0x04 data0 y 0x10 dmcontrol)
    dmi_write(7'h04, 32'hCAFE_BABE, op_stat);
    if (op_stat !== 2'b00) begin
      $display("[FAIL] Test 4a DMI WRITE 0x04: op=%b", op_stat);
      errors = errors + 1;
    end
    dmi_write(7'h10, 32'h8000_0001, op_stat);
    if (op_stat !== 2'b00) begin
      $display("[FAIL] Test 4b DMI WRITE 0x10: op=%b", op_stat);
      errors = errors + 1;
    end

    dmi_read(7'h04, val, op_stat);
    if (op_stat !== 2'b00 || val !== 32'hCAFE_BABE) begin
      $display("[FAIL] Test 4c DMI READ 0x04: val=0x%08h op=%b", val, op_stat);
      errors = errors + 1;
    end else begin
      $display("[PASS] Test 4a DMI R/W 0x04 = 0x%08h", val);
    end

    dmi_read(7'h10, val, op_stat);
    if (op_stat !== 2'b00 || val !== 32'h8000_0001) begin
      $display("[FAIL] Test 4d DMI READ 0x10: val=0x%08h op=%b", val, op_stat);
      errors = errors + 1;
    end else begin
      $display("[PASS] Test 4b DMI R/W 0x10 = 0x%08h", val);
    end

    // Test 5: Error APB (dir 0x7F -> pslverr=1 -> op=2'b10) y limpieza con DTMCS.dmireset (bit 16)
    dmi_read(7'h7F, val, op_stat);
    if (op_stat !== 2'b10) begin
      $display("[FAIL] Test 5a Error sticky DMI: esperado op=10, leido=%b", op_stat);
      errors = errors + 1;
    end else begin
      $display("[PASS] Test 5a Error DMI detectado correctamente (op=%b)", op_stat);
    end

    // Limpiar dmistat escribiendo 1 en bit 16 de DTMCS (dmireset) y verificar nueva lectura OK
    jtag_write_ir(IR_DTMCS);
    jtag_rw_dr(32, 41'h0001_0000, 2, dr_out);
    dmi_read(7'h04, val, op_stat);
    if (op_stat !== 2'b00 || val !== 32'hCAFE_BABE) begin
      $display("[FAIL] Test 5b Recuperación tras dmireset: val=0x%08h op=%b", val, op_stat);
      errors = errors + 1;
    end else begin
      $display("[PASS] Test 5b Recuperación tras DTMCS.dmireset OK (val=0x%08h)", val);
    end

    $display("=====================================================================");
    if (errors == 0) $display("RESULTADO tb_jtag_dtm: PASS (0 errores)");
    else $display("RESULTADO tb_jtag_dtm: FAIL (%0d errores)", errors);
    $display("=====================================================================");
    $finish;
  end

endmodule

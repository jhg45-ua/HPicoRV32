// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       soc.v
// Descripción:  Top-Level del SoC Harvard (IMEM 32 KB R/O, DMEM 8 KB R/W, W^X, ECC, UART y LEDs)
// Reloj/Reset:  clk (flanco subida, 100 MHz) | resetn (activo bajo)
// =============================================================================

`timescale 1 ns / 1 ps

module soc #(
    parameter integer IMEM_WORDS = 8192,  // 32 KB: 0x0000_0000 - 0x0000_7FFF
    parameter integer DMEM_WORDS = 2048,  //  8 KB: 0x0000_8000 - 0x0000_9FFF
    parameter [0:0] ENABLE_TMR = 1'b1,  // TMR 2-de-3 en PC y control de CPU
    parameter [0:0] ENABLE_REG_ECC = 1'b1,  // ECC Hsiao (39,32) en cpuregs
    parameter [0:0] ENABLE_MEM_ECC = ENABLE_REG_ECC,  // ECC Hsiao (39,32) en IMEM y DMEM
    parameter [0:0] ENABLE_DEBUG = 1'b0,  // Debug RISC-V 0.13.2 (0% overhead si 0)
    parameter FIRMWARE_FILE = "build/firmware.hex",
    parameter integer FATAL_MSG_LEN = 32,
    parameter [8*FATAL_MSG_LEN-1:0] FATAL_MSG_PREFIX = "[HPicoRV32 FATAL] "
) (
    input             clk,     // Reloj del sistema a 100 MHz (Nexys A7 pin E3)
    input             resetn,  // Botón externo de reset activo bajo (CPU_RESETN)
    output            trap,    // Trampa de CPU, violación Harvard W^X o DBE ECC -> LED15
    output reg [14:0] leds,    // 15 LEDs de usuario mapeados en 0x1000_0000
    output            ser_tx,  // Línea TX UART hacia el puente USB-UART FTDI
    input             ser_rx   // Línea RX UART desde el puente USB-UART FTDI
`ifdef SIM_JTAG_PORTS
    ,
    input             jtag_tck,
    input             jtag_trst_n,
    input             jtag_tms,
    input             jtag_tdi,
    output            jtag_tdo
`endif
);

  // Power-On Reset (POR): mantiene por_resetn bajo durante 63 ciclos tras soltar resetn
  reg [5:0] reset_cnt = 6'd0;
  wire por_resetn = &reset_cnt;

  always @(posedge clk) begin
    if (!resetn) reset_cnt <= 6'd0;
    else if (!por_resetn) reset_cnt <= reset_cnt + 6'd1;
  end

  // ndmreset (dbg_sys_reset_req) resetea CPU y periféricos, pero NUNCA al DTM/DM
  wire dbg_sys_reset_req;
  wire sys_resetn = por_resetn && !(ENABLE_DEBUG && dbg_sys_reset_req);

  // Interfaz nativa de la CPU (antes del árbitro CPU vs. SBA)
  wire        cpu_mem_valid;
  wire        cpu_mem_instr;
  wire        cpu_mem_ready;
  wire [31:0] cpu_mem_addr;
  wire [31:0] cpu_mem_wdata;
  wire [ 3:0] cpu_mem_wstrb;

  // Interfaz SBA del Debug Module (solo activa cuando ENABLE_DEBUG=1)
  wire        sbus_valid;
  wire [31:0] sbus_addr;
  wire [31:0] sbus_wdata;
  wire [ 3:0] sbus_wstrb;
  wire        sbus_ready;
  wire        sbus_err;
  reg         sbus_err_r;

  // Bus compartido arbitrado hacia IMEM, DMEM y periféricos (conserva nombres mem_*)
  wire        mem_valid;
  wire        mem_instr;
  wire        mem_ready;
  wire [31:0] mem_addr;
  wire [31:0] mem_wdata;
  wire [ 3:0] mem_wstrb;
  wire [31:0] mem_rdata;

  // Árbitro sin ciclos extra entre CPU y SBA (bloquea maestro hasta mem_ready)
  reg bus_busy_r;
  reg bus_owner_sba_r;
  reg last_owner_sba_r;

  wire bus_grant_sba = ENABLE_DEBUG && (
      bus_busy_r ? bus_owner_sba_r :
      (sbus_valid && (!cpu_mem_valid || !last_owner_sba_r))
  );
  wire bus_is_sba = ENABLE_DEBUG && bus_grant_sba;
  wire bus_resp_sba = ENABLE_DEBUG && bus_owner_sba_r;

  always @(posedge clk) begin
    if (!sys_resetn) begin
      bus_busy_r       <= 1'b0;
      bus_owner_sba_r  <= 1'b0;
      last_owner_sba_r <= 1'b0;
    end else if (ENABLE_DEBUG) begin
      if (bus_busy_r) begin
        if (mem_ready) begin
          bus_busy_r       <= 1'b0;
          last_owner_sba_r <= bus_owner_sba_r;
        end
      end else if (cpu_mem_valid || sbus_valid) begin
        bus_busy_r      <= 1'b1;
        bus_owner_sba_r <= bus_grant_sba;
      end
    end
  end

  assign mem_valid     = bus_is_sba ? sbus_valid : cpu_mem_valid;
  assign mem_instr     = bus_is_sba ? 1'b0       : cpu_mem_instr;
  assign mem_addr      = bus_is_sba ? sbus_addr  : cpu_mem_addr;
  assign mem_wdata     = bus_is_sba ? sbus_wdata : cpu_mem_wdata;
  assign mem_wstrb     = bus_is_sba ? sbus_wstrb : cpu_mem_wstrb;
  assign cpu_mem_ready = mem_ready && !bus_resp_sba;
  assign sbus_ready    = mem_ready &&  bus_resp_sba;

  // Función constante Verilog-2001 para derivar el ancho de dirección desde WORDS
  function integer clog2;
    input integer value;
    integer v;
    begin
      v = value - 1;
      for (clog2 = 0; v > 0; clog2 = clog2 + 1) v = v >> 1;
    end
  endfunction

  localparam integer IMEM_ADDR_BITS = (IMEM_WORDS > 1) ? clog2(IMEM_WORDS) : 1;
  localparam integer DMEM_ADDR_BITS = (DMEM_WORDS > 1) ? clog2(DMEM_WORDS) : 1;

  // Límites de direcciones en bytes para partición Harvard (IMEM seguida de DMEM)
  localparam [31:0] IMEM_BYTES = IMEM_WORDS * 4;
  localparam [31:0] DMEM_BASE = IMEM_BYTES;
  localparam [31:0] DMEM_END = IMEM_BYTES + (DMEM_WORDS * 4);

  // Decodificador combinacional Harvard:
  // - CPU: IMEM estrictamente R/O (W^X), DMEM solo datos (mem_instr=0)
  // - SBA (ENABLE_DEBUG=1): puede escribir en IMEM (gdb load / ebreak) codificado con ECC
  wire imem_range = (mem_addr < IMEM_BYTES);
  wire dmem_range = (mem_addr >= DMEM_BASE) && (mem_addr < DMEM_END);

  wire imem_sel = mem_valid && imem_range && (bus_is_sba || !(|mem_wstrb));
  wire dmem_sel = mem_valid && dmem_range && (bus_is_sba || !mem_instr);
  wire harv_err = mem_valid && !bus_is_sba && ((imem_range && (|mem_wstrb)) || (dmem_range && mem_instr));
  wire leds_sel = mem_valid && (mem_addr == 32'h1000_0000);
  wire uart_div_sel = mem_valid && (mem_addr == 32'h2000_0004);
  wire uart_dat_sel = mem_valid && (mem_addr == 32'h2000_0008);
  wire ecc_stat_sel = mem_valid && (mem_addr[31:4] == 28'h3000_000) && (mem_addr[1:0] == 2'b00);

  // Cables entre Debug Module y picorv32
  wire        dbg_req_halt;
  wire        dbg_req_halt_on_reset;
  wire        dbg_req_resume;
  wire        dbg_step;
  wire        dbg_ebreak_halt;
  wire        dbg_halted;
  wire [ 2:0] dbg_halt_cause;
  wire        dbg_reg_en;
  wire        dbg_reg_we;
  wire [ 4:0] dbg_reg_addr;
  wire [31:0] dbg_reg_wdata;
  wire [31:0] dbg_reg_rdata;
  wire        dbg_pc_we;
  wire [31:0] dbg_pc_wdata;
  wire [31:0] dbg_pc_rdata;
  wire        dbg_bp0_en;
  wire [31:0] dbg_bp0_addr;
  wire        dbg_bp1_en;
  wire [31:0] dbg_bp1_addr;

  // Núcleo HPicoRV32 (RV32I) con TMR selectivo (PC/control) y ECC en cpuregs
  wire cpu_trap;
  wire cpu_trap_active;
  wire [3:0] cpu_trap_cause;
  wire [31:0] cpu_trap_epc;
  wire cpu_hard_trap_pulse;
  wire cpu_hard_trap_force;
  reg trap_uart_logged_r;  // 1 si el SW ya envió algún byte por UART durante este Soft-Trap
  wire [31:0] imem_rdata;
  wire imem_ready;
  wire imem_sbe;
  wire imem_dbe;
  wire [31:0] dmem_rdata;
  wire dmem_ready;
  wire dmem_sbe;
  wire dmem_dbe;
  reg harv_fault_r;  // Registro enclavado (sticky FF) de violación W^X
  reg ecc_fault_r;  // Registro enclavado (sticky FF) de DBE incorregible en IMEM o DMEM
  reg bus_ready_r;  // Pulso ready de 1 ciclo para periféricos MMIO y harv_err
  reg harv_err_pulse_r;  // Pulso registrado de 1 ciclo de violación W^X hacia la CPU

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
      .ENABLE_TMR          (ENABLE_TMR),
      .ENABLE_ECC          (ENABLE_REG_ECC),
      .ENABLE_DEBUG        (ENABLE_DEBUG)
  ) cpu (
      .clk              (clk),
      .resetn           (sys_resetn),
      .trap             (cpu_trap),
      .mem_valid        (cpu_mem_valid),
      .mem_instr        (cpu_mem_instr),
      .mem_ready        (cpu_mem_ready),
      .mem_addr         (cpu_mem_addr),
      .mem_wdata        (cpu_mem_wdata),
      .mem_wstrb        (cpu_mem_wstrb),
      .mem_rdata        (mem_rdata),
      .mem_la_read      (),
      .mem_la_write     (),
      .mem_la_addr      (),
      .mem_la_wdata     (),
      .mem_la_wstrb     (),
      .pcpi_valid       (),
      .pcpi_insn        (),
      .pcpi_rs1         (),
      .pcpi_rs2         (),
      .pcpi_wr          (1'b0),
      .pcpi_rd          (32'h0),
      .pcpi_wait        (1'b0),
      .pcpi_ready       (1'b0),
      .irq              (32'h0),
      .eoi              (),
      .trace_valid      (),
      .trace_data       (),
      // Notificamos a la CPU los errores de bus justo en el ciclo en que mem_ready cierra el acceso:
      // - harv_err && bus_ready_r : intento de escribir en IMEM o ejecutar desde DMEM -> Soft-Trap (CAUSE=4)
      // - imem_dbe                : error doble en memoria de código -> Hard-Trap directo
      // - dmem_dbe                : error doble en memoria de datos -> Soft-Trap (CAUSE=5)
      .bus_harv_err_i   (harv_err_pulse_r),
      .bus_imem_dbe_i   (imem_dbe && !bus_resp_sba),
      .bus_dmem_dbe_i   (dmem_dbe && !bus_resp_sba),
      .trap_active_o    (cpu_trap_active),
      .trap_cause_o     (cpu_trap_cause),
      .trap_epc_o       (cpu_trap_epc),
      .hard_trap_pulse_o      (cpu_hard_trap_pulse),
      .hard_trap_force_o      (cpu_hard_trap_force),
      .dbg_req_halt_i         (dbg_req_halt),
      .dbg_req_halt_on_reset_i(dbg_req_halt_on_reset),
      .dbg_req_resume_i       (dbg_req_resume),
      .dbg_step_i             (dbg_step),
      .dbg_ebreak_halt_i      (dbg_ebreak_halt),
      .dbg_halted_o           (dbg_halted),
      .dbg_halt_cause_o       (dbg_halt_cause),
      .dbg_reg_en_i           (dbg_reg_en),
      .dbg_reg_we_i           (dbg_reg_we),
      .dbg_reg_addr_i         (dbg_reg_addr),
      .dbg_reg_wdata_i        (dbg_reg_wdata),
      .dbg_reg_rdata_o        (dbg_reg_rdata),
      .dbg_pc_we_i            (dbg_pc_we),
      .dbg_pc_wdata_i         (dbg_pc_wdata),
      .dbg_pc_rdata_o         (dbg_pc_rdata),
      .dbg_bp0_en_i           (dbg_bp0_en),
      .dbg_bp0_addr_i         (dbg_bp0_addr),
      .dbg_bp1_en_i           (dbg_bp1_en),
      .dbg_bp1_addr_i         (dbg_bp1_addr)
  );

  wire [IMEM_ADDR_BITS-1:0] imem_word_addr = mem_addr[IMEM_ADDR_BITS+1:2];
  wire [              31:0] dmem_byte_off = mem_addr - DMEM_BASE;
  wire [DMEM_ADDR_BITS-1:0] dmem_word_addr = dmem_byte_off[DMEM_ADDR_BITS+1:2];

  // IMEM: 32 KB por defecto con Hsiao SEC-DED (READ_ONLY=1 desde CPU; SBA escribe si ENABLE_DEBUG=1)
  bram_ecc #(
      .WORDS     (IMEM_WORDS),
      .ADDR_BITS (IMEM_ADDR_BITS),
      .READ_ONLY (!ENABLE_DEBUG),
      .USE_INIT  (1'b1),
      .INIT_FILE (FIRMWARE_FILE),
      .ENABLE_ECC(ENABLE_MEM_ECC)
  ) imem (
      .clk    (clk),
      .resetn (sys_resetn),
      .valid_i(imem_sel),
      .wstrb_i(bus_is_sba ? mem_wstrb : 4'b0000),
      .addr_i (imem_word_addr),
      .wdata_i(bus_is_sba ? mem_wdata : 32'h0),
      .rdata_o(imem_rdata),
      .ready_o(imem_ready),
      .sbe_o  (imem_sbe),
      .dbe_o  (imem_dbe)
  );

  // DMEM: 8 KB con Hsiao SEC-DED + RMW para sb/sh y auto-scrubbing
  // Nota: solo bloqueamos escrituras de CPU cuando entra en parada definitiva (cpu_trap=1),
  // permitiendo que durante un Soft-Trap el manejador guarde registros y SBA escriba en debug.
  bram_ecc #(
      .WORDS     (DMEM_WORDS),
      .ADDR_BITS (DMEM_ADDR_BITS),
      .READ_ONLY (1'b0),
      .USE_INIT  (1'b0),
      .ENABLE_ECC(ENABLE_MEM_ECC)
  ) dmem (
      .clk    (clk),
      .resetn (sys_resetn),
      .valid_i(dmem_sel),
      .wstrb_i((cpu_trap && !bus_is_sba) ? 4'b0000 : mem_wstrb),
      .addr_i (dmem_word_addr),
      .wdata_i(mem_wdata),
      .rdata_o(dmem_rdata),
      .ready_o(dmem_ready),
      .sbe_o  (dmem_sbe),
      .dbe_o  (dmem_dbe)
  );

  // Controlador UART (divisor a 115200 baudios configurado por firmware)
  wire [31:0] uart_div_do;
  wire [31:0] uart_dat_do;
  wire        uart_dat_wait;

  // Emisor hardware de emergencia: se dispara en IMEM/REG DBE, doble fallo real o handler débil sin UART
  wire        fatal_tx_start = cpu_hard_trap_pulse && (cpu_hard_trap_force || !trap_uart_logged_r);
  wire        fatal_tx_we;
  wire [ 7:0] fatal_tx_data;
  wire        fatal_tx_busy;

  uart_fatal_tx #(
      .PREFIX_LEN(FATAL_MSG_LEN),
      .PREFIX_STR(FATAL_MSG_PREFIX)
  ) u_fatal_tx (
      .clk        (clk),
      .resetn     (sys_resetn),
      .start_i    (fatal_tx_start),
      .cause_i    (cpu_trap_cause),
      .epc_i      (cpu_trap_epc),
      .uart_wait_i(uart_dat_wait),
      .uart_we_o  (fatal_tx_we),
      .uart_data_o(fatal_tx_data),
      .busy_o     (fatal_tx_busy)
  );

  wire sw_uart_we = uart_dat_sel && mem_wstrb[0] && !mem_ready;

  simpleuart #(
      .DEFAULT_DIV(868)
  ) uart (
      .clk         (clk),
      .resetn      (sys_resetn),
      .ser_tx      (ser_tx),
      .ser_rx      (ser_rx),
      // Cualifica los strobes con !mem_ready para que los pulsos de control duren exactamente 1 ciclo
      .reg_div_we  ((uart_div_sel && !mem_ready && !fatal_tx_busy) ? mem_wstrb : 4'b0000),
      .reg_div_di  (mem_wdata),
      .reg_div_do  (uart_div_do),
      .reg_dat_we  (fatal_tx_busy ? fatal_tx_we : sw_uart_we),
      .reg_dat_re  (uart_dat_sel && !(|mem_wstrb) && !mem_ready && !fatal_tx_busy),
      .reg_dat_di  (fatal_tx_busy ? {24'h0, fatal_tx_data} : mem_wdata),
      .reg_dat_do  (uart_dat_do),
      .reg_dat_wait(uart_dat_wait)
  );

  // Telemetría ECC de memorias (acceso MMIO R/O en 0x3000_0000..0x3000_000C)
  reg [31:0] count_ecc_imem_sbu;
  reg [31:0] count_ecc_imem_dbu;
  reg [31:0] count_ecc_dmem_sbu;
  reg [31:0] count_ecc_dmem_dbu;

  reg [31:0] mmio_rdata;

  // Subsistema Debug RISC-V 0.13.2 (eliminado por completo si ENABLE_DEBUG=0)
  assign sbus_err = sbus_err_r || imem_dbe || dmem_dbe;

  generate
    if (ENABLE_DEBUG) begin : gen_debug
      wire        dmi_psel;
      wire        dmi_penable;
      wire        dmi_pwrite;
      wire [ 8:0] dmi_paddr;
      wire [31:0] dmi_pwdata;
      wire [31:0] dmi_prdata;
      wire        dmi_pready;
      wire        dmi_pslverr;

`ifdef DEBUG_USE_BSCAN
      // Transporte FPGA Xilinx Artix-7: túnel BSCANE2 (USER3/USER4) por USB-JTAG
      hazard3_xilinx7_jtag_dtm #(
          .SEL_DTMCS      (3),
          .SEL_DMI        (4),
          .DTMCS_IDLE_HINT(3'd4),
          .W_PADDR        (9)
      ) u_dtm (
          .dmihardreset_req(),
          .clk_dmi         (clk),
          .rst_n_dmi       (por_resetn),
          .dmi_psel        (dmi_psel),
          .dmi_penable     (dmi_penable),
          .dmi_pwrite      (dmi_pwrite),
          .dmi_paddr       (dmi_paddr),
          .dmi_pwdata      (dmi_pwdata),
          .dmi_prdata      (dmi_prdata),
          .dmi_pready      (dmi_pready),
          .dmi_pslverr     (dmi_pslverr)
      );
`elsif SIM_JTAG_PORTS
      // Transporte simulación / 4 pines JTAG estándar (iverilog, Verilator, PolarFire)
      hazard3_jtag_dtm #(
          .IDCODE         (32'h1E20_0001),
          .DTMCS_IDLE_HINT(3'd4),
          .W_PADDR        (9)
      ) u_dtm (
          .tck             (jtag_tck),
          .trst_n          (jtag_trst_n),
          .tms             (jtag_tms),
          .tdi             (jtag_tdi),
          .tdo             (jtag_tdo),
          .dmihardreset_req(),
          .clk_dmi         (clk),
          .rst_n_dmi       (por_resetn),
          .dmi_psel        (dmi_psel),
          .dmi_penable     (dmi_penable),
          .dmi_pwrite      (dmi_pwrite),
          .dmi_paddr       (dmi_paddr),
          .dmi_pwdata      (dmi_pwdata),
          .dmi_prdata      (dmi_prdata),
          .dmi_pready      (dmi_pready),
          .dmi_pslverr     (dmi_pslverr)
      );
`else
      assign dmi_psel    = 1'b0;
      assign dmi_penable = 1'b0;
      assign dmi_pwrite  = 1'b0;
      assign dmi_paddr   = 9'd0;
      assign dmi_pwdata  = 32'h0;
`endif

      hpicorv32_dm u_dm (
          .clk                     (clk),
          .rst_n                   (por_resetn),
          .dmi_psel                (dmi_psel),
          .dmi_penable             (dmi_penable),
          .dmi_pwrite              (dmi_pwrite),
          .dmi_paddr               (dmi_paddr),
          .dmi_pwdata              (dmi_pwdata),
          .dmi_prdata              (dmi_prdata),
          .dmi_pready              (dmi_pready),
          .dmi_pslverr             (dmi_pslverr),
          .sys_reset_req_o         (dbg_sys_reset_req),
          .sys_reset_done_i        (sys_resetn),
          .hart_req_halt_o         (dbg_req_halt),
          .hart_req_halt_on_reset_o(dbg_req_halt_on_reset),
          .hart_req_resume_o       (dbg_req_resume),
          .hart_step_o             (dbg_step),
          .hart_ebreak_halt_o      (dbg_ebreak_halt),
          .hart_halted_i           (dbg_halted),
          .hart_halt_cause_i       (dbg_halt_cause),
          .hart_reg_en_o           (dbg_reg_en),
          .hart_reg_we_o           (dbg_reg_we),
          .hart_reg_addr_o         (dbg_reg_addr),
          .hart_reg_wdata_o        (dbg_reg_wdata),
          .hart_reg_rdata_i        (dbg_reg_rdata),
          .hart_pc_we_o            (dbg_pc_we),
          .hart_pc_wdata_o         (dbg_pc_wdata),
          .hart_pc_rdata_i         (dbg_pc_rdata),
          .bp0_en_o                (dbg_bp0_en),
          .bp0_addr_o              (dbg_bp0_addr),
          .bp1_en_o                (dbg_bp1_en),
          .bp1_addr_o              (dbg_bp1_addr),
          .sbus_valid_o            (sbus_valid),
          .sbus_addr_o             (sbus_addr),
          .sbus_wdata_o            (sbus_wdata),
          .sbus_wstrb_o            (sbus_wstrb),
          .sbus_ready_i            (sbus_ready),
          .sbus_rdata_i            (mem_rdata),
          .sbus_err_i              (sbus_err)
      );
    end else begin : gen_no_debug
      assign dbg_sys_reset_req     = 1'b0;
      assign dbg_req_halt          = 1'b0;
      assign dbg_req_halt_on_reset = 1'b0;
      assign dbg_req_resume        = 1'b0;
      assign dbg_step              = 1'b0;
      assign dbg_ebreak_halt       = 1'b0;
      assign dbg_reg_en            = 1'b0;
      assign dbg_reg_we            = 1'b0;
      assign dbg_reg_addr          = 5'd0;
      assign dbg_reg_wdata         = 32'h0;
      assign dbg_pc_we             = 1'b0;
      assign dbg_pc_wdata          = 32'h0;
      assign dbg_bp0_en            = 1'b0;
      assign dbg_bp0_addr          = 32'h0;
      assign dbg_bp1_en            = 1'b0;
      assign dbg_bp1_addr          = 32'h0;
      assign sbus_valid            = 1'b0;
      assign sbus_addr             = 32'h0;
      assign sbus_wdata            = 32'h0;
      assign sbus_wstrb            = 4'b0000;
`ifdef SIM_JTAG_PORTS
      assign jtag_tdo              = 1'b0;
`endif
    end
  endgenerate

  // LED15 se enciende ante trampa de CPU, violación Harvard o DBE en memoria
  assign trap = cpu_trap | harv_fault_r | ecc_fault_r;

  // Sin lazo combinacional: mem_ready solo combina 3 flip-flops (uno activo a la vez)
  assign mem_ready = imem_ready || dmem_ready || bus_ready_r;

  assign mem_rdata = imem_ready ? imem_rdata : dmem_ready ? dmem_rdata : mmio_rdata;

  always @(posedge clk) begin
    if (!sys_resetn) begin
      bus_ready_r        <= 1'b0;
      harv_err_pulse_r   <= 1'b0;
      sbus_err_r         <= 1'b0;
      harv_fault_r       <= 1'b0;
      ecc_fault_r        <= 1'b0;
      trap_uart_logged_r <= 1'b0;
      mmio_rdata         <= 32'h0;
      leds               <= 15'h0;
      count_ecc_imem_sbu <= 32'h0;
      count_ecc_imem_dbu <= 32'h0;
      count_ecc_dmem_sbu <= 32'h0;
      count_ecc_dmem_dbu <= 32'h0;
    end else begin
      bus_ready_r      <= 1'b0;
      harv_err_pulse_r <= 1'b0;
      sbus_err_r       <= 1'b0;

      if (imem_sbe) count_ecc_imem_sbu <= count_ecc_imem_sbu + 32'd1;
      if (imem_dbe) count_ecc_imem_dbu <= count_ecc_imem_dbu + 32'd1;
      if (dmem_sbe) count_ecc_dmem_sbu <= count_ecc_dmem_sbu + 32'd1;
      if (dmem_dbe) count_ecc_dmem_dbu <= count_ecc_dmem_dbu + 32'd1;
      if ((imem_dbe || dmem_dbe) && !bus_resp_sba) ecc_fault_r <= 1'b1;

      if (!cpu_trap_active) begin
        trap_uart_logged_r <= 1'b0;
      end else if (mem_valid && !mem_ready && uart_dat_sel && mem_wstrb[0] && !uart_dat_wait) begin
        trap_uart_logged_r <= 1'b1;
      end

      if (mem_valid && !mem_ready) begin
        if (harv_err) begin
          harv_fault_r     <= 1'b1;
          harv_err_pulse_r <= 1'b1;
          bus_ready_r      <= 1'b1;
        end else if (leds_sel) begin
          // Permite que trap_handler() escriba el código de diagnóstico (0x700X) antes del halt final (cpu_trap)
          if ((|mem_wstrb) && !cpu_trap) leds <= mem_wdata[14:0];
          mmio_rdata  <= {17'b0, leds};
          bus_ready_r <= 1'b1;
        end else if (uart_div_sel) begin
          mmio_rdata  <= uart_div_do;
          bus_ready_r <= 1'b1;
        end else if (uart_dat_sel) begin
          if (!uart_dat_wait) begin
            mmio_rdata  <= uart_dat_do;
            bus_ready_r <= 1'b1;
          end
        end else if (ecc_stat_sel) begin
          case (mem_addr[3:2])
            2'b00: mmio_rdata <= count_ecc_imem_sbu;
            2'b01: mmio_rdata <= count_ecc_imem_dbu;
            2'b10: mmio_rdata <= count_ecc_dmem_sbu;
            2'b11: mmio_rdata <= count_ecc_dmem_dbu;
          endcase
          bus_ready_r <= 1'b1;
        end else if (bus_is_sba && !imem_sel && !dmem_sel) begin
          // Dirección no mapeada accedida por GDB/SBA: error de bus limpio
          sbus_err_r  <= 1'b1;
          bus_ready_r <= 1'b1;
        end
      end
    end
  end

endmodule

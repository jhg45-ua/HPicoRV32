// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       tb_fi_soc.v
// Descripción:  Socket de simulación limpio para campañas externas de inyección
//               de fallos (Questa TCL / XSim / Icarus / Verilator), sin hooks FI.
// Reloj/Reset:  clk (100 MHz, período 10 ns) | resetn (activo bajo)
// =============================================================================

`timescale 1 ns / 1 ps

`ifndef DEF_ENABLE_TMR
`define DEF_ENABLE_TMR 1'b1
`endif
`ifndef DEF_ENABLE_REG_ECC
`define DEF_ENABLE_REG_ECC 1'b1
`endif
`ifndef DEF_ENABLE_MEM_ECC
`define DEF_ENABLE_MEM_ECC `DEF_ENABLE_REG_ECC
`endif
`ifndef DEF_IMEM_WORDS
`define DEF_IMEM_WORDS 8192
`endif
`ifndef DEF_DMEM_WORDS
`define DEF_DMEM_WORDS 2048
`endif

// Lista única de FFs escalares del SoC + TB (patrón X-macro: mismo orden en save y load).
// Incluye u_bram.rdata (salida síncrona de BRAM), alu_out_q, instr_getq..instr_timer
// (evita propagación de X en instr_trap en simuladores de 4 estados) y sp_min/reg_used_mask.
`define SNAP_FF_LIST \
  /* 1. CPU: réplicas TMR (existen fuera de generate aunque ENABLE_TMR=0) */ \
  `SNAP_ITEM(uut.cpu.reg_pc_r0) \
  `SNAP_ITEM(uut.cpu.reg_pc_r1) \
  `SNAP_ITEM(uut.cpu.reg_pc_r2) \
  `SNAP_ITEM(uut.cpu.reg_next_pc_r0) \
  `SNAP_ITEM(uut.cpu.reg_next_pc_r1) \
  `SNAP_ITEM(uut.cpu.reg_next_pc_r2) \
  `SNAP_ITEM(uut.cpu.cpu_state_r0) \
  `SNAP_ITEM(uut.cpu.cpu_state_r1) \
  `SNAP_ITEM(uut.cpu.cpu_state_r2) \
  `SNAP_ITEM(uut.cpu.mem_state_r0) \
  `SNAP_ITEM(uut.cpu.mem_state_r1) \
  `SNAP_ITEM(uut.cpu.mem_state_r2) \
  `SNAP_ITEM(uut.cpu.latched_rd_r0) \
  `SNAP_ITEM(uut.cpu.latched_rd_r1) \
  `SNAP_ITEM(uut.cpu.latched_rd_r2) \
  /* 2. CPU: datapath, ALU y registros decodificados */ \
  `SNAP_ITEM(uut.cpu.reg_op1) \
  `SNAP_ITEM(uut.cpu.reg_op2) \
  `SNAP_ITEM(uut.cpu.reg_out) \
  `SNAP_ITEM(uut.cpu.reg_sh) \
  `SNAP_ITEM(uut.cpu.alu_out_q) \
  `SNAP_ITEM(uut.cpu.alu_out_0_q) \
  `SNAP_ITEM(uut.cpu.alu_wait) \
  `SNAP_ITEM(uut.cpu.alu_wait_2) \
  `SNAP_ITEM(uut.cpu.decoded_imm) \
  `SNAP_ITEM(uut.cpu.decoded_imm_j) \
  `SNAP_ITEM(uut.cpu.decoded_rd) \
  `SNAP_ITEM(uut.cpu.decoded_rs1) \
  `SNAP_ITEM(uut.cpu.decoded_rs2) \
  `SNAP_ITEM(uut.cpu.next_insn_opcode) \
  /* 3. CPU: interfaz de memoria */ \
  `SNAP_ITEM(uut.cpu.mem_valid) \
  `SNAP_ITEM(uut.cpu.mem_instr) \
  `SNAP_ITEM(uut.cpu.mem_addr) \
  `SNAP_ITEM(uut.cpu.mem_wdata) \
  `SNAP_ITEM(uut.cpu.mem_wstrb) \
  `SNAP_ITEM(uut.cpu.mem_wordsize) \
  `SNAP_ITEM(uut.cpu.mem_rdata_q) \
  `SNAP_ITEM(uut.cpu.mem_do_prefetch) \
  `SNAP_ITEM(uut.cpu.mem_do_rinst) \
  `SNAP_ITEM(uut.cpu.mem_do_rdata) \
  `SNAP_ITEM(uut.cpu.mem_do_wdata) \
  `SNAP_ITEM(uut.cpu.last_mem_valid) \
  `SNAP_ITEM(uut.cpu.mem_la_firstword_reg) \
  `SNAP_ITEM(uut.cpu.mem_la_secondword) \
  `SNAP_ITEM(uut.cpu.prefetched_high_word) \
  `SNAP_ITEM(uut.cpu.clear_prefetched_high_word_q) \
  `SNAP_ITEM(uut.cpu.compressed_instr) \
  /* 4. CPU: decodificador y latches de control */ \
  `SNAP_ITEM(uut.cpu.decoder_trigger) \
  `SNAP_ITEM(uut.cpu.decoder_trigger_q) \
  `SNAP_ITEM(uut.cpu.decoder_pseudo_trigger) \
  `SNAP_ITEM(uut.cpu.decoder_pseudo_trigger_q) \
  `SNAP_ITEM(uut.cpu.latched_store) \
  `SNAP_ITEM(uut.cpu.latched_stalu) \
  `SNAP_ITEM(uut.cpu.latched_branch) \
  `SNAP_ITEM(uut.cpu.latched_compr) \
  `SNAP_ITEM(uut.cpu.latched_trace) \
  `SNAP_ITEM(uut.cpu.latched_is_lu) \
  `SNAP_ITEM(uut.cpu.latched_is_lh) \
  `SNAP_ITEM(uut.cpu.latched_is_lb) \
  `SNAP_ITEM(uut.cpu.irq_state) \
  `SNAP_ITEM(uut.cpu.instr_lui) \
  `SNAP_ITEM(uut.cpu.instr_auipc) \
  `SNAP_ITEM(uut.cpu.instr_jal) \
  `SNAP_ITEM(uut.cpu.instr_jalr) \
  `SNAP_ITEM(uut.cpu.instr_beq) \
  `SNAP_ITEM(uut.cpu.instr_bne) \
  `SNAP_ITEM(uut.cpu.instr_blt) \
  `SNAP_ITEM(uut.cpu.instr_bge) \
  `SNAP_ITEM(uut.cpu.instr_bltu) \
  `SNAP_ITEM(uut.cpu.instr_bgeu) \
  `SNAP_ITEM(uut.cpu.instr_lb) \
  `SNAP_ITEM(uut.cpu.instr_lh) \
  `SNAP_ITEM(uut.cpu.instr_lw) \
  `SNAP_ITEM(uut.cpu.instr_lbu) \
  `SNAP_ITEM(uut.cpu.instr_lhu) \
  `SNAP_ITEM(uut.cpu.instr_sb) \
  `SNAP_ITEM(uut.cpu.instr_sh) \
  `SNAP_ITEM(uut.cpu.instr_sw) \
  `SNAP_ITEM(uut.cpu.instr_addi) \
  `SNAP_ITEM(uut.cpu.instr_slti) \
  `SNAP_ITEM(uut.cpu.instr_sltiu) \
  `SNAP_ITEM(uut.cpu.instr_xori) \
  `SNAP_ITEM(uut.cpu.instr_ori) \
  `SNAP_ITEM(uut.cpu.instr_andi) \
  `SNAP_ITEM(uut.cpu.instr_slli) \
  `SNAP_ITEM(uut.cpu.instr_srli) \
  `SNAP_ITEM(uut.cpu.instr_srai) \
  `SNAP_ITEM(uut.cpu.instr_add) \
  `SNAP_ITEM(uut.cpu.instr_sub) \
  `SNAP_ITEM(uut.cpu.instr_sll) \
  `SNAP_ITEM(uut.cpu.instr_slt) \
  `SNAP_ITEM(uut.cpu.instr_sltu) \
  `SNAP_ITEM(uut.cpu.instr_xor) \
  `SNAP_ITEM(uut.cpu.instr_srl) \
  `SNAP_ITEM(uut.cpu.instr_sra) \
  `SNAP_ITEM(uut.cpu.instr_or) \
  `SNAP_ITEM(uut.cpu.instr_and) \
  `SNAP_ITEM(uut.cpu.instr_rdcycle) \
  `SNAP_ITEM(uut.cpu.instr_rdcycleh) \
  `SNAP_ITEM(uut.cpu.instr_rdinstr) \
  `SNAP_ITEM(uut.cpu.instr_rdinstrh) \
  `SNAP_ITEM(uut.cpu.instr_ecall_ebreak) \
  `SNAP_ITEM(uut.cpu.instr_fence) \
  `SNAP_ITEM(uut.cpu.instr_rdtmr_pc) \
  `SNAP_ITEM(uut.cpu.instr_rdtmr_ctrl) \
  `SNAP_ITEM(uut.cpu.instr_rdecc_reg_sbu) \
  `SNAP_ITEM(uut.cpu.instr_rdecc_reg_dbu) \
  `SNAP_ITEM(uut.cpu.instr_rdtrap_epc) \
  `SNAP_ITEM(uut.cpu.instr_rdtrap_cause) \
  `SNAP_ITEM(uut.cpu.instr_mret) \
  `SNAP_ITEM(uut.cpu.instr_getq) \
  `SNAP_ITEM(uut.cpu.instr_setq) \
  `SNAP_ITEM(uut.cpu.instr_retirq) \
  `SNAP_ITEM(uut.cpu.instr_maskirq) \
  `SNAP_ITEM(uut.cpu.instr_waitirq) \
  `SNAP_ITEM(uut.cpu.instr_timer) \
  `SNAP_ITEM(uut.cpu.is_lui_auipc_jal) \
  `SNAP_ITEM(uut.cpu.is_lb_lh_lw_lbu_lhu) \
  `SNAP_ITEM(uut.cpu.is_slli_srli_srai) \
  `SNAP_ITEM(uut.cpu.is_jalr_addi_slti_sltiu_xori_ori_andi) \
  `SNAP_ITEM(uut.cpu.is_sb_sh_sw) \
  `SNAP_ITEM(uut.cpu.is_sll_srl_sra) \
  `SNAP_ITEM(uut.cpu.is_lui_auipc_jal_jalr_addi_add_sub) \
  `SNAP_ITEM(uut.cpu.is_slti_blt_slt) \
  `SNAP_ITEM(uut.cpu.is_sltiu_bltu_sltu) \
  `SNAP_ITEM(uut.cpu.is_beq_bne_blt_bge_bltu_bgeu) \
  `SNAP_ITEM(uut.cpu.is_lbu_lhu_lw) \
  `SNAP_ITEM(uut.cpu.is_alu_reg_imm) \
  `SNAP_ITEM(uut.cpu.is_alu_reg_reg) \
  `SNAP_ITEM(uut.cpu.is_compare) \
  /* 5. CPU: contadores CSR y diagnóstico de traps */ \
  `SNAP_ITEM(uut.cpu.count_cycle) \
  `SNAP_ITEM(uut.cpu.count_instr) \
  `SNAP_ITEM(uut.cpu.count_tmr_pc) \
  `SNAP_ITEM(uut.cpu.count_tmr_ctrl) \
  `SNAP_ITEM(uut.cpu.count_ecc_reg_sbu) \
  `SNAP_ITEM(uut.cpu.count_ecc_reg_dbu) \
  `SNAP_ITEM(uut.cpu.trap) \
  `SNAP_ITEM(uut.cpu.trap_active) \
  `SNAP_ITEM(uut.cpu.trap_cause) \
  `SNAP_ITEM(uut.cpu.trap_epc) \
  `SNAP_ITEM(uut.cpu.hard_trap_pulse_o) \
  `SNAP_ITEM(uut.cpu.hard_trap_force_o) \
  /* 6. SoC: reset POR, bus MMIO y telemetría de memoria */ \
  `SNAP_ITEM(uut.reset_cnt) \
  `SNAP_ITEM(uut.leds) \
  `SNAP_ITEM(uut.mmio_rdata) \
  `SNAP_ITEM(uut.bus_ready_r) \
  `SNAP_ITEM(uut.harv_fault_r) \
  `SNAP_ITEM(uut.ecc_fault_r) \
  `SNAP_ITEM(uut.trap_uart_logged_r) \
  `SNAP_ITEM(uut.count_ecc_imem_sbu) \
  `SNAP_ITEM(uut.count_ecc_imem_dbu) \
  `SNAP_ITEM(uut.count_ecc_dmem_sbu) \
  `SNAP_ITEM(uut.count_ecc_dmem_dbu) \
  /* 7. Controladores IMEM/DMEM + registro síncrono de salida de BRAM */ \
  `SNAP_ITEM(uut.imem.state) \
  `SNAP_ITEM(uut.imem.addr_q) \
  `SNAP_ITEM(uut.imem.wstrb_q) \
  `SNAP_ITEM(uut.imem.wdata_q) \
  `SNAP_ITEM(uut.imem.rmw_base_q) \
  `SNAP_ITEM(uut.imem.scrub_word_q) \
  `SNAP_ITEM(uut.imem.rdata_o) \
  `SNAP_ITEM(uut.imem.ready_o) \
  `SNAP_ITEM(uut.imem.sbe_o) \
  `SNAP_ITEM(uut.imem.dbe_o) \
  `SNAP_ITEM(uut.imem.u_bram.rdata) \
  `SNAP_ITEM(uut.dmem.state) \
  `SNAP_ITEM(uut.dmem.addr_q) \
  `SNAP_ITEM(uut.dmem.wstrb_q) \
  `SNAP_ITEM(uut.dmem.wdata_q) \
  `SNAP_ITEM(uut.dmem.rmw_base_q) \
  `SNAP_ITEM(uut.dmem.scrub_word_q) \
  `SNAP_ITEM(uut.dmem.rdata_o) \
  `SNAP_ITEM(uut.dmem.ready_o) \
  `SNAP_ITEM(uut.dmem.sbe_o) \
  `SNAP_ITEM(uut.dmem.dbe_o) \
  `SNAP_ITEM(uut.dmem.u_bram.rdata) \
  /* 8. Periféricos UART */ \
  `SNAP_ITEM(uut.uart.cfg_divider) \
  `SNAP_ITEM(uut.uart.send_pattern) \
  `SNAP_ITEM(uut.uart.send_bitcnt) \
  `SNAP_ITEM(uut.uart.send_divcnt) \
  `SNAP_ITEM(uut.uart.send_dummy) \
  `SNAP_ITEM(uut.uart.recv_state) \
  `SNAP_ITEM(uut.uart.recv_divcnt) \
  `SNAP_ITEM(uut.uart.recv_pattern) \
  `SNAP_ITEM(uut.uart.recv_buf_data) \
  `SNAP_ITEM(uut.uart.recv_buf_valid) \
  `SNAP_ITEM(uut.u_fatal_tx.state) \
  `SNAP_ITEM(uut.u_fatal_tx.idx) \
  `SNAP_ITEM(uut.u_fatal_tx.cause_r) \
  `SNAP_ITEM(uut.u_fatal_tx.epc_r) \
  /* 9. Estado del propio testbench (contadores, perfilado y receptor UART) */ \
  `SNAP_ITEM(cycle_cnt) \
  `SNAP_ITEM(warmup_done) \
  `SNAP_ITEM(warmup_cycle) \
  `SNAP_ITEM(trap_cycle) \
  `SNAP_ITEM(sp_min) \
  `SNAP_ITEM(reg_used_mask) \
  `SNAP_ITEM(rx_state) \
  `SNAP_ITEM(rx_cnt) \
  `SNAP_ITEM(rx_bit_idx) \
  `SNAP_ITEM(rx_shift) \
  `SNAP_ITEM(uart_len)

module tb_fi_soc #(
    parameter integer IMEM_WORDS = `DEF_IMEM_WORDS,
    parameter integer DMEM_WORDS = `DEF_DMEM_WORDS,
    parameter [0:0] ENABLE_TMR = `DEF_ENABLE_TMR,
    parameter [0:0] ENABLE_REG_ECC = `DEF_ENABLE_REG_ECC,
    parameter [0:0] ENABLE_MEM_ECC = `DEF_ENABLE_MEM_ECC,
    parameter FIRMWARE_FILE = "build/firmware.hex",
    parameter integer UART_BIT_CYCLES = 16  // SIM_FAST: UART_DIV(14) + 2 = 16
);

  reg clk = 1'b0;
  always #5 clk = ~clk;  // 100 MHz

  reg         resetn = 1'b0;
  wire        trap;
  wire [14:0] leds;
  wire        ser_tx;
  reg         ser_rx = 1'b1;  // Línea UART en reposo = '1'

  soc #(
      .IMEM_WORDS    (IMEM_WORDS),
      .DMEM_WORDS    (DMEM_WORDS),
      .ENABLE_TMR    (ENABLE_TMR),
      .ENABLE_REG_ECC(ENABLE_REG_ECC),
      .ENABLE_MEM_ECC(ENABLE_MEM_ECC),
      .FIRMWARE_FILE (FIRMWARE_FILE)
  ) uut (
      .clk   (clk),
      .resetn(resetn),
      .trap  (trap),
      .leds  (leds),
      .ser_tx(ser_tx),
      .ser_rx(ser_rx)
  );

  // Secuencia de reset inicial (5 ciclos en bajo; suelta resetn en negedge clk t=50 ns
  // para evitar carreras de tiempo cero entre soc.reset_cnt y tb.cycle_cnt)
  initial begin
    resetn = 1'b0;
    repeat (5) @(posedge clk);
    @(negedge clk);
    resetn = 1'b1;
  end

  // VCD opcional bajo demanda (+DUMP_VCD) para depurar ondas en Surfer sin frenar campañas
  reg dump_vcd_en;
  initial begin
    dump_vcd_en = 1'b0;
    if ($value$plusargs("DUMP_VCD=%d", dump_vcd_en) && dump_vcd_en) begin
      $dumpfile("build/dump.vcd");
      $dumpvars(0, tb_fi_soc);
    end
  end

  // Contadores, banderas y perfilado pasivo (pila y registros) para el script TCL
  reg [31:0] cycle_cnt;
  reg warmup_done;
  reg [31:0] warmup_cycle;
  reg [31:0] trap_cycle;
  reg [31:0] sp_min;  // Puntero de pila más bajo observado dentro de DMEM en ventana activa
  reg  [31:0] reg_used_mask;  // Máscara de bits x1..x31 leídos/escritos (solo perfilado, sin recorte FI)
  // Codificación Hsiao sistemática: [31:0] contiene siempre el dato sin paridad [38:32] (válido en ECC=0/1)
  wire [31:0] sp_cur = uut.cpu.cpuregs[2][31:0];
  wire done_flag = (leds == 15'h7FFF) && !trap;
  wire trap_flag = trap;

  always @(posedge clk) begin
    if (!resetn) begin
      cycle_cnt     <= 32'd0;
      warmup_done   <= 1'b0;
      warmup_cycle  <= 32'd0;
      trap_cycle    <= 32'd0;
      sp_min        <= uut.DMEM_END;
      reg_used_mask <= 32'd0;
    end else begin
      cycle_cnt <= cycle_cnt + 32'd1;
      if (!warmup_done && (leds == 15'h0001)) begin
        warmup_done  <= 1'b1;
        warmup_cycle <= cycle_cnt;
      end
      // Guarda warmup_done && !done_flag y rango [DMEM_BASE..DMEM_END): descarta sp=0 en reset y crt0.S
      if (warmup_done && !done_flag && (sp_cur >= uut.DMEM_BASE) && (sp_cur < sp_min)) begin
        sp_min <= sp_cur;
      end
      if (trap && (trap_cycle == 32'd0)) begin
        trap_cycle <= cycle_cnt;
      end
      // Acumula registros realmente leídos/escritos por la CPU (evita falsos positivos de inmediatos)
      if (warmup_done && !done_flag) begin
        reg_used_mask <= reg_used_mask
            | (uut.cpu.cpuregs_cpu_wen ? (32'd1 << uut.cpu.latched_rd) : 32'd0)
            | (uut.cpu.reg_uses_rs1    ? (32'd1 << uut.cpu.decoded_rs1) : 32'd0)
            | (uut.cpu.reg_uses_rs2    ? (32'd1 << uut.cpu.decoded_rs2) : 32'd0);
      end
    end
  end

  // Receptor UART pasivo mediante FSM síncrona (muestrea en el centro exacto de cada bit)
  localparam integer HALF_BIT = UART_BIT_CYCLES / 2;
  localparam [1:0] RX_IDLE = 2'd0;
  localparam [1:0] RX_START = 2'd1;
  localparam [1:0] RX_DATA = 2'd2;
  localparam [1:0] RX_STOP = 2'd3;

  reg [  1:0] rx_state;
  reg [ 15:0] rx_cnt;
  reg [  2:0] rx_bit_idx;
  reg [  7:0] rx_shift;
  // Buffer empaquetado de 64 bytes (512 bits): cabe tanto "RES=XXXXXXXX\r\n" (14 B)
  // como "[HPicoRV32 FATAL] CAUSE=... EPC=...\r\n" (49 B) en una sola lectura examine
  reg [511:0] uart_bytes;
  reg [  7:0] uart_len;

  always @(posedge clk) begin
    if (!resetn || !uut.sys_resetn) begin
      rx_state   <= RX_IDLE;
      rx_cnt     <= 16'd0;
      rx_bit_idx <= 3'd0;
      rx_shift   <= 8'h00;
      uart_bytes <= 512'd0;
      uart_len   <= 8'd0;
    end else begin
      case (rx_state)
        RX_IDLE: begin
          if (ser_tx === 1'b0) begin
            rx_cnt   <= HALF_BIT[15:0] - 16'd1;
            rx_state <= RX_START;
          end
        end

        RX_START: begin
          if (rx_cnt == 16'd0) begin
            if (ser_tx === 1'b0) begin
              rx_cnt     <= UART_BIT_CYCLES[15:0] - 16'd1;
              rx_bit_idx <= 3'd0;
              rx_state   <= RX_DATA;
            end else begin
              // Pulso espúreo < medio bit: vuelve a reposo
              rx_state <= RX_IDLE;
            end
          end else begin
            rx_cnt <= rx_cnt - 16'd1;
          end
        end

        RX_DATA: begin
          if (rx_cnt == 16'd0) begin
            rx_shift <= {ser_tx, rx_shift[7:1]};
            rx_cnt   <= UART_BIT_CYCLES[15:0] - 16'd1;
            if (rx_bit_idx == 3'd7) begin
              rx_state <= RX_STOP;
            end else begin
              rx_bit_idx <= rx_bit_idx + 3'd1;
            end
          end else begin
            rx_cnt <= rx_cnt - 16'd1;
          end
        end

        RX_STOP: begin
          if (rx_cnt == 16'd0) begin
            if (uart_len < 8'd64) begin
              uart_bytes[8*uart_len[5:0]+:8] <= rx_shift;
            end
            if (uart_len < 8'd255) begin
              uart_len <= uart_len + 8'd1;
            end
            rx_state <= RX_IDLE;
          end else begin
            rx_cnt <= rx_cnt - 16'd1;
          end
        end

        default: rx_state <= RX_IDLE;
      endcase
    end
  end

  // Modo de prueba directa (golden run) sin script TCL: +STANDALONE
  integer        idx;
  integer        reg_used_cnt;
  reg            standalone_en;
  reg     [31:0] max_cycles;
  initial begin
    standalone_en = 1'b0;
    if ($value$plusargs("STANDALONE=%d", standalone_en) && standalone_en) begin
      if (!$value$plusargs("MAX_CYCLES=%d", max_cycles)) max_cycles = 32'd10000000;
      wait (resetn === 1'b1);
      while (!done_flag && !trap_flag && (cycle_cnt < max_cycles)) begin
        @(posedge clk);
      end
      $display("=== GOLDEN STANDALONE (TMR=%0d, REG_ECC=%0d, MEM_ECC=%0d) ===", ENABLE_TMR,
               ENABLE_REG_ECC, ENABLE_MEM_ECC);
      $display("  done=%0d trap=%0d warmup_cycle=%0d total_cycles=%0d", done_flag, trap_flag,
               warmup_cycle, cycle_cnt);
      $display("  final_pc=0x%08h uart_len=%0d sp_min=0x%08h (stack=%0d B)", uut.cpu.reg_pc,
               uart_len, sp_min, uut.DMEM_END - sp_min);
      // Contabiliza registros arquitectónicos x1..x31 activos durante la ventana de medida
      reg_used_cnt = 0;
      for (idx = 1; idx < 32; idx = idx + 1)
      if (reg_used_mask[idx]) reg_used_cnt = reg_used_cnt + 1;
      $display("  cpuregs_used=%0d/31 (mask=0x%08h)", reg_used_cnt, reg_used_mask);
      $write("  uart_text=\"");
      for (idx = 0; idx < uart_len && idx < 64; idx = idx + 1) begin
        if (uart_bytes[8*idx+:8] >= 8'h20 && uart_bytes[8*idx+:8] <= 8'h7E)
          $write("%c", uart_bytes[8*idx+:8]);
        else $write("\\x%02h", uart_bytes[8*idx+:8]);
      end
      $display("\"");
      $finish;
    end
  end

`ifndef VERILATOR
  // ===========================================================================
  // Mecanismo de Snapshots — Guardado y restauración completa de estado
  // ===========================================================================
  // En Vivado XSim (VIVADO_MEM_INIT, cwd=build/xsim) guarda en build/xsim/snaps/;
  // en iverilog/Verilator (cwd=raíz del repo) guarda en build/snaps/.
`ifdef VIVADO_MEM_INIT
  localparam [8*7-1:0] SNAP_PREFIX = "snaps/s";
`else
  localparam [8*13-1:0] SNAP_PREFIX = "build/snaps/s";
`endif

  // Puertos de disparo controlados desde Tcl via set_value (0->1)
  reg [     7:0] snap_slot = 8'd0;  // Indice del checkpoint para N tramos
  reg            snap_save_trig = 1'b0;  // Flanco de subida: vuelca estado a disco
  reg            snap_load_trig = 1'b0;  // Flanco de subida: restaura el estado desde disco
  reg            snap_ok = 1'b0;  // 1 = ultima operacion completada sin errores

  reg [8*64-1:0] snap_fn_imem;
  reg [8*64-1:0] snap_fn_dmem;
  reg [8*64-1:0] snap_fn_regs;
  reg [8*64-1:0] snap_fn_ff;

  // Construye 4 rutas portables Verilog-2001: "<prefijo>XY_{imem,dmem,regs,ff}.*"
  task build_snap_paths;
    input [7:0] slot;
    reg [7:0] d1;
    reg [7:0] d0;
    begin
      d1 = 8'h30 + (slot / 8'd10);  // Decenas en ASCII ('0'..'9')
      d0 = 8'h30 + (slot % 8'd10);  // Unidades en ASCII ('0'..'9')
      snap_fn_imem = {SNAP_PREFIX, d1, d0, "_imem.hex"};
      snap_fn_dmem = {SNAP_PREFIX, d1, d0, "_dmem.hex"};
      snap_fn_regs = {SNAP_PREFIX, d1, d0, "_regs.hex"};
      snap_fn_ff = {SNAP_PREFIX, d1, d0, "_ff.snap"};
    end
  endtask

  // Vuelca memorias (39b/32b con $writememh) + todos los FFs en binario 4-estados (%b)
  task save_snapshot;
    input [7:0] slot;
    integer snap_fd;
    integer snap_i;

    begin
      snap_ok = 1'b0;
      build_snap_paths(slot);

      // 1. Memorias físicas y banco de registros (preserva los 39b Hsiao si ECC=1)
      $writememh(snap_fn_imem, uut.imem.u_bram.mem);
      $writememh(snap_fn_dmem, uut.dmem.u_bram.mem);
      $writememh(snap_fn_regs, uut.cpu.cpuregs);

      // 2. Flip-flops escalares del SoC + testbench en binario 4-estados (%b):
      //    preserva 0/1/x/z bit a bit sin contaminar nibbles enteros como %h
      snap_fd = $fopen(snap_fn_ff, "w");
      if (snap_fd == 0) begin
        $display("ERROR [SNAP]: no se pudo crear %0s (existe la carpeta snaps/?)", snap_fn_ff);
      end else begin
        `define SNAP_ITEM(sig) $fwrite(snap_fd, "%b\n", sig);
        `SNAP_FF_LIST
        `undef SNAP_ITEM
        // Buffer UART (512b) troceado en 16 palabras de 32b para líneas cortas y seguras
        for (snap_i = 0; snap_i < 16; snap_i = snap_i + 1) begin
          $fwrite(snap_fd, "%b\n", uart_bytes[32*snap_i+:32]);
        end
        $fclose(snap_fd);
        snap_ok = 1'b1;
      end
    end
  endtask

  // Restaura memorias ($readmemh) + todos los FFs en el mismo orden exacto
  task load_snapshot;
    input [7:0] slot;
    integer        snap_fd;
    integer        snap_rc;
    integer        snap_i;
    reg     [31:0] snap_tmp32;
    reg            snap_err;

    begin
      snap_ok  = 1'b0;
      snap_err = 1'b0;
      build_snap_paths(slot);

      snap_fd = $fopen(snap_fn_ff, "r");
      if (snap_fd == 0) begin
        $display("ERROR [SNAP]: no se pudo abrir %0s para lectura", snap_fn_ff);
      end else begin
        // 1. Memorias físicas y banco de registros
        $readmemh(snap_fn_imem, uut.imem.u_bram.mem);
        $readmemh(snap_fn_dmem, uut.dmem.u_bram.mem);
        $readmemh(snap_fn_regs, uut.cpu.cpuregs);

        // 2. Flip-flops escalares (misma macro SNAP_FF_LIST -> orden 100% idéntico)
        `define SNAP_ITEM(s) \
  snap_rc = $fscanf(snap_fd, "%b\n", s); \
  if (snap_rc != 1) snap_err = 1'b1;
        `SNAP_FF_LIST
        `undef SNAP_ITEM
        for (snap_i = 0; snap_i < 16; snap_i = snap_i + 1) begin
          snap_rc = $fscanf(snap_fd, "%b\n", snap_tmp32);
          if (snap_rc != 1) snap_err = 1'b1;
          uart_bytes[32*snap_i+:32] = snap_tmp32;
        end
        $fclose(snap_fd);
        snap_ok = !snap_err;
      end
    end
  endtask

  // Disparadores por flanco para que XSim Tcl invoque save/load con set_value.
  // load_snapshot usa '=' fuera de flanco (t=57 ns) para que la lógica combinacional
  // se reevalúe por completo antes del siguiente posedge clk (t=65 ns).
  always @(posedge snap_save_trig) begin
    save_snapshot(snap_slot);
  end

  always @(posedge snap_load_trig) begin
    load_snapshot(snap_slot);
  end

  // ===========================================================================
  // Autotest rápido (+TEST_SNAP=1): Golden continuo vs. restaurado en C/2
  // ===========================================================================
  localparam integer SNAP_REG_W = ENABLE_REG_ECC ? 39 : 32;
  localparam integer SNAP_MEM_W = ENABLE_MEM_ECC ? 39 : 32;

  reg                      test_snap_en;
  integer                  t_i;
  integer                  t_err;
  reg     [          31:0] ref_cycles;
  reg     [          31:0] ref_pc;
  reg     [          31:0] ref_sp_min;
  reg     [          31:0] ref_reg_mask;
  reg     [          31:0] snap_c;
  reg     [           7:0] ref_ulen;
  reg     [         511:0] ref_ubytes;
  reg     [SNAP_REG_W-1:0] ref_regs        [          0:31];
  reg     [SNAP_MEM_W-1:0] ref_dmem        [0:DMEM_WORDS-1];
  reg     [          31:0] snap_max_cycles;

  initial begin
    test_snap_en = 1'b0;
    if ($value$plusargs("TEST_SNAP=%d", test_snap_en) && test_snap_en) begin
      if (!$value$plusargs("MAX_CYCLES=%d", snap_max_cycles)) snap_max_cycles = 32'd10000000;
      // --- Fase 1: Golden continuo desde ciclo 0 hasta done_flag ---
      wait (resetn === 1'b1);
      while (!done_flag && !trap_flag && (cycle_cnt < snap_max_cycles)) @(posedge clk);
      #3;
      if (!done_flag || trap_flag) begin
        $display("ERROR [TEST_SNAP]: Golden fallo (done=%0d trap=%0d)", done_flag, trap_flag);
        $finish;
      end
      ref_cycles = cycle_cnt;
      $display("[F1 Golden]   warmup=%0d cycle_cnt=%0d cpu_count_cycle=%0d", warmup_cycle,
               cycle_cnt, uut.cpu.count_cycle[31:0]);
      ref_pc       = uut.cpu.reg_pc;
      ref_sp_min   = sp_min;
      ref_reg_mask = reg_used_mask;
      ref_ulen     = uart_len;
      ref_ubytes   = uart_bytes;
      for (t_i = 0; t_i < 32; t_i = t_i + 1) ref_regs[t_i] = uut.cpu.cpuregs[t_i];
      for (t_i = 0; t_i < DMEM_WORDS; t_i = t_i + 1) ref_dmem[t_i] = uut.dmem.u_bram.mem[t_i];

      // Punto de corte exacto a mitad de la ventana activa (C/2)
      snap_c = warmup_cycle + ((ref_cycles - warmup_cycle) / 32'd2);

      // --- Fase 2: Reinicio limpio, avance hasta C/2 y volcado del snapshot ---
      for (t_i = 0; t_i < DMEM_WORDS; t_i = t_i + 1) uut.dmem.u_bram.mem[t_i] = 0;
      for (t_i = 0; t_i < 32; t_i = t_i + 1) uut.cpu.cpuregs[t_i] = 0;
      @(negedge clk);
      resetn = 1'b0;
      repeat (5) @(posedge clk);
      @(negedge clk);
      resetn = 1'b1;

      while (cycle_cnt < snap_c) @(posedge clk);
      #3;
      snap_slot      = 8'd0;
      snap_save_trig = 1'b1;
      $display("[F2 Save]     warmup=%0d cycle_cnt=%0d cpu_count_cycle=%0d", warmup_cycle,
               cycle_cnt, uut.cpu.count_cycle[31:0]);
      #1;
      snap_save_trig = 1'b0;
      if (!snap_ok) begin
        $display("ERROR [TEST_SNAP]: save_snapshot fallo en ciclo %0d", snap_c);
        $finish;
      end

      // --- Fase 3: Reinicio + borrado total de memorias + restauracion + fin ---
      @(negedge clk);
      resetn = 1'b0;
      repeat (5) @(posedge clk);
      @(negedge clk);
      resetn = 1'b1;
      // Borramos IMEM, DMEM y cpuregs para garantizar que load_snapshot los repone todos
      for (t_i = 0; t_i < IMEM_WORDS; t_i = t_i + 1) uut.imem.u_bram.mem[t_i] = 0;
      for (t_i = 0; t_i < DMEM_WORDS; t_i = t_i + 1) uut.dmem.u_bram.mem[t_i] = 0;
      for (t_i = 0; t_i < 32; t_i = t_i + 1) uut.cpu.cpuregs[t_i] = 0;

      @(posedge clk);
      #2;  // Misma fase que XSim (2 ns tras posedge clk, 8 ns antes del siguiente flanco)
      snap_slot      = 8'd0;
      snap_load_trig = 1'b1;
      #1;
      snap_load_trig = 1'b0;
      if (!snap_ok) begin
        $display("ERROR [TEST_SNAP]: load_snapshot fallo");
        $finish;
      end

      while (!done_flag && !trap_flag && (cycle_cnt < ref_cycles + 32'd100)) @(posedge clk);
      #3;

      // --- Fase 4: Comparacion bit a bit en 4 estados (===) ---
      t_err = 0;
      $display("[F3 Restored] warmup=%0d cycle_cnt=%0d cpu_count_cycle=%0d", warmup_cycle,
               cycle_cnt, uut.cpu.count_cycle[31:0]);
      if (cycle_cnt !== ref_cycles) begin
        $display("DIFF cycle_cnt: %0d vs %0d", cycle_cnt, ref_cycles);
        t_err = t_err + 1;
      end
      if (uut.cpu.reg_pc !== ref_pc) begin
        $display("DIFF reg_pc: 0x%08h vs 0x%08h", uut.cpu.reg_pc, ref_pc);
        t_err = t_err + 1;
      end
      if (uart_len !== ref_ulen || uart_bytes !== ref_ubytes) begin
        $display("DIFF UART: len=%0d vs %0d", uart_len, ref_ulen);
        t_err = t_err + 1;
      end
      if (sp_min !== ref_sp_min || reg_used_mask !== ref_reg_mask) begin
        $display("DIFF perfilado: sp_min=0x%08h(ref 0x%08h) mask=0x%08h(ref 0x%08h)", sp_min,
                 ref_sp_min, reg_used_mask, ref_reg_mask);
        t_err = t_err + 1;
      end
      for (t_i = 1; t_i < 32; t_i = t_i + 1) begin
        if (uut.cpu.cpuregs[t_i] !== ref_regs[t_i]) begin
          $display("DIFF cpuregs[%0d]: 0x%h vs 0x%h", t_i, uut.cpu.cpuregs[t_i], ref_regs[t_i]);
          t_err = t_err + 1;
        end
      end
      for (t_i = 0; t_i < DMEM_WORDS; t_i = t_i + 1) begin
        if (uut.dmem.u_bram.mem[t_i] !== ref_dmem[t_i]) begin
          $display("DIFF dmem[%0d]: 0x%h vs 0x%h", t_i, uut.dmem.u_bram.mem[t_i], ref_dmem[t_i]);
          t_err = t_err + 1;
        end
      end

      if (t_err == 0)
        $display(
            "PASS [TEST_SNAP]: 0 diferencias bit a bit (C_snap=%0d -> final=%0d)", snap_c, cycle_cnt
        );
      else $display("FAIL [TEST_SNAP]: %0d diferencias encontradas", t_err);
      $finish;
    end
  end
`endif

endmodule

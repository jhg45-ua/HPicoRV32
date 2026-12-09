// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       tb_soc.v
// Descripción:  Banco integral del SoC (TMR, ECC cpuregs/IMEM/DMEM y protección Harvard W^X)
// Reloj/Reset:  clk simulado a 100 MHz | resetn activo bajo
// =============================================================================

`timescale 1ns / 1ps

`ifndef DEF_IMEM_WORDS
`define DEF_IMEM_WORDS 8192
`endif
`ifndef DEF_DMEM_WORDS
`define DEF_DMEM_WORDS 2048
`endif

module tb_soc;

  reg clk = 1'b1;
  always #5 clk = ~clk;  // Reloj de 100 MHz (período de 10 ns)

  reg         resetn = 1'b0;

  wire        trap;
  wire [14:0] leds;
  wire        ser_tx;
  reg         ser_rx = 1'b1;  // Nivel en reposo de UART es alto

  soc #(
      .IMEM_WORDS(`DEF_IMEM_WORDS),
      .DMEM_WORDS(`DEF_DMEM_WORDS)
  ) uut (
      .clk   (clk),
      .resetn(resetn),
      .trap  (trap),
      .leds  (leds),
      .ser_tx(ser_tx),
      .ser_rx(ser_rx)
  );

  initial begin
    $dumpfile("build/dump.vcd");
    $dumpvars(0, tb_soc);
  end

  // Decodificador UART RX virtual (115200 baudios @ 100 MHz -> 868 ciclos/bit)
  localparam integer BIT_CYCLES = 868;
  localparam integer HALF_BIT   = 434;
  reg [7:0] uart_buf;
  reg [7:0] uart_line[0:255];
  reg [7:0] last_uart_line[0:255];
  integer uart_len = 0;
  integer last_uart_len = 0;
  integer uart_line_cnt = 0;
  integer k;

  always begin
    wait (uut.sys_resetn === 1'b1);
    @(negedge ser_tx);
    repeat (HALF_BIT) @(posedge clk);
    repeat (8) begin
      repeat (BIT_CYCLES) @(posedge clk);
      uart_buf = {ser_tx, uart_buf[7:1]};
    end
    repeat (BIT_CYCLES) @(posedge clk);
    if (uart_buf == 8'h0a) begin
      $write("[UART] ");
      for (k = 0; k < uart_len; k = k + 1) begin
        $write("%c", uart_line[k]);
        last_uart_line[k] = uart_line[k];
      end
      $write("\n");
      $fflush;
      if (uart_len > 0) begin
        last_uart_len <= uart_len;
        uart_line_cnt <= uart_line_cnt + 1;
      end
      uart_len = 0;
    end else if (uart_buf != 8'h0d) begin
      if (uart_len < 256) begin
        uart_line[uart_len] = uart_buf;
        uart_len = uart_len + 1;
      end
    end
  end

  function [7:0] hex_ascii;
    input [3:0] nibble;
    begin
      hex_ascii = (nibble < 4'd10) ? (8'h30 + {4'd0, nibble}) : (8'h41 + {4'd0, nibble} - 8'd10);
    end
  endfunction

  // Espera hasta 'max_lines' líneas no vacías por UART buscando 'exp_prefix'
  // (reutiliza el truco de saltar relleno 8'h00). Si check_epc=1, verifica los 8 dígitos hex de exp_epc.
  task wait_uart_diag;
    input [8*48-1:0] exp_prefix;
    input [31:0] exp_epc;
    input check_epc;
    input integer max_lines;
    integer       seen;
    integer       prev_cnt;
    integer       i;
    integer       n;
    integer       pos;
    reg     [7:0] exp_ch;
    reg           matched;
    begin
      matched = 1'b0;
      for (seen = 0; seen < max_lines && !matched; seen = seen + 1) begin
        prev_cnt = uart_line_cnt;
        while (uart_line_cnt === prev_cnt) @(posedge clk);
        matched = 1'b1;
        pos = 0;
        for (i = 47; i >= 0; i = i - 1) begin
          exp_ch = exp_prefix[8*i+:8];
          if (exp_ch != 8'h00) begin
            if (pos >= last_uart_len || last_uart_line[pos] !== exp_ch) begin
              matched = 1'b0;
            end
            pos = pos + 1;
          end
        end
        if (matched && check_epc) begin
          for (n = 0; n < 8; n = n + 1) begin
            exp_ch = hex_ascii(exp_epc[28-4*n+:4]);
            if (pos + n >= last_uart_len || last_uart_line[pos+n] !== exp_ch) begin
              matched = 1'b0;
            end
          end
        end
      end
      if (!matched) begin
        $display(
            "[UART FAIL @ %0t ns] No se recibio el mensaje esperado (EPC=0x%08h) tras %0d lineas.",
            $time, exp_epc, max_lines);
        $finish;
      end
    end
  endtask

  // Monitor de cambios en el registro de LEDs tras liberar el reset interno
  always @(leds) begin
    if (uut.sys_resetn === 1'b1) begin
      $display("[%0t ns] LEDs = 15'b%015b (0x%04h)", $time, leds, leds);
    end
  end

  reg expect_trap = 1'b0;

  // Aborta inmediatamente si la CPU entra en estado trap no esperado
  always @(posedge clk) begin
    if (uut.sys_resetn && trap && !expect_trap) begin
      $display("\n[SIM ERROR] La CPU activó TRAP inesperado en %0t ns", $time);
      $finish;
    end
  end

  // Límite de seguridad (200 ms @ 100 MHz)
  initial begin
    repeat (20000000) @(posedge clk);
    $display("\n[SIM FIN] Timeout alcanzado limpiamente sin trap.");
    $finish;
  end

  // target: 0..2 -> reg_pc_r0..r2 | 3..5 -> reg_next_pc_r0..r2
  task inject_pc_seu;
    input integer target;
    input [31:0] mask;
    reg [31:0] golden;
    reg [31:0] cnt_before;
    begin
      @(negedge clk);
      golden = (target < 3) ? uut.cpu.reg_pc : uut.cpu.reg_next_pc;
      cnt_before = uut.cpu.count_tmr_pc;

      case (target)
        0: uut.cpu.reg_pc_r0 = uut.cpu.reg_pc_r0 ^ mask;
        1: uut.cpu.reg_pc_r1 = uut.cpu.reg_pc_r1 ^ mask;
        2: uut.cpu.reg_pc_r2 = uut.cpu.reg_pc_r2 ^ mask;
        3: uut.cpu.reg_next_pc_r0 = uut.cpu.reg_next_pc_r0 ^ mask;
        4: uut.cpu.reg_next_pc_r1 = uut.cpu.reg_next_pc_r1 ^ mask;
        5: uut.cpu.reg_next_pc_r2 = uut.cpu.reg_next_pc_r2 ^ mask;
      endcase

      #1;
      if (((target < 3) ? uut.cpu.reg_pc : uut.cpu.reg_next_pc) !== golden ||
          uut.cpu.tmr_pc_err !== 1'b1) begin
        $display("[SEU FAIL] PC target=%0d @ %0t ns: votacion incorrecta", target, $time);
        $finish;
      end

      @(posedge clk);
      #1;
      if (uut.cpu.reg_pc_r0 !== uut.cpu.reg_pc_r1 ||
          uut.cpu.reg_pc_r1 !== uut.cpu.reg_pc_r2 ||
          uut.cpu.reg_next_pc_r0 !== uut.cpu.reg_next_pc_r1 ||
          uut.cpu.reg_next_pc_r1 !== uut.cpu.reg_next_pc_r2 ||
          uut.cpu.tmr_pc_err !== 1'b0 ||
          uut.cpu.count_tmr_pc !== cnt_before + 1) begin
        $display("[SEU FAIL] PC target=%0d @ %0t ns: fallo en self-healing/CSR", target, $time);
        $finish;
      end

      $display("[SEU PASS @ %0t ns] PC target=%0d mask=0x%08h | count_tmr_pc=%0d", $time, target,
               mask, uut.cpu.count_tmr_pc);
    end
  endtask

  // target: 0..2 -> cpu_state_r0..r2 (8b) | 3..5 -> mem_state_r0..r2 (2b) | 6..8 -> latched_rd_r0..r2 (5b)
  task inject_ctrl_seu;
    input integer target;
    input [7:0] mask;
    reg [ 7:0] golden;
    reg [31:0] cnt_before;
    begin
      @(negedge clk);
      golden = (target < 3) ? uut.cpu.cpu_state :
               (target < 6) ? {6'b0, uut.cpu.mem_state} :
                              {3'b0, uut.cpu.latched_rd};
      cnt_before = uut.cpu.count_tmr_ctrl;

      case (target)
        0: uut.cpu.cpu_state_r0 = uut.cpu.cpu_state_r0 ^ mask;
        1: uut.cpu.cpu_state_r1 = uut.cpu.cpu_state_r1 ^ mask;
        2: uut.cpu.cpu_state_r2 = uut.cpu.cpu_state_r2 ^ mask;
        3: uut.cpu.mem_state_r0 = uut.cpu.mem_state_r0 ^ mask[1:0];
        4: uut.cpu.mem_state_r1 = uut.cpu.mem_state_r1 ^ mask[1:0];
        5: uut.cpu.mem_state_r2 = uut.cpu.mem_state_r2 ^ mask[1:0];
        6: uut.cpu.latched_rd_r0 = uut.cpu.latched_rd_r0 ^ mask[4:0];
        7: uut.cpu.latched_rd_r1 = uut.cpu.latched_rd_r1 ^ mask[4:0];
        8: uut.cpu.latched_rd_r2 = uut.cpu.latched_rd_r2 ^ mask[4:0];
      endcase

      #1;
      if (((target < 3) ? uut.cpu.cpu_state :
           (target < 6) ? {6'b0, uut.cpu.mem_state} :
                          {3'b0, uut.cpu.latched_rd}) !== golden ||
          uut.cpu.tmr_ctrl_err !== 1'b1) begin
        $display("[SEU FAIL] CTRL target=%0d @ %0t ns: votacion incorrecta", target, $time);
        $finish;
      end

      @(posedge clk);
      #1;
      if (uut.cpu.cpu_state_r0  !== uut.cpu.cpu_state_r1  ||
          uut.cpu.cpu_state_r1  !== uut.cpu.cpu_state_r2  ||
          uut.cpu.mem_state_r0  !== uut.cpu.mem_state_r1  ||
          uut.cpu.mem_state_r1  !== uut.cpu.mem_state_r2  ||
          uut.cpu.latched_rd_r0 !== uut.cpu.latched_rd_r1 ||
          uut.cpu.latched_rd_r1 !== uut.cpu.latched_rd_r2 ||
          uut.cpu.tmr_ctrl_err  !== 1'b0                  ||
          uut.cpu.count_tmr_ctrl !== cnt_before + 1) begin
        $display("[SEU FAIL] CTRL target=%0d @ %0t ns: fallo en self-healing/CSR", target, $time);
        $finish;
      end

      $display("[SEU PASS @ %0t ns] CTRL target=%0d mask=0x%02h | count_tmr_ctrl=%0d", $time,
               target, mask, uut.cpu.count_tmr_ctrl);
    end
  endtask

  // Inyecta un error de 1 bit en el registro rs1 activo y verifica corrección + auto-scrubbing
  task inject_reg_sbe;
    input integer bit_pos;
    reg [ 4:0] target_reg;
    reg [38:0] golden_word;
    reg [31:0] golden_data;
    reg [31:0] cnt_before;
    begin
      @(negedge clk);
      while (uut.cpu.reg_uses_rs1 !== 1'b1) @(negedge clk);

      target_reg = uut.cpu.decoded_rs1;
      golden_word = uut.cpu.cpuregs[target_reg];
      golden_data = uut.cpu.cpuregs_rs1;
      cnt_before = uut.cpu.count_ecc_reg_sbu;

      uut.cpu.cpuregs[target_reg] = golden_word ^ (39'd1 << bit_pos);

      #1;
      if (uut.cpu.cpuregs_rs1 !== golden_data ||
          uut.cpu.regs_sbe1   !== 1'b1        ||
          uut.cpu.regs_dbe1   !== 1'b0        ||
          uut.cpu.cpuregs_scrub1 !== 1'b1) begin
        $display("[ECC FAIL] SBE bit=%0d x%0d @ %0t ns: fallo en correccion combinacional",
                 bit_pos, target_reg, $time);
        $finish;
      end

      @(posedge clk);
      #1;
      if (uut.cpu.cpuregs[target_reg] !== golden_word ||
        uut.cpu.count_ecc_reg_sbu   !== cnt_before + 1 ||
        trap !== 1'b0 || uut.cpu.trap_active !== 1'b0 || uut.u_fatal_tx.busy_o !== 1'b0) begin
        $display("[ECC FAIL] SBE bit=%0d x%0d @ %0t ns: fallo en auto-scrubbing/CSR", bit_pos,
                 target_reg, $time);
        $finish;
      end

      $display("[ECC PASS @ %0t ns] SBE x%0d bit=%0d | count_ecc_reg_sbu=%0d", $time, target_reg,
               bit_pos, uut.cpu.count_ecc_reg_sbu);
    end
  endtask

  // Comprueba que un DBE en rs2 especulativo NO dispara trap ni falsa telemetría
  task check_reg_dbe_speculative;
    input [38:0] mask2;
    reg [ 4:0] target_reg;
    reg [38:0] golden_word;
    reg [31:0] cnt_before;
    begin
      @(negedge clk);
      while (!(uut.cpu.cpu_state == uut.cpu.cpu_state_ld_rs1 &&
               uut.cpu.reg_uses_rs2 === 1'b0 &&
               uut.cpu.decoded_rs2 != 5'd0 &&
               uut.cpu.decoded_rs2 != uut.cpu.decoded_rs1))
      @(negedge clk);

      target_reg = uut.cpu.decoded_rs2;
      golden_word = uut.cpu.cpuregs[target_reg];
      cnt_before = uut.cpu.count_ecc_reg_dbu;

      uut.cpu.cpuregs[target_reg] = golden_word ^ mask2;

      #1;
      if (uut.cpu.regs_dbe2 !== 1'b1 || uut.cpu.reg_dbe_event !== 1'b0) begin
        $display("[ECC FAIL] DBE especulativo x%0d @ %0t ns: filtro no bloqueo el falso positivo",
                 target_reg, $time);
        $finish;
      end

      @(posedge clk);
      #1;
      // Restaura el registro para no contaminar lecturas legítimas posteriores
      uut.cpu.cpuregs[target_reg] = golden_word;

      if (uut.cpu.count_ecc_reg_dbu !== cnt_before || trap !== 1'b0) begin
        $display("[ECC FAIL] DBE especulativo x%0d @ %0t ns: contador o trap alterado", target_reg,
                 $time);
        $finish;
      end

      $display("[ECC PASS @ %0t ns] Falso positivo bloqueado en rs2 especulativo (x%0d)", $time,
               target_reg);
    end
  endtask

  // Inyecta un error doble real en rs1 consumido y verifica trap controlado + DBU=1
  task inject_reg_dbe_fatal;
    input [38:0] mask2;
    reg [ 4:0] target_reg;
    reg [38:0] golden_word;
    reg [31:0] cnt_before;
    reg [31:0] expected_epc;
    begin
      @(negedge clk);
      while (uut.cpu.reg_uses_rs1 !== 1'b1) @(negedge clk);

      target_reg = uut.cpu.decoded_rs1;
      golden_word = uut.cpu.cpuregs[target_reg];
      cnt_before = uut.cpu.count_ecc_reg_dbu;
      expected_epc = uut.cpu.reg_pc;

      uut.cpu.cpuregs[target_reg] = golden_word ^ mask2;

      #1;
      if (uut.cpu.regs_dbe1 !== 1'b1 || uut.cpu.reg_dbe_event !== 1'b1) begin
        $display("[ECC FAIL] DBE fatal x%0d @ %0t ns: no detectado", target_reg, $time);
        $finish;
      end

      // Ciclo 1: salta a cpu_state_trap y cuenta +1; Ciclos 2..5: activa trap=1 sin recontar
      repeat (5) @(posedge clk);
      #1;
      if (trap !== 1'b1 ||
          uut.cpu.cpu_state         !== uut.cpu.cpu_state_trap ||
          uut.cpu.count_ecc_reg_dbu !== cnt_before + 1         ||
          uut.cpu.mem_valid         !== 1'b0                   ||
          uut.cpu.trap_cause        !== 4'd7                   ||
          uut.cpu.trap_epc          !== expected_epc           ||
          uut.u_fatal_tx.busy_o     !== 1'b1) begin
        $display("[ECC FAIL] DBE fatal x%0d @ %0t ns: trap=%b cause=%0d epc=%h busy=%b", target_reg,
                 $time, trap, uut.cpu.trap_cause, uut.cpu.trap_epc, uut.u_fatal_tx.busy_o);
        $finish;
      end
      wait_uart_diag("[HPicoRV32 FATAL] CAUSE=00000007 EPC=", expected_epc, 1'b1, 4);
      repeat (BIT_CYCLES) @(posedge clk);
      // Restaura LUTRAM cpuregs (sin reset síncrono) antes de posibles pruebas tras apply_reset
      uut.cpu.cpuregs[target_reg] = golden_word;
      $display(
          "[ECC PASS @ %0t ns] DBE fatal x%0d -> Hard-Trap CAUSE=7 EPC=0x%08h + UART OK | count_ecc_reg_dbu=%0d",
          $time, target_reg, expected_epc, uut.cpu.count_ecc_reg_dbu);
    end
  endtask

  // Inyecta SBE en la siguiente lectura de IMEM y verifica corrección + auto-scrubbing
  task inject_imem_sbe;
    input integer bit_pos;
    integer target_addr;
    reg [38:0] golden_word;
    reg [31:0] cnt_before;
    begin
      @(negedge clk);
      while (!(uut.imem.state === 3'd0 && uut.imem.start_access === 1'b1)) @(negedge clk);

      target_addr = uut.imem_word_addr;
      golden_word = uut.imem.u_bram.mem[target_addr];
      cnt_before = uut.count_ecc_imem_sbu;

      uut.imem.u_bram.mem[target_addr] = golden_word ^ (39'd1 << bit_pos);

      @(posedge clk);  // T0: BRAM lee palabra corrupta
      @(posedge clk);  // T1: decodifica y activa imem_sbe
      #1;
      if (uut.imem_sbe !== 1'b1 || uut.imem_dbe !== 1'b0 ||
          uut.imem_rdata !== golden_word[31:0] || uut.imem_ready !== 1'b0) begin
        $display("[ECC FAIL] IMEM SBE addr=0x%03h bit=%0d @ %0t ns", target_addr, bit_pos, $time);
        $finish;
      end

      @(posedge clk);  // T2: auto-scrubbing escribe en BRAM + libera bus
      #1;
      if (uut.imem.u_bram.mem[target_addr] !== golden_word ||
        uut.imem_ready !== 1'b1 ||
        uut.count_ecc_imem_sbu !== cnt_before + 1 ||
        trap !== 1'b0 || uut.cpu.trap_active !== 1'b0 || uut.u_fatal_tx.busy_o !== 1'b0) begin
        $display("[ECC FAIL] IMEM SBE scrub addr=0x%03h @ %0t ns", target_addr, $time);
        $finish;
      end

      $display("[ECC PASS @ %0t ns] IMEM SBE addr=0x%03h bit=%0d | count_ecc_imem_sbu=%0d", $time,
               target_addr, bit_pos, uut.count_ecc_imem_sbu);
    end
  endtask

  // Inyecta SBE en la siguiente lectura de DMEM y verifica corrección + auto-scrubbing
  task inject_dmem_sbe;
    input integer bit_pos;
    integer target_addr;
    reg [38:0] golden_word;
    reg [31:0] cnt_before;
    begin
      @(negedge clk);
      while (!(uut.dmem.state === 3'd0 &&
               uut.dmem.start_access === 1'b1 &&
               uut.mem_wstrb === 4'b0000))
      @(negedge clk);

      target_addr = uut.dmem_word_addr;
      golden_word = uut.dmem.u_bram.mem[target_addr];
      cnt_before = uut.count_ecc_dmem_sbu;

      uut.dmem.u_bram.mem[target_addr] = golden_word ^ (39'd1 << bit_pos);

      @(posedge clk);  // T0: BRAM lee palabra corrupta
      @(posedge clk);  // T1: decodifica y activa dmem_sbe
      #1;
      if (uut.dmem_sbe !== 1'b1 || uut.dmem_dbe !== 1'b0 ||
          uut.dmem_rdata !== golden_word[31:0] || uut.dmem_ready !== 1'b0) begin
        $display("[ECC FAIL] DMEM SBE addr=0x%03h bit=%0d @ %0t ns", target_addr, bit_pos, $time);
        $finish;
      end

      @(posedge clk);  // T2: auto-scrubbing escribe en BRAM + libera bus
      #1;
      if (uut.dmem.u_bram.mem[target_addr] !== golden_word ||
        uut.dmem_ready !== 1'b1 ||
        uut.count_ecc_dmem_sbu !== cnt_before + 1 ||
        trap !== 1'b0 || uut.cpu.trap_active !== 1'b0 || uut.u_fatal_tx.busy_o !== 1'b0) begin
        $display("[ECC FAIL] DMEM SBE scrub addr=0x%03h @ %0t ns", target_addr, $time);
        $finish;
      end

      $display("[ECC PASS @ %0t ns] DMEM SBE addr=0x%03h bit=%0d | count_ecc_dmem_sbu=%0d", $time,
               target_addr, bit_pos, uut.count_ecc_dmem_sbu);
    end
  endtask

  // Resetea el SoC y limpia expect_trap solo tras caer sys_resetn (evita falsa alarma)
  task apply_reset;
    begin
      @(negedge clk);
      resetn = 1'b0;
      wait (uut.sys_resetn === 1'b0);
      expect_trap = 1'b0;
      uart_len = 0;
      repeat (10) @(posedge clk);
      @(negedge clk);
      resetn = 1'b1;
      wait (uut.sys_resetn === 1'b1);
    end
  endtask

  // Inyecta DBE fatal en lectura de IMEM -> verifica trap=1 y contador MMIO=1
  task inject_imem_dbe_fatal;
    input [38:0] mask2;
    integer target_addr;
    reg [38:0] golden_word;
    reg [31:0] cnt_before;
    reg [31:0] expected_epc;
    begin
      @(negedge clk);
      while (!(uut.imem.state === 3'd0 && uut.imem.start_access === 1'b1)) @(negedge clk);

      target_addr = uut.imem_word_addr;
      golden_word = uut.imem.u_bram.mem[target_addr];
      cnt_before = uut.count_ecc_imem_dbu;
      expected_epc = uut.mem_addr;

      uut.imem.u_bram.mem[target_addr] = golden_word ^ mask2;

      @(posedge clk);  // T0: BRAM lee palabra corrupta
      @(posedge clk);  // T1: imem_dbe=1 y ready=1
      #1;
      if (uut.imem_dbe !== 1'b1 || uut.imem_sbe !== 1'b0 || uut.imem_ready !== 1'b1 ||
          uut.imem.u_bram.mem[target_addr] !== (golden_word ^ mask2)) begin
        $display("[ECC FAIL] IMEM DBE addr=0x%03h @ %0t ns", target_addr, $time);
        $finish;
      end

      @(posedge clk);  // T2: soc registra ecc_fault_r y CPU entra en cpu_state_trap con pulse=1
      @(posedge clk);  // T3: u_fatal_tx arranca transmisión (busy_o=1) y cpu.trap=1
      #1;
      if (trap !== 1'b1 ||
          uut.count_ecc_imem_dbu !== cnt_before + 1 ||
          uut.cpu.cpu_state      !== uut.cpu.cpu_state_trap ||
          uut.cpu.trap_cause     !== 4'd6 ||
          uut.cpu.trap_epc       !== expected_epc ||
          uut.u_fatal_tx.busy_o  !== 1'b1) begin
        $display("[ECC FAIL] IMEM DBE trap=%b dbu=%0d cause=%0d epc=%h busy=%b @ %0t ns", trap,
                 uut.count_ecc_imem_dbu, uut.cpu.trap_cause, uut.cpu.trap_epc,
                 uut.u_fatal_tx.busy_o, $time);
        $finish;
      end

      wait_uart_diag("[HPicoRV32 FATAL] CAUSE=00000006 EPC=", expected_epc, 1'b1, 4);
      repeat (BIT_CYCLES) @(posedge clk);

      // Restaura IMEM antes del siguiente reset para probar DMEM limpio
      uut.imem.u_bram.mem[target_addr] = golden_word;
      $display(
          "[ECC PASS @ %0t ns] IMEM DBE fatal addr=0x%03h -> Hard-Trap CAUSE=6 EPC=0x%08h + UART OK | imem_dbu=%0d",
          $time, target_addr, expected_epc, uut.count_ecc_imem_dbu);
    end
  endtask

  // Inyecta DBE fatal en lectura de DMEM -> verifica trap=1 y contador MMIO=1
  task inject_dmem_dbe_fatal;
    input [38:0] mask2;
    integer target_addr;
    reg [38:0] golden_word;
    reg [31:0] cnt_before;
    reg [31:0] expected_epc;
    begin
      @(negedge clk);
      while (!(uut.dmem.state === 3'd0 &&
               uut.dmem.start_access === 1'b1 &&
               uut.mem_wstrb === 4'b0000))
      @(negedge clk);

      target_addr = uut.dmem_word_addr;
      golden_word = uut.dmem.u_bram.mem[target_addr];
      cnt_before = uut.count_ecc_dmem_dbu;
      expected_epc = uut.cpu.reg_pc;

      uut.dmem.u_bram.mem[target_addr] = golden_word ^ mask2;

      @(posedge clk);  // T0: BRAM lee palabra corrupta
      @(posedge clk);  // T1: dmem_dbe=1 y ready=1
      #1;
      if (uut.dmem_dbe !== 1'b1 || uut.dmem_sbe !== 1'b0 || uut.dmem_ready !== 1'b1) begin
        $display("[ECC FAIL] DMEM DBE addr=0x%03h @ %0t ns", target_addr, $time);
        $finish;
      end

      @(posedge clk);  // T2: soc registra ecc_fault_r -> trap=1, incrementa DBU y CPU salta a 0x10
      #1;
      if (trap !== 1'b1 || uut.count_ecc_dmem_dbu !== cnt_before + 1 ||
          uut.cpu.trap_active !== 1'b1 || uut.cpu.trap_cause !== 4'd5 ||
          uut.cpu.reg_pc !== 32'h0000_0010) begin
        $display("[ECC FAIL] DMEM DBE trap=%b dbu=%0d active=%b cause=%0d pc=%h @ %0t ns", trap,
                 uut.count_ecc_dmem_dbu, uut.cpu.trap_active, uut.cpu.trap_cause, uut.cpu.reg_pc,
                 $time);
        $finish;
      end

      // Verifica que trap_handler() en C se ejecuta, lee CSR 0xCC5=5 y señaliza LEDs = 0x7005
      wait (leds === 15'h7005);

      // Verifica el informe por UART desde trap_handler() en C, la parada final con trap_halt()
      // y que el emisor hardware NO dispara un mensaje duplicado (trap_uart_logged_r=1)
      wait_uart_diag("[HPicoRV32 TRAP] CAUSE=00000005 EPC=", expected_epc, 1'b1, 4);
      wait (uut.cpu.cpu_state === uut.cpu.cpu_state_trap);
      repeat (5) @(posedge clk);
      #1;
      if (uut.u_fatal_tx.busy_o !== 1'b0 || uut.trap_uart_logged_r !== 1'b1) begin
        $display("[ECC FAIL] DMEM DBE disparo emisor fatal duplicado (busy=%b logged=%b) @ %0t ns",
                 uut.u_fatal_tx.busy_o, uut.trap_uart_logged_r, $time);
        $finish;
      end
      repeat (BIT_CYCLES) @(posedge clk);

      // Restaura DMEM antes del siguiente reset para las pruebas Harvard W^X
      uut.dmem.u_bram.mem[target_addr] = golden_word;
      $display(
          "[ECC PASS @ %0t ns] DMEM DBE fatal addr=0x%03h -> Soft-Trap CAUSE=5 EPC=0x%08h + UART + Halt sin duplicado | dmem_dbu=%0d",
          $time, target_addr, expected_epc, uut.count_ecc_dmem_dbu);
    end
  endtask

  // Comprueba que un fetch de instrucción en DMEM (DMEM_BASE) activa harv_fault_r, trap=1 y Soft-Trap CAUSE=4
  task check_harvard_exec_dmem;
    begin
      @(negedge clk);
      while (!(uut.cpu.mem_la_read === 1'b1 &&
               (uut.cpu.mem_do_rinst === 1'b1 || uut.cpu.mem_do_prefetch === 1'b1) &&
               !(uut.cpu.latched_store && uut.cpu.latched_branch)))
      @(negedge clk);

      uut.cpu.reg_next_pc_r0 = uut.DMEM_BASE;
      uut.cpu.reg_next_pc_r1 = uut.DMEM_BASE;
      uut.cpu.reg_next_pc_r2 = uut.DMEM_BASE;

      #1;
      if (uut.cpu.mem_la_addr !== uut.DMEM_BASE) begin
        $display("[HARV FAIL] Fetch DMEM @ %0t ns: mem_la_addr=%h", $time, uut.cpu.mem_la_addr);
        $finish;
      end

      @(posedge clk);  // T0: el bus expone mem_valid=1, mem_instr=1, mem_addr=DMEM_BASE
      #1;
      if (uut.mem_valid !== 1'b1 || uut.mem_instr !== 1'b1 ||
          uut.mem_addr !== uut.DMEM_BASE || uut.harv_err !== 1'b1 ||
          uut.dmem_sel !== 1'b0 || uut.imem_sel !== 1'b0) begin
        $display("[HARV FAIL] Fetch DMEM T0 @ %0t ns: valid=%b instr=%b addr=%h harv_err=%b",
                 $time, uut.mem_valid, uut.mem_instr, uut.mem_addr, uut.harv_err);
        $finish;
      end

      @(posedge clk);  // T1: soc enclava harv_fault_r -> trap=1 y responde mem_ready=1
      #1;
      if (uut.harv_fault_r !== 1'b1 || trap !== 1'b1 || uut.mem_ready !== 1'b1) begin
        $display("[HARV FAIL] Fetch DMEM T1 @ %0t ns: harv_fault=%b trap=%b ready=%b", $time,
                 uut.harv_fault_r, trap, uut.mem_ready);
        $finish;
      end

      @(posedge clk);  // T2: CPU captura EPC=DMEM_BASE, CAUSE=4 y redirige a 0x0000_0010
      #1;
      if (uut.cpu.trap_active !== 1'b1 || uut.cpu.trap_cause !== 4'd4 ||
          uut.cpu.trap_epc !== uut.DMEM_BASE || uut.cpu.reg_pc !== 32'h0000_0010) begin
        $display("[HARV FAIL] Fetch DMEM T2 @ %0t ns: active=%b cause=%0d epc=%h pc=%h", $time,
                 uut.cpu.trap_active, uut.cpu.trap_cause, uut.cpu.trap_epc, uut.cpu.reg_pc);
        $finish;
      end

      wait (leds === 15'h7004);
      $display(
          "[HARV PASS @ %0t ns] Fetch en DMEM (0x%08h) -> Soft-Trap CAUSE=4 EPC=0x%08h LEDs=0x%04h",
          $time, uut.DMEM_BASE, uut.cpu.trap_epc, leds);
    end
  endtask

  // Comprueba que una escritura hacia IMEM (0x0000_0000) queda bloqueada, activa trap=1 y Soft-Trap CAUSE=4
  task check_harvard_write_imem;
    reg [38:0] golden_imem0;
    reg [31:0] expected_epc;
    begin
      @(negedge clk);
      while (uut.cpu.mem_la_write !== 1'b1) @(negedge clk);

      golden_imem0 = uut.imem.u_bram.mem[0];
      expected_epc = uut.cpu.reg_pc;
      uut.cpu.reg_op1 = 32'h0000_0000;

      #1;
      if (uut.cpu.mem_la_addr !== 32'h0000_0000) begin
        $display("[HARV FAIL] Escritura IMEM @ %0t ns: mem_la_addr=%h", $time, uut.cpu.mem_la_addr);
        $finish;
      end

      @(posedge clk);  // T0: el bus expone mem_valid=1, wstrb!=0, mem_addr=0x0000
      #1;
      if (uut.mem_valid !== 1'b1 || (|uut.mem_wstrb) !== 1'b1 ||
          uut.mem_addr !== 32'h0000_0000 || uut.harv_err !== 1'b1 ||
          uut.imem_sel !== 1'b0 || uut.dmem_sel !== 1'b0) begin
        $display("[HARV FAIL] Escritura IMEM T0 @ %0t ns: valid=%b wstrb=%b addr=%h harv_err=%b",
                 $time, uut.mem_valid, uut.mem_wstrb, uut.mem_addr, uut.harv_err);
        $finish;
      end

      @(posedge clk);  // T1: soc enclava harv_fault_r -> trap=1, mem_ready=1 e IMEM intacta
      #1;
      if (uut.harv_fault_r !== 1'b1 || trap !== 1'b1 || uut.mem_ready !== 1'b1 ||
          uut.imem.u_bram.mem[0] !== golden_imem0) begin
        $display("[HARV FAIL] Escritura IMEM T1 @ %0t ns: harv_fault=%b trap=%b ready=%b", $time,
                 uut.harv_fault_r, trap, uut.mem_ready);
        $finish;
      end

      @(posedge clk);  // T2: CPU captura EPC, CAUSE=4 y salta a 0x0000_0010
      #1;
      if (uut.cpu.trap_active !== 1'b1 || uut.cpu.trap_cause !== 4'd4 ||
          uut.cpu.trap_epc !== expected_epc || uut.cpu.reg_pc !== 32'h0000_0010) begin
        $display(
            "[HARV FAIL] Escritura IMEM T2 @ %0t ns: active=%b cause=%0d epc=%h (esp %h) pc=%h",
            $time, uut.cpu.trap_active, uut.cpu.trap_cause, uut.cpu.trap_epc, expected_epc,
            uut.cpu.reg_pc);
        $finish;
      end

      wait (leds === 15'h7004);
      $display(
          "[HARV PASS @ %0t ns] Escritura en IMEM (0x00000000) bloqueada -> Soft-Trap CAUSE=4 EPC=0x%08h LEDs=0x%04h",
          $time, uut.cpu.trap_epc, leds);
    end
  endtask

  // ---------------------------------------------------------------------------
  // Prueba 1 de Soft-Trap: Excepción recuperable por ecall/ebreak (CAUSE_BREAK = 2)
  // - Espera a que la CPU esté en cpu_state_ld_rs1 ejecutando una instrucción normal (addi)
  //   y fuerza durante 1 ciclo instr_ecall_ebreak=1 para simular un ecall en esa dirección.
  // - Comprueba que el hardware guarda EPC y CAUSE=2, activa trap_active=1 y salta a 0x0000_0010.
  // - Espera a que trap_handler() en C lea los CSRs, ponga LEDs = 0x7002, imprima por UART
  //   y retorne con 'mret' a EPC + 4, verificando que main() sigue contando sin colgarse.
  // ---------------------------------------------------------------------------
  task check_soft_trap_break_mret;
    reg [31:0] expected_epc;
    begin
      @(negedge clk);
      while (!(uut.cpu.cpu_state === uut.cpu.cpu_state_ld_rs1 &&
               uut.cpu.instr_addi === 1'b1 &&
               uut.cpu.trap_active === 1'b0))
      @(negedge clk);

      expected_epc = uut.cpu.reg_pc;
      uut.cpu.instr_addi = 1'b0;
      uut.cpu.instr_ecall_ebreak = 1'b1;

      @(posedge clk);
      #1;
      uut.cpu.instr_ecall_ebreak = 1'b0;

      if (uut.cpu.trap_active !== 1'b1 || uut.cpu.trap_cause !== 4'd2 ||
          uut.cpu.trap_epc !== expected_epc || uut.cpu.reg_pc !== 32'h0000_0010 ||
          trap !== 1'b0) begin
        $display(
            "[TRAP FAIL] Soft-Trap BREAK entrada @ %0t ns: active=%b cause=%0d epc=%h pc=%h trap=%b",
            $time, uut.cpu.trap_active, uut.cpu.trap_cause, uut.cpu.trap_epc, uut.cpu.reg_pc, trap);
        $finish;
      end

      // Espera a que trap_handler() en C consulte CSR_TRAP_CAUSE (0xCC5) y actualice REG_LEDS
      wait (leds === 15'h7002);

      // Espera a que finalice el volcado UART, restaure contexto en crt0.S y ejecute mret
      wait (uut.cpu.trap_active === 1'b0);
      @(posedge clk);
      #1;
      if (trap !== 1'b0 || uut.cpu.reg_pc !== (expected_epc + 32'd4)) begin
        $display("[TRAP FAIL] Soft-Trap BREAK mret @ %0t ns: pc=%h (esp %h) trap=%b", $time,
                 uut.cpu.reg_pc, expected_epc + 32'd4, trap);
        $finish;
      end

      // Confirma que main() continúa su ejecución normal actualizando los LEDs al siguiente valor
      wait (leds === 15'h0012);
      $display(
          "[TRAP PASS @ %0t ns] Soft-Trap BREAK recuperable -> CSRs+UART OK, mret a 0x%08h y main() continua",
          $time, expected_epc + 32'd4);
    end
  endtask

  // ---------------------------------------------------------------------------
  // Prueba 2 de Soft-Trap: Instrucción ilegal (CAUSE_ILLINSN = 1)
  // - Apaga el flag instr_addi en cpu_state_ld_rs1 para que ninguna bandera de instrucción
  //   válida esté activa (simulando un opcode desconocido/corrupto -> instr_trap=1).
  // - Verifica el salto a 0x0000_0010 con CAUSE=1, la escritura C en LEDs=0x7001, el volcado
  //   completo por UART y la parada segura final con trap_halt() (ebreak -> cpu_state_trap).
  // ---------------------------------------------------------------------------
  task check_soft_trap_illinsn;
    reg [31:0] expected_epc;
    begin
      wait (uut.uart_div_sel && uut.mem_ready);
      @(negedge clk);
      while (!(uut.cpu.cpu_state === uut.cpu.cpu_state_ld_rs1 &&
               uut.cpu.instr_addi === 1'b1 &&
               uut.cpu.trap_active === 1'b0))
      @(negedge clk);

      expected_epc = uut.cpu.reg_pc;
      uut.cpu.instr_addi = 1'b0;
      uut.cpu.instr_ecall_ebreak = 1'b0;

      @(posedge clk);
      #1;
      if (uut.cpu.trap_active !== 1'b1 || uut.cpu.trap_cause !== 4'd1 ||
          uut.cpu.trap_epc !== expected_epc || uut.cpu.reg_pc !== 32'h0000_0010) begin
        $display("[TRAP FAIL] Soft-Trap ILLINSN entrada @ %0t ns: active=%b cause=%0d epc=%h pc=%h",
                 $time, uut.cpu.trap_active, uut.cpu.trap_cause, uut.cpu.trap_epc, uut.cpu.reg_pc);
        $finish;
      end

      // Verifica señalización en LEDs desde C, impresión UART completa y escalado a Hard-Trap (ebreak)
      wait (leds === 15'h7001);
      wait (trap === 1'b1);
      // Deja que simpleuart termine de desplazar por ser_tx los 10 bits del último '\n' antes del reset
      repeat (BIT_CYCLES * 11) @(posedge clk);
      #1;
      if (uut.cpu.cpu_state !== uut.cpu.cpu_state_trap ||
          uut.cpu.trap_cause !== 4'd1 ||
          uut.cpu.trap_epc !== expected_epc) begin
        $display("[TRAP FAIL] Soft-Trap ILLINSN halt @ %0t ns: state=%b cause=%0d epc=%h", $time,
                 uut.cpu.cpu_state, uut.cpu.trap_cause, uut.cpu.trap_epc);
        $finish;
      end

      $display(
          "[TRAP PASS @ %0t ns] Soft-Trap ILLINSN -> CAUSE=1 EPC=0x%08h LEDs=0x%04h + UART + Safe Halt",
          $time, uut.cpu.trap_epc, leds);
    end
  endtask

  // ---------------------------------------------------------------------------
  // Prueba 4 de Trap: Doble fallo real dentro del handler (CAUSE_DOUBLE = 8)
  // - Provoca primero un Soft-Trap ILLINSN (CAUSE=1) y espera a que trap_handler() arranque.
  // - Estando dentro (trap_active=1), inyecta un segundo opcode ilegal y verifica que
  //   escala a Hard-Trap con CAUSE=8 y emite [HPicoRV32 FATAL] por hardware aunque C ya
  //   hubiese empezado a escribir por UART.
  // ---------------------------------------------------------------------------
  task check_double_fault_fatal;
    reg [31:0] expected_epc;
    begin
      wait (uut.uart_div_sel && uut.mem_ready);

      // 1er fallo: entra en Soft-Trap ILLINSN (CAUSE=1)
      @(negedge clk);
      while (!(uut.cpu.cpu_state === uut.cpu.cpu_state_ld_rs1 &&
             uut.cpu.instr_addi === 1'b1 &&
             uut.cpu.trap_active === 1'b0))
      @(negedge clk);

      uut.cpu.instr_addi = 1'b0;
      uut.cpu.instr_ecall_ebreak = 1'b0;

      // Espera a entrar en trap_handler() en C (LEDs = 0x7001, trap_active = 1)
      wait (leds === 15'h7001);

      // 2o fallo real dentro del handler (no es ebreak) -> debe forzar Hard-Trap CAUSE=8
      @(negedge clk);
      while (!(uut.cpu.cpu_state === uut.cpu.cpu_state_ld_rs1 &&
             uut.cpu.instr_addi === 1'b1 &&
             uut.cpu.trap_active === 1'b1))
      @(negedge clk);

      expected_epc = uut.cpu.reg_pc;
      uut.cpu.instr_addi = 1'b0;
      uut.cpu.instr_ecall_ebreak = 1'b0;

      @(posedge clk);  // T1: hard_trap_trig -> cpu_state_trap, cause=8, force=1
      @(posedge clk);  // T2: u_fatal_tx arranca emisión (busy_o=1)
      #1;
      if (trap !== 1'b1 ||
        uut.cpu.cpu_state     !== uut.cpu.cpu_state_trap ||
        uut.cpu.trap_cause    !== 4'd8 ||
        uut.cpu.trap_epc      !== expected_epc ||
        uut.u_fatal_tx.busy_o !== 1'b1) begin
        $display("[TRAP FAIL] Double-Fault @ %0t ns: trap=%b state=%b cause=%0d epc=%h busy=%b",
                 $time, trap, uut.cpu.cpu_state, uut.cpu.trap_cause, uut.cpu.trap_epc,
                 uut.u_fatal_tx.busy_o);
        $finish;
      end

      wait_uart_diag("[HPicoRV32 FATAL] CAUSE=00000008 EPC=", expected_epc, 1'b1, 4);
      repeat (BIT_CYCLES) @(posedge clk);
      $display(
          "[TRAP PASS @ %0t ns] Double-Fault en handler -> Hard-Trap CAUSE=8 EPC=0x%08h + UART hardware OK",
          $time, expected_epc);
    end
  endtask

  // ---------------------------------------------------------------------------
  // Prueba 3 de Soft-Trap: Dirección de memoria desalineada (CAUSE_MISALIGN = 3)
  // - Espera a un acceso de palabra completa (lw/sw, mem_wordsize=0) y altera los 2 bits
  //   bajos de la dirección calculada (reg_op1[1:0] = 2'b10, no múltiplo de 4).
  // - Verifica que el hardware aborta el acceso antes de sacar mem_valid=1 al bus,
  //   guarda EPC y CAUSE=3, salta a 0x0000_0010 y trap_handler() señaliza LEDs=0x7003.
  // ---------------------------------------------------------------------------
  task check_soft_trap_misalign;
    reg [31:0] expected_epc;
    begin
      wait (uut.uart_div_sel && uut.mem_ready);
      @(negedge clk);
      while (!((uut.cpu.mem_do_rdata === 1'b1 || uut.cpu.mem_do_wdata === 1'b1) &&
               uut.cpu.mem_wordsize === 2'd0 &&
               uut.cpu.trap_active === 1'b0))
      @(negedge clk);

      expected_epc = uut.cpu.reg_pc;
      uut.cpu.reg_op1[1:0] = 2'b10;

      @(posedge clk);
      #1;
      if (uut.cpu.trap_active !== 1'b1 || uut.cpu.trap_cause !== 4'd3 ||
          uut.cpu.trap_epc !== expected_epc || uut.cpu.reg_pc !== 32'h0000_0010 ||
          uut.mem_valid !== 1'b0) begin
        $display(
            "[TRAP FAIL] Soft-Trap MISALIGN entrada @ %0t ns: active=%b cause=%0d epc=%h pc=%h valid=%b",
            $time, uut.cpu.trap_active, uut.cpu.trap_cause, uut.cpu.trap_epc, uut.cpu.reg_pc,
            uut.mem_valid);
        $finish;
      end

      wait (leds === 15'h7003);
      $display("[TRAP PASS @ %0t ns] Soft-Trap MISALIGN -> CAUSE=3 EPC=0x%08h LEDs=0x%04h", $time,
               uut.cpu.trap_epc, leds);
    end
  endtask

  // Confirma que tras todos los SBE la CPU nunca entró en trap y main() sigue contando en LEDs
  task check_app_alive_after_sbe;
    reg [14:0] leds_before;
    begin
      leds_before = leds;
      wait (leds === leds_before + 15'd2);

      if (trap !== 1'b0 ||
          uut.cpu.trap_active !== 1'b0 ||
          uut.cpu.trap_cause !== 4'd0 ||
          uut.u_fatal_tx.busy_o !== 1'b0 ||
          uut.cpu.count_ecc_reg_sbu !== 32'd3 ||
          uut.count_ecc_imem_sbu !== 32'd2 ||
          uut.count_ecc_dmem_sbu !== 32'd2 ||
          uut.cpu.count_ecc_reg_dbu !== 32'd0 ||
          uut.count_ecc_imem_dbu !== 32'd0 ||
          uut.count_ecc_dmem_dbu !== 32'd0) begin
        $display(
            "[SBE FAIL @ %0t ns] La aplicacion no siguio limpia tras SBE (trap=%b active=%b cause=%0d)",
            $time, trap, uut.cpu.trap_active, uut.cpu.trap_cause);
        $finish;
      end

      $display(
          "[SBE PASS @ %0t ns] main() continua ejecutando tras SBE (LEDs 0x%04h -> 0x%04h, sin trap).",
          $time, leds_before, leds);
    end
  endtask

  // Campaña integral: TMR (PC+CTRL) + ECC recuperable (cpuregs+IMEM+DMEM) + DBE fatales + Harvard W^X
  initial begin
    apply_reset;
    wait (leds == 15'h0001);

    // 1. TMR PC y Control
    inject_pc_seu(0, 32'h0000_0004);
    inject_pc_seu(1, 32'hA5A5_0001);
    inject_pc_seu(4, 32'h0000_0100);
    inject_ctrl_seu(0, 8'h08);
    inject_ctrl_seu(2, 8'hFF);
    inject_ctrl_seu(4, 8'h03);
    inject_ctrl_seu(6, 8'h1F);

    // 2. ECC cpuregs + filtro especulativo
    inject_reg_sbe(0);
    inject_reg_sbe(31);
    inject_reg_sbe(35);
    check_reg_dbe_speculative(39'h0000_0003);

    // 3. ECC IMEM y DMEM recuperables (dato y bit de paridad)
    inject_imem_sbe(3);
    inject_imem_sbe(33);
    inject_dmem_sbe(12);
    inject_dmem_sbe(37);
    check_app_alive_after_sbe;

    $display("[SEU/ECC OK] Campana recuperable completada sin traps ni corrupcion.");

    // Espera a LEDs = 0x0011 (justo después de terminar el latido UART Contador = 1)
    // para probar el Soft-Trap recuperable (CAUSE_BREAK=2) con UART libre y contadores activos
    wait (leds == 15'h0011);
    check_soft_trap_break_mret;

    // Espera al cierre del ciclo de latido en LEDs = 0x0020 antes de las pruebas fatales con reset
    wait (leds == 15'h0020);

    // 5. Tres pruebas de DBE fatal separadas por reset rápido
    expect_trap = 1'b1;
    inject_reg_dbe_fatal(39'h4000_0001);

    apply_reset;
    expect_trap = 1'b1;
    inject_imem_dbe_fatal(39'h0000_0003);

    apply_reset;
    expect_trap = 1'b1;
    inject_dmem_dbe_fatal(39'h0000_0003);

    // 6. Dos pruebas de violación Harvard W^X (ejecución en DMEM y escritura en IMEM -> CAUSE=4)
    apply_reset;
    expect_trap = 1'b1;
    check_harvard_exec_dmem;

    apply_reset;
    expect_trap = 1'b1;
    check_harvard_write_imem;

    // 7. Dos pruebas de Soft-Trap fatal de CPU (instrucción ilegal CAUSE=1 y desalineado CAUSE=3)
    apply_reset;
    expect_trap = 1'b1;
    check_soft_trap_illinsn;

    apply_reset;
    expect_trap = 1'b1;
    check_soft_trap_misalign;

    // 8. Prueba de doble fallo real dentro del handler -> Hard-Trap CAUSE=8 + UART hardware
    apply_reset;
    expect_trap = 1'b1;
    check_double_fault_fatal;

    $display(
        "[SIM FIN] Verificacion integral TMR + ECC + Harvard W^X + Soft-Trap Handler completada con exito.");
    $finish;
  end

endmodule

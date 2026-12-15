// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       tb_dm.v
// Descripción:  Testbench unitario para hpicorv32_dm (control, abstractos, triggers)
// Reloj/Reset:  clk (100 MHz, período 10 ns) | rst_n (activo bajo)
// =============================================================================

`timescale 1 ns / 1 ps

module tb_dm;

  // Direcciones DMI (palabras de 32b)
  localparam [6:0] ADDR_DATA0 = 7'h04;
  localparam [6:0] ADDR_DMCONTROL = 7'h10;
  localparam [6:0] ADDR_DMSTATUS = 7'h11;
  localparam [6:0] ADDR_ABSTRACTCS = 7'h16;
  localparam [6:0] ADDR_COMMAND = 7'h17;
  localparam [6:0] ADDR_HALTSUM0 = 7'h40;

  localparam [6:0] ADDR_SBCS = 7'h38;
  localparam [6:0] ADDR_SBADDRESS0 = 7'h39;
  localparam [6:0] ADDR_SBDATA0 = 7'h3C;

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

  wire        sys_reset_req;
  reg         sys_reset_done = 1'b1;

  wire        hart_req_halt;
  wire        hart_req_halt_on_reset;
  wire        hart_req_resume;
  wire        hart_step;
  wire        hart_ebreak_halt;
  reg         hart_halted = 1'b0;
  reg  [ 2:0] hart_halt_cause = 3'd0;

  wire        hart_reg_en;
  wire        hart_reg_we;
  wire [ 4:0] hart_reg_addr;
  wire [31:0] hart_reg_wdata;
  wire [31:0] hart_reg_rdata;

  wire        hart_pc_we;
  wire [31:0] hart_pc_wdata;
  reg  [31:0] hart_pc = 32'h0000_0100;

  wire bp0_en, bp1_en;
  wire [31:0] bp0_addr, bp1_addr;
  wire        sbus_valid;
  wire [31:0] sbus_addr;
  wire [31:0] sbus_wdata;
  wire [ 3:0] sbus_wstrb;
  reg         sbus_ready = 1'b0;
  reg  [31:0] sbus_rdata = 32'h0;
  reg         sbus_err = 1'b0;

  hpicorv32_dm uut (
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
      .sys_reset_done_i        (sys_reset_done),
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
      .hart_pc_rdata_i         (hart_pc),
      .bp0_en_o                (bp0_en),
      .bp0_addr_o              (bp0_addr),
      .bp1_en_o                (bp1_en),
      .bp1_addr_o              (bp1_addr),

      .sbus_valid_o(sbus_valid),
      .sbus_addr_o (sbus_addr),
      .sbus_wdata_o(sbus_wdata),
      .sbus_wstrb_o(sbus_wstrb),
      .sbus_ready_i(sbus_ready),
      .sbus_rdata_i(sbus_rdata),
      .sbus_err_i  (sbus_err)
  );

  // ---------------------------------------------------------------------------
  // CPU simulada mínima ("stub") para probar los hooks del DM antes de picorv32
  // ---------------------------------------------------------------------------
  reg     [31:0] stub_regs       [0:31];
  reg     [ 1:0] step_cnt = 2'd0;
  reg            prev_rst = 1'b0;
  integer        i;

  assign hart_reg_rdata = (hart_reg_addr == 5'd0) ? 32'h0 : stub_regs[hart_reg_addr];

  always @(posedge clk) begin
    if (!rst_n || sys_reset_req) begin
      sys_reset_done  <= !sys_reset_req;
      prev_rst        <= sys_reset_req;
      hart_halted     <= 1'b0;
      hart_halt_cause <= 3'd0;
      hart_pc         <= 32'h0000_0000;
      step_cnt        <= 2'd0;
      for (i = 0; i < 32; i = i + 1) stub_regs[i] <= 32'hA000_0000 + i;
      stub_regs[0] <= 32'h0;
    end else begin
      sys_reset_done <= 1'b1;

      // Al salir de ndmreset con resethaltreq=1, entra parado en PC=0 (cause=5)
      if (prev_rst && hart_req_halt_on_reset) begin
        prev_rst        <= 1'b0;
        hart_halted     <= 1'b1;
        hart_halt_cause <= 3'd5;
      end else begin
        prev_rst <= 1'b0;
        if (!hart_halted) begin
          if (step_cnt != 2'd0) begin
            // Simula 3 ciclos de ejecución de 1 instrucción en single-step
            if (step_cnt == 2'd1) begin
              hart_pc         <= hart_pc + 32'd4;
              hart_halted     <= 1'b1;
              hart_halt_cause <= 3'd4;  // step
              step_cnt        <= 2'd0;
            end else begin
              step_cnt <= step_cnt - 2'd1;
            end
          end else if (hart_req_halt) begin
            hart_halted     <= 1'b1;
            hart_halt_cause <= 3'd3;  // haltreq
          end else begin
            hart_pc <= hart_pc + 32'd4;
          end
        end else begin
          // Estando parado: atiende escrituras del DM en GPRs/PC o reanuda
          if (hart_reg_en && hart_reg_we && (hart_reg_addr != 5'd0)) begin
            stub_regs[hart_reg_addr] <= hart_reg_wdata;
          end
          if (hart_pc_we) begin
            hart_pc <= hart_pc_wdata;
          end
          if (hart_req_resume) begin
            hart_halted <= 1'b0;
            if (hart_step) step_cnt <= 2'd3;
          end
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Memoria simulada SBA (0x8000..0x803F) con latencia variable (2 o 4 ciclos)
  // ---------------------------------------------------------------------------
  reg [31:0] stub_mem [0:15];
  reg [ 2:0] mem_wait = 3'd0;
  wire [3:0] mem_idx  = sbus_addr[5:2];
  integer    m;

  always @(posedge clk) begin
    if (!rst_n) begin
      sbus_ready <= 1'b0;
      sbus_rdata <= 32'h0;
      sbus_err   <= 1'b0;
      mem_wait   <= 3'd0;
      for (m = 0; m < 16; m = m + 1) stub_mem[m] <= 32'h0;
    end else begin
      sbus_ready <= 1'b0;
      sbus_err   <= 1'b0;
      if (sbus_valid && !sbus_ready) begin
        if (mem_wait == 3'd0) begin
          // Palabra 3 (0x800C) tarda 4 ciclos (como bram_ecc con ST_SCRUB); resto 2 ciclos
          mem_wait <= (sbus_addr == 32'h0000_800C) ? 3'd3 : 3'd1;
        end else if (mem_wait == 3'd1) begin
          mem_wait   <= 3'd0;
          sbus_ready <= 1'b1;
          if (sbus_addr[31:28] == 4'hF) begin
            sbus_err <= 1'b1;
          end else if (|sbus_wstrb) begin
            if (sbus_wstrb[0]) stub_mem[mem_idx][7:0] <= sbus_wdata[7:0];
            if (sbus_wstrb[1]) stub_mem[mem_idx][15:8] <= sbus_wdata[15:8];
            if (sbus_wstrb[2]) stub_mem[mem_idx][23:16] <= sbus_wdata[23:16];
            if (sbus_wstrb[3]) stub_mem[mem_idx][31:24] <= sbus_wdata[31:24];
          end else begin
            sbus_rdata <= stub_mem[mem_idx];
          end
        end else begin
          mem_wait <= mem_wait - 3'd1;
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Tareas APB-DMI (2 ciclos exactos como hazard3_apb_async_bridge)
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
      @(posedge clk);  // Fase Setup
      @(negedge clk);
      dmi_penable = 1'b1;
      @(posedge clk);  // Fase Access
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
      @(posedge clk);  // Fase Setup
      @(negedge clk);
      dmi_penable = 1'b1;
      #1;
      rdata = dmi_prdata;
      @(posedge clk);  // Fase Access
      @(negedge clk);
      dmi_psel    = 1'b0;
      dmi_penable = 1'b0;
    end
  endtask

  // Helper de comando abstracto Access Register (32 bits)
  task acmd_read(input [15:0] regno, output [31:0] val, output [2:0] err);
    reg [31:0] st;
    begin
      // cmdtype=0, aarsize=2 (32b), transfer=1, write=0
      apb_write(ADDR_COMMAND, {8'h00, 1'b0, 3'd2, 1'b0, 1'b0, 1'b1, 1'b0, regno});
      repeat (2) @(posedge clk);
      apb_read(ADDR_ABSTRACTCS, st);
      err = st[10:8];
      apb_read(ADDR_DATA0, val);
    end
  endtask

  task acmd_write(input [15:0] regno, input [31:0] val, output [2:0] err);
    reg [31:0] st;
    begin
      apb_write(ADDR_DATA0, val);
      // cmdtype=0, aarsize=2 (32b), transfer=1, write=1
      apb_write(ADDR_COMMAND, {8'h00, 1'b0, 3'd2, 1'b0, 1'b0, 1'b1, 1'b1, regno});
      repeat (2) @(posedge clk);
      apb_read(ADDR_ABSTRACTCS, st);
      err = st[10:8];
    end
  endtask

  task check_eq(input [8*32-1:0] label, input [31:0] got, input [31:0] exp);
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
  // Secuencia de verificación (9 pruebas)
  // ---------------------------------------------------------------------------
  reg [31:0] rval;
  reg [ 2:0] cerr;

  initial begin
    $dumpfile("build/dump.vcd");
    $dumpvars(0, tb_dm);

    repeat (3) @(posedge clk);
    rst_n = 1'b1;
    repeat (2) @(posedge clk);

    // Test 1: Activar DM (dmactive=1) y comprobar dmstatus + abstractcs
    apb_write(ADDR_DMCONTROL, 32'h0000_0001);
    apb_read(ADDR_DMSTATUS, rval);
    // version=2, hasresethaltreq=1, authenticated=1, all/anyrunning=1 -> 0x0000_0CA2
    check_eq("T1a dmstatus running", rval, 32'h0000_0CA2);
    apb_read(ADDR_ABSTRACTCS, rval);
    check_eq("T1b abstractcs (pb=0,dc=1)", rval, 32'h0000_0001);

    // Test 2: Solicitar halt (haltreq=1) y comprobar allhalted + haltsum0 + dcsr.cause=3
    apb_write(ADDR_DMCONTROL, 32'h8000_0001);
    repeat (2) @(posedge clk);
    apb_read(ADDR_DMSTATUS, rval);
    check_eq("T2a dmstatus halted", rval, 32'h0000_03A2);
    apb_read(ADDR_HALTSUM0, rval);
    check_eq("T2b haltsum0", rval, 32'h0000_0001);
    acmd_read(16'h07B0, rval, cerr);
    // xdebugver=4, cause=3 (bits [8:6]=011 -> 0x0C0), prv=3 -> 0x4000_00C3
    check_eq("T2c dcsr (cause=haltreq)", rval, 32'h4000_00C3);

    // Test 3: Leer misa (0x0301 -> RV32I = 0x4000_0100)
    acmd_read(16'h0301, rval, cerr);
    check_eq("T3 misa (RV32I)", rval, 32'h4000_0100);

    // Test 4: Escribir y leer GPR x5 (0x1005) y comprobar que x0 (0x1000) siempre es 0
    acmd_write(16'h1005, 32'hDEAD_BEEF, cerr);
    check_eq("T4a write x5 cmderr", {29'd0, cerr}, 32'd0);
    acmd_read(16'h1005, rval, cerr);
    check_eq("T4b read x5", rval, 32'hDEAD_BEEF);
    acmd_write(16'h1000, 32'h1234_5678, cerr);
    acmd_read(16'h1000, rval, cerr);
    check_eq("T4c read x0 fijo 0", rval, 32'h0000_0000);

    // Test 5: Escribir y leer dpc (0x07B1) con alineación a 4 bytes
    acmd_write(16'h07B1, 32'h0000_0203, cerr);
    acmd_read(16'h07B1, rval, cerr);
    check_eq("T5 dpc alineado", rval, 32'h0000_0200);

    // Test 6: Single-step (dcsr.step=1 + resumereq=1 -> PC+4, allresumeack=1 & allhalted=1)
    acmd_write(16'h07B0, 32'h0000_8004, cerr);  // ebreakm=1, step=1
    check_eq("T6a ebreakm/step outs", {30'd0, hart_ebreak_halt, hart_step}, 32'd3);
    apb_write(ADDR_DMCONTROL, 32'h4000_0001);  // haltreq=0, resumereq=1
    repeat (6) @(posedge clk);
    apb_read(ADDR_DMSTATUS, rval);
    // all/anyresumeack=1 (0x30000) + all/anyhalted=1 (0x300) + 0xA2 -> 0x0003_03A2
    check_eq("T6b dmstatus tras step", rval, 32'h0003_03A2);
    acmd_read(16'h07B1, rval, cerr);
    check_eq("T6c dpc tras step (PC+4)", rval, 32'h0000_0204);
    acmd_read(16'h07B0, rval, cerr);
    // xdebugver=4, ebreakm=1 (0x8000), cause=4 (0x100), step=1 (0x4), prv=3 -> 0x4000_8107
    check_eq("T6d dcsr (cause=step)", rval, 32'h4000_8107);

    // Test 7: Hardware breakpoints (tselect=0, 1 y descubrimiento tselect=2 -> type=0)
    acmd_write(16'h07A0, 32'd0, cerr);
    acmd_write(16'h07A2, 32'h0000_0440, cerr);
    acmd_write(16'h07A1, 32'h0800_0044, cerr);  // dmode=1, m=1, execute=1
    check_eq("T7a bp0 activo", {31'd0, bp0_en}, 32'd1);
    check_eq("T7b bp0_addr", bp0_addr, 32'h0000_0440);
    acmd_write(16'h07A0, 32'd2, cerr);
    acmd_read(16'h07A1, rval, cerr);
    check_eq("T7c tselect=2 -> type=0", rval, 32'h0000_0000);

    // Test 8: Errores cmderr (CSR no soportado = 2, hart corriendo = 4) y limpieza W1C
    acmd_read(16'h0180, rval, cerr);  // mstatus no implementado
    check_eq("T8a cmderr NOTSUP (2)", {29'd0, cerr}, 32'd2);
    apb_write(ADDR_ABSTRACTCS, 32'h0000_0700);  // W1C limpia cmderr
    acmd_write(16'h07B0, 32'h0000_0000, cerr);  // step=0
    apb_write(ADDR_DMCONTROL, 32'h4000_0001);  // resume normal
    repeat (3) @(posedge clk);
    acmd_read(16'h1005, rval, cerr);  // leer x5 corriendo -> cmderr=4
    check_eq("T8b cmderr HALTRESUME (4)", {29'd0, cerr}, 32'd4);
    apb_write(ADDR_ABSTRACTCS, 32'h0000_0700);  // limpiar cmderr

    // Test 9: reset halt (setresethaltreq + ndmreset -> para en PC=0 con havereset=1)
    apb_write(ADDR_DMCONTROL, 32'h0000_000B);  // setresethaltreq=1, ndmreset=1, dmactive=1
    repeat (2) @(posedge clk);
    apb_read(ADDR_DMSTATUS, rval);
    // all/anyhavereset=1 (0xC0000) + all/anyresumeack=1 (0x30000) + all/anyunavail=1 (0x3000) + 0xA2
    check_eq("T9a dmstatus en ndmreset", rval, 32'h000F_30A2);
    apb_write(ADDR_DMCONTROL, 32'h0000_0001);  // soltar ndmreset
    repeat (3) @(posedge clk);
    apb_read(ADDR_DMSTATUS, rval);
    // all/anyhavereset=1 + all/anyresumeack=1 + all/anyhalted=1 + 0xA2 -> 0x000F_03A2
    check_eq("T9b halted tras reset halt", rval, 32'h000F_03A2);
    apb_write(ADDR_DMCONTROL, 32'h1000_0001);  // ackhavereset=1
    apb_read(ADDR_DMSTATUS, rval);
    check_eq("T9c ackhavereset limpia", rval, 32'h0003_03A2);

    // Test 10: Valor de reset de sbcs (v1, sbaccess=2, sbasize=32, 8/16/32b)
    apb_read(ADDR_SBCS, rval);
    check_eq("T10 sbcs reset", rval, 32'h2004_0407);

    // Test 11: Escritura 32b con sbautoincrement=1 + lectura ráfaga (sbreadonaddr + sbreadondata)
    apb_write(ADDR_SBCS, 32'h0005_0000);  // sbaccess=2 (32b), sbautoincrement=1
    apb_write(ADDR_SBADDRESS0, 32'h0000_8000);
    apb_write(ADDR_SBDATA0, 32'h1122_3344);
    repeat (4) @(posedge clk);
    apb_read(ADDR_SBADDRESS0, rval);
    check_eq("T11a sbaddr autoinc +4", rval, 32'h0000_8004);
    apb_write(ADDR_SBDATA0, 32'h5566_7788);
    repeat (4) @(posedge clk);

    // Activar sbreadonaddr=1 (bit 20) + sbaccess=2 + sbautoincrement=1 + sbreadondata=1 (bit 15)
    apb_write(ADDR_SBCS, 32'h0015_8000);
    apb_write(ADDR_SBADDRESS0, 32'h0000_8000);  // dispara lectura de 0x8000
    repeat (4) @(posedge clk);
    apb_read(ADDR_SBDATA0, rval);  // devuelve 0x8000 y dispara lectura de 0x8004
    check_eq("T11b sbread 0x8000", rval, 32'h1122_3344);
    repeat (4) @(posedge clk);
    apb_write(ADDR_SBCS, 32'h0004_0000);  // desactivar sbreadondata antes de la última lectura
    apb_read(ADDR_SBDATA0, rval);
    check_eq("T11c sbread 0x8004", rval, 32'h5566_7788);

    // Test 12: Latencia variable de 4 ciclos (0x800C, simula ST_SCRUB de bram_ecc)
    apb_write(ADDR_SBCS, 32'h0004_0000);
    apb_write(ADDR_SBADDRESS0, 32'h0000_800C);
    apb_write(ADDR_SBDATA0, 32'hCAFE_1234);
    apb_read(ADDR_SBCS, rval);
    check_eq("T12a sbbusy=1 en espera", {31'd0, rval[21]}, 32'd1);
    repeat (6) @(posedge clk);
    apb_write(ADDR_SBCS, 32'h0014_0000);  // sbreadonaddr=1, 32b
    apb_write(ADDR_SBADDRESS0, 32'h0000_800C);
    repeat (6) @(posedge clk);
    apb_read(ADDR_SBDATA0, rval);
    check_eq("T12b sbread 4-cyc 0x800C", rval, 32'hCAFE_1234);

    // Test 13: Sub-palabras 16b (0x8002) y 8b (0x8001) sobre 0x8000 (era 0x1122_3344)
    apb_write(ADDR_SBCS, 32'h0002_0000);  // sbaccess=1 (16b)
    apb_write(ADDR_SBADDRESS0, 32'h0000_8002);
    apb_write(ADDR_SBDATA0, 32'h0000_AABB);
    repeat (4) @(posedge clk);
    apb_write(ADDR_SBCS, 32'h0000_0000);  // sbaccess=0 (8b)
    apb_write(ADDR_SBADDRESS0, 32'h0000_8001);
    apb_write(ADDR_SBDATA0, 32'h0000_00CC);
    repeat (4) @(posedge clk);
    // Leer 8b en 0x8001, 16b en 0x8002 y 32b completo en 0x8000 -> 0xAABB_CC44
    apb_write(ADDR_SBCS, 32'h0010_0000);  // sbreadonaddr=1, 8b
    apb_write(ADDR_SBADDRESS0, 32'h0000_8001);
    repeat (4) @(posedge clk);
    apb_read(ADDR_SBDATA0, rval);
    check_eq("T13a sbread8 0x8001", rval, 32'h0000_00CC);
    apb_write(ADDR_SBCS, 32'h0012_0000);  // sbreadonaddr=1, 16b
    apb_write(ADDR_SBADDRESS0, 32'h0000_8002);
    repeat (4) @(posedge clk);
    apb_read(ADDR_SBDATA0, rval);
    check_eq("T13b sbread16 0x8002", rval, 32'h0000_AABB);
    apb_write(ADDR_SBCS, 32'h0014_0000);  // sbreadonaddr=1, 32b
    apb_write(ADDR_SBADDRESS0, 32'h0000_8000);
    repeat (4) @(posedge clk);
    apb_read(ADDR_SBDATA0, rval);
    check_eq("T13c sbread32 merge", rval, 32'hAABB_CC44);

    // Test 14: Errores sberror (ALIGN=3, BADSIZE=4, BUS=2) y limpieza W1C
    apb_write(ADDR_SBCS, 32'h0014_0000);  // sbreadonaddr=1, 32b
    apb_write(ADDR_SBADDRESS0, 32'h0000_8002);  // desalineada -> sberror=3
    apb_read(ADDR_SBCS, rval);
    check_eq("T14a sberror ALIGN (3)", {29'd0, rval[14:12]}, 32'd3);
    apb_write(ADDR_SBCS, 32'h0016_7000);  // W1C + sbaccess=3 (64b no soportado)
    apb_write(ADDR_SBADDRESS0, 32'h0000_8000);
    apb_read(ADDR_SBCS, rval);
    check_eq("T14b sberror BADSIZE (4)", {29'd0, rval[14:12]}, 32'd4);
    apb_write(ADDR_SBCS, 32'h0014_7000);  // W1C + 32b
    apb_write(ADDR_SBADDRESS0, 32'hF000_0000);  // error de bus -> sberror=2
    repeat (4) @(posedge clk);
    apb_read(ADDR_SBCS, rval);
    check_eq("T14c sberror BUS (2)", {29'd0, rval[14:12]}, 32'd2);
    apb_write(ADDR_SBCS, 32'h0014_7000);  // W1C limpia sberror

    // Test 15: sbbusyerror (leer sbdata0 mientras sbbusy=1) y limpieza W1C
    apb_write(ADDR_SBADDRESS0, 32'h0000_800C);  // dispara lectura lenta (4 ciclos)
    apb_read(ADDR_SBDATA0, rval);  // acceso prematuro -> sbbusyerror=1
    repeat (6) @(posedge clk);
    apb_read(ADDR_SBCS, rval);
    check_eq("T15a sbbusyerror=1", {31'd0, rval[22]}, 32'd1);
    apb_write(ADDR_SBCS, 32'h0044_0000);  // W1C bit 22 limpia sbbusyerror
    apb_read(ADDR_SBCS, rval);
    check_eq("T15b sbbusyerror limpio", {31'd0, rval[22]}, 32'd0);

    $display("=====================================================================");
    if (errors == 0) $display("RESULTADO tb_dm (Paso 2B): PASS (0 errores)");
    else $display("RESULTADO tb_dm (Paso 2B): FAIL (%0d errores)", errors);
    $display("=====================================================================");
    $finish;
  end

endmodule

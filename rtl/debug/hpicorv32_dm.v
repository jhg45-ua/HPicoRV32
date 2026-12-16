// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       hpicorv32_dm.v
// Descripción:  Debug Module RISC-V Spec 0.13.2 (Abstract-Only, 2 triggers HW)
// Reloj/Reset:  clk (100 MHz, flanco subida) | rst_n (síncrono, activo bajo)
// =============================================================================

`timescale 1 ns / 1 ps

module hpicorv32_dm (
    input wire clk,
    input wire rst_n, // Solo reset físico/POR (NUNCA conectado a ndmreset)

    // Interfaz APB-DMI desde hazard3_jtag_dtm / hazard3_xilinx7_jtag_dtm
    input  wire        dmi_psel,
    input  wire        dmi_penable,
    input  wire        dmi_pwrite,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire [ 8:0] dmi_paddr,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [31:0] dmi_pwdata,
    output reg  [31:0] dmi_prdata,
    output wire        dmi_pready,
    output wire        dmi_pslverr,

    // Control de reset del sistema (ndmreset -> solo CPU/periféricos, no DTM/DM)
    output wire sys_reset_req_o,
    input  wire sys_reset_done_i,

    // Control de ejecución del hart (hacia picorv32.v)
    output wire       hart_req_halt_o,
    output wire       hart_req_halt_on_reset_o,
    output wire       hart_req_resume_o,
    output wire       hart_step_o,
    output wire       hart_ebreak_halt_o,
    input  wire       hart_halted_i,
    input  wire [2:0] hart_halt_cause_i,

    // Acceso abstracto a banco de registros x1..x31 (solo activo con hart en halt)
    output wire        hart_reg_en_o,
    output wire        hart_reg_we_o,
    output wire [ 4:0] hart_reg_addr_o,
    output wire [31:0] hart_reg_wdata_o,
    input  wire [31:0] hart_reg_rdata_i,

    // Acceso abstracto al PC (dpc -> lazo self-healing TMR de reg_pc)
    output reg         hart_pc_we_o,
    output reg  [31:0] hart_pc_wdata_o,
    input  wire [31:0] hart_pc_rdata_i,

    // 2 comparadores hardware de breakpoint sobre PC (ejecución)
    output wire        bp0_en_o,
    output wire [31:0] bp0_addr_o,
    output wire        bp1_en_o,
    output wire [31:0] bp1_addr_o,

    // System Bus Access (SBA): interfaz nativa valid/ready compatible con soc.v/bram_ecc
    output wire        sbus_valid_o,
    output wire [31:0] sbus_addr_o,
    output wire [31:0] sbus_wdata_o,
    output wire [ 3:0] sbus_wstrb_o,
    input  wire        sbus_ready_i,
    input  wire [31:0] sbus_rdata_i,
    input  wire        sbus_err_i
);

  // ---------------------------------------------------------------------------
  // Direcciones de registros DMI (palabras de 32 bits en dmi_paddr[8:2])
  // ---------------------------------------------------------------------------
  localparam [6:0] ADDR_DATA0 = 7'h04;
  localparam [6:0] ADDR_DMCONTROL = 7'h10;
  localparam [6:0] ADDR_DMSTATUS = 7'h11;
  localparam [6:0] ADDR_HARTINFO = 7'h12;
  localparam [6:0] ADDR_ABSTRACTCS = 7'h16;
  localparam [6:0] ADDR_COMMAND = 7'h17;
  localparam [6:0] ADDR_ABSTRACTAUTO = 7'h18;
  localparam [6:0] ADDR_HALTSUM0 = 7'h40;

  localparam [6:0] ADDR_SBCS = 7'h38;
  localparam [6:0] ADDR_SBADDRESS0 = 7'h39;
  localparam [6:0] ADDR_SBDATA0 = 7'h3C;

  // Códigos de error de abstractcs.cmderr (Spec 0.13.2 Tabla 3.3)
  localparam [2:0] CMDERR_NONE = 3'd0;
  localparam [2:0] CMDERR_BUSY = 3'd1;
  localparam [2:0] CMDERR_NOTSUP = 3'd2;
  localparam [2:0] CMDERR_HALTRESUME = 3'd4;

  // Códigos de error de sbcs.sberror (Spec 0.13.2 Tabla 3.6)
  localparam [2:0] SBERR_NONE = 3'd0;
  localparam [2:0] SBERR_BUS = 3'd2;
  localparam [2:0] SBERR_ALIGN = 3'd3;
  localparam [2:0] SBERR_BADSIZE = 3'd4;

  // Registros accesibles por comando abstracto Access Register (cmdtype = 0)
  localparam [15:0] REGNO_MISA = 16'h0301;
  localparam [15:0] REGNO_MSTATUS = 16'h0300;
  localparam [15:0] REGNO_TSELECT = 16'h07A0;
  localparam [15:0] REGNO_TDATA1 = 16'h07A1;
  localparam [15:0] REGNO_TDATA2 = 16'h07A2;
  localparam [15:0] REGNO_DCSR = 16'h07B0;
  localparam [15:0] REGNO_DPC = 16'h07B1;

  // Estados de la micro-FSM de comandos abstractos
  localparam [1:0] ACMD_IDLE     = 2'd0;
  localparam [1:0] ACMD_REG      = 2'd1;
  localparam [1:0] ACMD_REG_WAIT = 2'd2;

  // ---------------------------------------------------------------------------
  // Decodificación APB-DMI (sin estados de espera: respuesta en 1 ciclo)
  // ---------------------------------------------------------------------------
  wire [6:0] dmi_regaddr = dmi_paddr[8:2];
  wire       dmi_write = dmi_psel && dmi_penable && dmi_pwrite;
  wire       dmi_read = dmi_psel && dmi_penable && !dmi_pwrite;

  assign dmi_pready  = 1'b1;
  assign dmi_pslverr = 1'b0;

  // ---------------------------------------------------------------------------
  // Registros internos del Debug Module
  // ---------------------------------------------------------------------------
  reg dmactive_r;
  reg haltreq_r;
  reg resume_pending_r;
  reg resumeack_r;
  reg ndmreset_r;
  reg resethaltreq_r;
  reg havereset_r;

  // Estado de comandos abstractos y data0
  reg [1:0] acmd_state_r;
  reg acmd_write_r;
  reg [4:0] acmd_reg_r;
  reg [2:0] cmderr_r;
  reg [31:0] data0_r;

  // Campos editables de dcsr (0x7B0)
  reg dcsr_ebreakm_r;
  reg dcsr_step_r;

  // 2 triggers hardware (tselect=0,1; tselect>=2 devuelve type=0)
  reg [1:0] tselect_r;
  reg trig_dmode_r[0:1];
  reg trig_m_r[0:1];
  reg trig_exec_r[0:1];
  reg [31:0] trig_addr_r[0:1];

  // Registros de System Bus Access (SBA)
  reg sbbusyerror_r;
  reg sbreadonaddr_r;
  reg [2:0] sbaccess_r;
  reg sbautoincrement_r;
  reg sbreadondata_r;
  reg [2:0] sberror_r;
  reg [31:0] sbaddr_r;
  reg [31:0] sbdata0_r;
  reg sbus_valid_r;
  reg sbus_write_r;

  wire sbbusy = sbus_valid_r;
  wire sb_no_err = !sbbusyerror_r && (sberror_r == SBERR_NONE);
  wire [31:0] sb_inc = (sbaccess_r == 3'd0) ? 32'd1 : (sbaccess_r == 3'd1) ? 32'd2 : 32'd4;

  // Validación de tamaño (8/16/32b) y alineación para dirección actual o recién escrita
  wire [1:0] sb_chk_low  = (dmi_write && (dmi_regaddr == ADDR_SBADDRESS0)) ?
                           dmi_pwdata[1:0] : sbaddr_r[1:0];
  wire [2:0] sb_chk_err  = (sbaccess_r > 3'd2) ? SBERR_BADSIZE :
                           ((sbaccess_r == 3'd2) && (sb_chk_low != 2'b00)) ? SBERR_ALIGN :
                           ((sbaccess_r == 3'd1) && (sb_chk_low[0] != 1'b0)) ? SBERR_ALIGN :
                           SBERR_NONE;

  // Generación combinacional de carriles de escritura (wstrb/wdata) y lectura alineada
  reg [3:0] sb_wstrb_calc;
  reg [31:0] sb_wdata_calc;
  reg [31:0] sb_rdata_aligned;

  always @(*) begin
    if (!sbus_write_r) begin
      sb_wstrb_calc = 4'b0000;
    end else begin
      case (sbaccess_r)
        3'd0:    sb_wstrb_calc = 4'b0001 << sbaddr_r[1:0];
        3'd1:    sb_wstrb_calc = sbaddr_r[1] ? 4'b1100 : 4'b0011;
        default: sb_wstrb_calc = 4'b1111;
      endcase
    end

    case (sbaccess_r)
      3'd0:    sb_wdata_calc = {4{sbdata0_r[7:0]}};
      3'd1:    sb_wdata_calc = {2{sbdata0_r[15:0]}};
      default: sb_wdata_calc = sbdata0_r;
    endcase

    case (sbaccess_r)
      3'd0: begin
        case (sbaddr_r[1:0])
          2'b00: sb_rdata_aligned = {24'd0, sbus_rdata_i[7:0]};
          2'b01: sb_rdata_aligned = {24'd0, sbus_rdata_i[15:8]};
          2'b10: sb_rdata_aligned = {24'd0, sbus_rdata_i[23:16]};
          2'b11: sb_rdata_aligned = {24'd0, sbus_rdata_i[31:24]};
        endcase
      end
      3'd1:
      sb_rdata_aligned = sbaddr_r[1] ? {16'd0, sbus_rdata_i[31:16]} : {16'd0, sbus_rdata_i[15:0]};
      default: sb_rdata_aligned = sbus_rdata_i;
    endcase
  end

  assign sbus_valid_o = dmactive_r && sbus_valid_r;
  assign sbus_addr_o  = {sbaddr_r[31:2], 2'b00};
  assign sbus_wdata_o = sb_wdata_calc;
  assign sbus_wstrb_o = sb_wstrb_calc;

  // Señales de estado derivadas del hart
  wire hart_unavail = ndmreset_r || !sys_reset_done_i;
  wire hart_halted = !hart_unavail && hart_halted_i;
  wire hart_running = !hart_unavail && !hart_halted_i;
  wire acmd_busy = (acmd_state_r != ACMD_IDLE);

  // Salidas de control hacia SoC y CPU
  assign sys_reset_req_o          = ndmreset_r;
  assign hart_req_halt_o          = haltreq_r;
  assign hart_req_halt_on_reset_o = resethaltreq_r;
  assign hart_req_resume_o        = resume_pending_r && !haltreq_r;
  assign hart_step_o              = dcsr_step_r;
  assign hart_ebreak_halt_o       = dcsr_ebreakm_r;

  assign hart_reg_en_o            = (acmd_state_r != ACMD_IDLE);
  assign hart_reg_we_o            = (acmd_state_r == ACMD_REG) && acmd_write_r;
  assign hart_reg_addr_o          = acmd_reg_r;
  assign hart_reg_wdata_o         = data0_r;

  assign bp0_en_o                 = dmactive_r && trig_m_r[0] && trig_exec_r[0];
  assign bp0_addr_o               = trig_addr_r[0];
  assign bp1_en_o                 = dmactive_r && trig_m_r[1] && trig_exec_r[1];
  assign bp1_addr_o               = trig_addr_r[1];

  // Decodificación combinacional de la escritura en COMMAND (0x17)
  wire [7:0] cmd_type = dmi_pwdata[31:24];
  wire [2:0] cmd_aarsize = dmi_pwdata[22:20];
  wire cmd_postinc = dmi_pwdata[19];
  wire cmd_postexec = dmi_pwdata[18];
  wire cmd_transfer = dmi_pwdata[17];
  wire cmd_write = dmi_pwdata[16];
  wire [15:0] cmd_regno = dmi_pwdata[15:0];
  wire cmd_is_gpr = (cmd_regno[15:5] == 11'h080);  // 0x1000..0x101F

  // Valores combinacionales de dcsr y tdata1 para lectura abstracta
  wire [31:0] dcsr_val = {
    4'd4,  // [31:28] xdebugver = 4 (Spec 0.13)
    12'h0,  // [27:16] reservado
    dcsr_ebreakm_r,  // [15]    ebreakm
    6'h0,  // [14:9]  ebreaks/u, stepie, stopcount/time
    hart_halt_cause_i,  // [8:6]   cause (1=ebreak,2=trig,3=haltreq,4=step,5=resethalt)
    3'h0,  // [5:3]   reservado / mprven / nmip
    dcsr_step_r,  // [2]     step
    2'b11  // [1:0]   prv = Machine mode
  };

  wire trig_valid = (tselect_r < 2'd2);
  wire trig_idx = tselect_r[0];
  wire [31:0] tdata1_val = trig_valid ? {4'd2,  // [31:28] type = 2 (address match mcontrol)
  trig_dmode_r[trig_idx],  // [27]   dmode
  6'd0,  // [26:21] maskmax = 0 (exact match)
  1'b0,  // [20]    hit
  1'b0,  // [19]    select = 0 (address)
  1'b0,  // [18]    timing = 0 (before execution)
  2'd0,  // [17:16] sizelo
  4'd1,  // [15:12] action = 1 (enter Debug Mode)
  1'b0,  // [11]    chain
  4'd0,  // [10:7]  match = 0 (equal)
  trig_m_r[trig_idx],  // [6]     m (enabled in M-mode)
  1'b0,  // [5]     reservado
  1'b0,  // [4]     s
  1'b0,  // [3]     u
  trig_exec_r[trig_idx],  // [2]     execute
  1'b0,  // [1]     store
  1'b0  // [0]     load
  } : 32'h0000_0000;

  wire [31:0] tdata2_val = trig_valid ? trig_addr_r[trig_idx] : 32'h0000_0000;

  // ---------------------------------------------------------------------------
  // Lógica secuencial principal (100 MHz, reset síncrono activo bajo)
  // ---------------------------------------------------------------------------
  always @(posedge clk) begin
    if (!rst_n) begin
      dmactive_r        <= 1'b0;
      haltreq_r         <= 1'b0;
      resume_pending_r  <= 1'b0;
      resumeack_r       <= 1'b0;
      ndmreset_r        <= 1'b0;
      resethaltreq_r    <= 1'b0;
      havereset_r       <= 1'b0;
      acmd_state_r      <= ACMD_IDLE;
      acmd_write_r      <= 1'b0;
      acmd_reg_r        <= 5'd0;
      cmderr_r          <= CMDERR_NONE;
      data0_r           <= 32'h0;
      dcsr_ebreakm_r    <= 1'b0;
      dcsr_step_r       <= 1'b0;
      hart_pc_we_o      <= 1'b0;
      hart_pc_wdata_o   <= 32'h0;
      tselect_r         <= 2'd0;
      trig_dmode_r[0]   <= 1'b0;
      trig_dmode_r[1]   <= 1'b0;
      trig_m_r[0]       <= 1'b0;
      trig_m_r[1]       <= 1'b0;
      trig_exec_r[0]    <= 1'b0;
      trig_exec_r[1]    <= 1'b0;
      trig_addr_r[0]    <= 32'h0;
      trig_addr_r[1]    <= 32'h0;

      sbbusyerror_r     <= 1'b0;
      sbreadonaddr_r    <= 1'b0;
      sbaccess_r        <= 3'd2;  // 32 bits por defecto (Spec 0.13.2)
      sbautoincrement_r <= 1'b0;
      sbreadondata_r    <= 1'b0;
      sberror_r         <= SBERR_NONE;
      sbaddr_r          <= 32'h0;
      sbdata0_r         <= 32'h0;
      sbus_valid_r      <= 1'b0;
      sbus_write_r      <= 1'b0;
    end else begin
      // Pulsos de 1 ciclo por defecto en 0
      hart_pc_we_o <= 1'b0;

      // Actualización de dmactive (único bit escribible cuando dmactive_r == 0)
      if (dmi_write && (dmi_regaddr == ADDR_DMCONTROL)) begin
        dmactive_r <= dmi_pwdata[0];
      end

      if (!dmactive_r) begin
        // Mientras dmactive=0, el resto del estado del DM permanece en reset
        haltreq_r         <= 1'b0;
        resume_pending_r  <= 1'b0;
        resumeack_r       <= 1'b0;
        ndmreset_r        <= 1'b0;
        resethaltreq_r    <= 1'b0;
        havereset_r       <= 1'b0;
        acmd_state_r      <= ACMD_IDLE;
        acmd_write_r      <= 1'b0;
        acmd_reg_r        <= 5'd0;
        cmderr_r          <= CMDERR_NONE;
        data0_r           <= 32'h0;
        dcsr_ebreakm_r    <= 1'b0;
        dcsr_step_r       <= 1'b0;
        tselect_r         <= 2'd0;
        trig_dmode_r[0]   <= 1'b0;
        trig_dmode_r[1]   <= 1'b0;
        trig_m_r[0]       <= 1'b0;
        trig_m_r[1]       <= 1'b0;
        trig_exec_r[0]    <= 1'b0;
        trig_exec_r[1]    <= 1'b0;
        trig_addr_r[0]    <= 32'h0;
        trig_addr_r[1]    <= 32'h0;

        sbbusyerror_r     <= 1'b0;
        sbreadonaddr_r    <= 1'b0;
        sbaccess_r        <= 3'd2;  // 32 bits por defecto (Spec 0.13.2)
        sbautoincrement_r <= 1'b0;
        sbreadondata_r    <= 1'b0;
        sberror_r         <= SBERR_NONE;
        sbaddr_r          <= 32'h0;
        sbdata0_r         <= 32'h0;
        sbus_valid_r      <= 1'b0;
        sbus_write_r      <= 1'b0;
      end else begin
        // 1. Seguimiento de reset del hart (sticky hasta ackhavereset=1)
        if (hart_unavail) begin
          havereset_r      <= 1'b1;
          resume_pending_r <= 1'b0;
        end

        // 2. Cierre de petición de resume en cuanto el hart entra en ejecución
        if (resume_pending_r && hart_running) begin
          resume_pending_r <= 1'b0;
          resumeack_r      <= 1'b1;
        end

        // 3. Cierre de acceso abstracto a GPR (1 ciclo en escritura, 2 ciclos en lectura registrada)
        if (acmd_state_r == ACMD_REG) begin
          if (acmd_write_r) begin
            acmd_state_r <= ACMD_IDLE;
          end else begin
            acmd_state_r <= ACMD_REG_WAIT;
          end
        end else if (acmd_state_r == ACMD_REG_WAIT) begin
          data0_r      <= hart_reg_rdata_i;
          acmd_state_r <= ACMD_IDLE;
        end

        // 3b. Cierre de transacción SBA al recibir sbus_ready_i del SoC/bram_ecc
        if (sbus_valid_r && sbus_ready_i) begin
          sbus_valid_r <= 1'b0;
          if (sbus_err_i) begin
            sberror_r <= SBERR_BUS;
          end else begin
            if (!sbus_write_r) begin
              sbdata0_r <= sb_rdata_aligned;
            end
            if (sbautoincrement_r) begin
              sbaddr_r <= sbaddr_r + sb_inc;
            end
          end
        end

        // 4. Procesamiento de escrituras DMI desde OpenOCD
        if (dmi_write) begin
          case (dmi_regaddr)
            ADDR_DMCONTROL: begin
              // Si esta misma escritura apaga dmactive, el siguiente ciclo reseteará el DM
              if (dmi_pwdata[0]) begin
                haltreq_r  <= dmi_pwdata[31];
                ndmreset_r <= dmi_pwdata[1];

                if (dmi_pwdata[28] && !hart_unavail) begin
                  havereset_r <= 1'b0;  // ackhavereset (W1)
                end

                if (dmi_pwdata[3]) begin
                  resethaltreq_r <= 1'b1;  // setresethaltreq (W1)
                end else if (dmi_pwdata[2]) begin
                  resethaltreq_r <= 1'b0;  // clrresethaltreq (W1)
                end

                // resumereq (W1): ignorado si haltreq=1 en la misma escritura
                if (dmi_pwdata[30] && !dmi_pwdata[31]) begin
                  if (hart_running) begin
                    resume_pending_r <= 1'b0;
                    resumeack_r      <= 1'b1;
                  end else if (hart_halted) begin
                    resume_pending_r <= 1'b1;
                    resumeack_r      <= 1'b0;
                  end
                end
              end
            end

            ADDR_DATA0: begin
              if (acmd_busy) begin
                if (cmderr_r == CMDERR_NONE) cmderr_r <= CMDERR_BUSY;
              end else begin
                data0_r <= dmi_pwdata;
              end
            end

            ADDR_ABSTRACTCS: begin
              if (acmd_busy) begin
                if (cmderr_r == CMDERR_NONE) cmderr_r <= CMDERR_BUSY;
              end else begin
                // W1C sobre cmderr[2:0] (bits [10:8])
                cmderr_r <= cmderr_r & ~dmi_pwdata[10:8];
              end
            end

            ADDR_COMMAND: begin
              if (acmd_busy) begin
                if (cmderr_r == CMDERR_NONE) cmderr_r <= CMDERR_BUSY;
              end else if (cmderr_r == CMDERR_NONE) begin
                if (cmd_type != 8'h00 || cmd_postexec || cmd_postinc) begin
                  cmderr_r <= CMDERR_NOTSUP;
                end else if (!cmd_transfer) begin
                  // transfer=0 y postexec=0 es un NOP válido
                  cmderr_r <= CMDERR_NONE;
                end else if (cmd_aarsize != 3'd2) begin
                  // Solo se soportan accesos de 32 bits (RV32I)
                  cmderr_r <= CMDERR_NOTSUP;
                end else if (!hart_halted) begin
                  cmderr_r <= CMDERR_HALTRESUME;
                end else if (cmd_is_gpr) begin
                  // Acceso a x0..x31 (0x1000..0x101F)
                  if (cmd_regno[4:0] == 5'd0) begin
                    if (!cmd_write) data0_r <= 32'h0000_0000;
                  end else begin
                    acmd_state_r <= ACMD_REG;
                    acmd_write_r <= cmd_write;
                    acmd_reg_r   <= cmd_regno[4:0];
                  end
                end else begin
                  // Acceso a CSRs mínimos necesarios para OpenOCD/GDB
                  case (cmd_regno)
                    REGNO_DCSR: begin
                      if (cmd_write) begin
                        dcsr_ebreakm_r <= data0_r[15];
                        dcsr_step_r    <= data0_r[2];
                      end else begin
                        data0_r <= dcsr_val;
                      end
                    end

                    REGNO_DPC: begin
                      if (cmd_write) begin
                        hart_pc_we_o    <= 1'b1;
                        hart_pc_wdata_o <= {data0_r[31:2], 2'b00};
                      end else begin
                        data0_r <= hart_pc_rdata_i;
                      end
                    end

                    REGNO_MSTATUS: begin
                      if (!cmd_write) begin
                        data0_r <= 32'h0000_1800;  // MPP=11 (M-mode), MBE=0
                      end
                    end

                    16'h0F11, 16'h0F12, 16'h0F13, 16'h0F14: begin
                      if (!cmd_write) begin
                        data0_r <= 32'h0000_0000;  // mvendorid/marchid/mimpid/mhartid
                      end
                    end

                    REGNO_MISA: begin
                      if (!cmd_write) begin
                        data0_r <= 32'h4000_0100;  // MXL=1 (32b), extensión I (RV32I)
                      end
                    end

                    REGNO_TSELECT: begin
                      if (cmd_write) begin
                        tselect_r <= (data0_r >= 32'd2) ? 2'd2 : data0_r[1:0];
                      end else begin
                        data0_r <= {30'd0, tselect_r};
                      end
                    end

                    REGNO_TDATA1: begin
                      if (cmd_write) begin
                        if (trig_valid) begin
                          trig_dmode_r[trig_idx] <= data0_r[27];
                          trig_m_r[trig_idx]     <= data0_r[6];
                          trig_exec_r[trig_idx]  <= data0_r[2];
                        end
                      end else begin
                        data0_r <= tdata1_val;
                      end
                    end

                    REGNO_TDATA2: begin
                      if (cmd_write) begin
                        if (trig_valid) begin
                          trig_addr_r[trig_idx] <= {data0_r[31:2], 2'b00};
                        end
                      end else begin
                        data0_r <= tdata2_val;
                      end
                    end

                    default: begin
                      cmderr_r <= CMDERR_NOTSUP;
                    end
                  endcase
                end
              end
            end

            ADDR_SBCS: begin
              // W1C sobre sbbusyerror (bit 22) y sberror (bits [14:12])
              if (dmi_pwdata[22]) sbbusyerror_r <= 1'b0;
              sberror_r <= sberror_r & ~dmi_pwdata[14:12];
              if (!sbbusy) begin
                sbreadonaddr_r    <= dmi_pwdata[20];
                sbaccess_r        <= dmi_pwdata[19:17];
                sbautoincrement_r <= dmi_pwdata[16];
                sbreadondata_r    <= dmi_pwdata[15];
              end
            end

            ADDR_SBADDRESS0: begin
              if (sbbusy) begin
                sbbusyerror_r <= 1'b1;
              end else begin
                sbaddr_r <= dmi_pwdata;
                if (sbreadonaddr_r && sb_no_err) begin
                  if (sb_chk_err != SBERR_NONE) begin
                    sberror_r <= sb_chk_err;
                  end else begin
                    sbus_valid_r <= 1'b1;
                    sbus_write_r <= 1'b0;
                  end
                end
              end
            end

            ADDR_SBDATA0: begin
              if (sbbusy) begin
                sbbusyerror_r <= 1'b1;
              end else if (sb_no_err) begin
                sbdata0_r <= dmi_pwdata;
                if (sb_chk_err != SBERR_NONE) begin
                  sberror_r <= sb_chk_err;
                end else begin
                  sbus_valid_r <= 1'b1;
                  sbus_write_r <= 1'b1;
                end
              end
            end

            default: begin
            end
          endcase
        end
        // 5. Lectura DMI sobre sbdata0: detecta sbbusyerror o dispara siguiente lectura (sbreadondata)
        if (dmi_read && (dmi_regaddr == ADDR_SBDATA0)) begin
          if (sbbusy) begin
            sbbusyerror_r <= 1'b1;
          end else if (sbreadondata_r && sb_no_err) begin
            if (sb_chk_err != SBERR_NONE) begin
              sberror_r <= sb_chk_err;
            end else begin
              sbus_valid_r <= 1'b1;
              sbus_write_r <= 1'b0;
            end
          end
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Multiplexor combinacional de lectura DMI (dmi_prdata)
  // ---------------------------------------------------------------------------
  always @(*) begin
    case (dmi_regaddr)
      ADDR_DATA0: dmi_prdata = data0_r;

      ADDR_DMCONTROL:
      dmi_prdata = {
        1'b0,  // [31]    haltreq (W-only)
        1'b0,  // [30]    resumereq (W1)
        1'b0,  // [29]    hartreset
        1'b0,  // [28]    ackhavereset (W1)
        1'b0,  // [27]    reservado
        1'b0,  // [26]    hasel (1 solo hart)
        10'h0,  // [25:16] hartsello = 0 (hartsellen = 0)
        10'h0,  // [15:6]  hartselhi
        2'b00,  // [5:4]   reservado
        2'b00,  // [3:2]   set/clrresethaltreq (W1)
        ndmreset_r,  // [1]     ndmreset
        dmactive_r  // [0]     dmactive
      };

      ADDR_DMSTATUS:
      dmi_prdata = {
        9'h0,  // [31:23] reservado
        1'b0,  // [22]    impebreak = 0 (sin progbuf)
        2'b00,  // [21:20] reservado
        havereset_r,  // [19]    allhavereset
        havereset_r,  // [18]    anyhavereset
        resumeack_r,  // [17]    allresumeack
        resumeack_r,  // [16]    anyresumeack
        1'b0,  // [15]    allnonexistent
        1'b0,  // [14]    anynonexistent
        hart_unavail,  // [13]    allunavail
        hart_unavail,  // [12]    anyunavail
        hart_running,  // [11]    allrunning
        hart_running,  // [10]    anyrunning
        hart_halted,  // [9]     allhalted
        hart_halted,  // [8]     anyhalted
        1'b1,  // [7]     authenticated
        1'b0,  // [6]     authbusy
        1'b1,  // [5]     hasresethaltreq = 1
        1'b0,  // [4]     confstrptrvalid
        4'd2  // [3:0]   version = 2 (RISC-V Debug Spec 0.13.2)
      };

      ADDR_HARTINFO: dmi_prdata = 32'h0000_0000;

      ADDR_ABSTRACTCS:
      dmi_prdata = {
        3'd0,  // [31:29] reservado
        5'd0,  // [28:24] progbufsize = 0 (Abstract-Only)
        11'd0,  // [23:13] reservado
        acmd_busy,  // [12]    busy
        1'b0,  // [11]    reservado
        cmderr_r,  // [10:8]  cmderr
        4'd0,  // [7:4]   reservado
        4'd1  // [3:0]   datacount = 1 (data0)
      };

      ADDR_COMMAND:      dmi_prdata = 32'h0000_0000;
      ADDR_ABSTRACTAUTO: dmi_prdata = 32'h0000_0000;
      ADDR_HALTSUM0:     dmi_prdata = {31'd0, hart_halted};

      ADDR_SBCS:
      dmi_prdata = {
        3'd1,  // [31:29] sbversion = 1 (Debug Spec 0.13.2)
        6'd0,  // [28:23] reservado
        sbbusyerror_r,  // [22]    sbbusyerror
        sbbusy,  // [21]    sbbusy
        sbreadonaddr_r,  // [20]    sbreadonaddr
        sbaccess_r,  // [19:17] sbaccess (0=8b, 1=16b, 2=32b)
        sbautoincrement_r,  // [16]    sbautoincrement
        sbreadondata_r,  // [15]    sbreadondata
        sberror_r,  // [14:12] sberror
        7'd32,  // [11:5]  sbasize = 32 bits
        5'b00111  // [4:0]   sbaccess32/16/8 soportados
      };

      ADDR_SBADDRESS0: dmi_prdata = sbaddr_r;
      ADDR_SBDATA0:    dmi_prdata = sbdata0_r;

      default: dmi_prdata = 32'h0000_0000;
    endcase
  end

endmodule

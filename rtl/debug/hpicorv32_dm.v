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
    input  wire [ 8:0] dmi_paddr,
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
    output wire [31:0] bp1_addr_o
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

  // Códigos de error de abstractcs.cmderr (Spec 0.13.2 Tabla 3.3)
  localparam [2:0] CMDERR_NONE = 3'd0;
  localparam [2:0] CMDERR_BUSY = 3'd1;
  localparam [2:0] CMDERR_NOTSUP = 3'd2;
  localparam [2:0] CMDERR_HALTRESUME = 3'd4;

  // Registros accesibles por comando abstracto Access Register (cmdtype = 0)
  localparam [15:0] REGNO_MISA = 16'h0301;
  localparam [15:0] REGNO_TSELECT = 16'h07A0;
  localparam [15:0] REGNO_TDATA1 = 16'h07A1;
  localparam [15:0] REGNO_TDATA2 = 16'h07A2;
  localparam [15:0] REGNO_DCSR = 16'h07B0;
  localparam [15:0] REGNO_DPC = 16'h07B1;

  // Estados de la micro-FSM de comandos abstractos
  localparam [0:0] ACMD_IDLE = 1'b0;
  localparam [0:0] ACMD_REG = 1'b1;

  // ---------------------------------------------------------------------------
  // Decodificación APB-DMI (sin estados de espera: respuesta en 1 ciclo)
  // ---------------------------------------------------------------------------
  wire [6:0] dmi_regaddr = dmi_paddr[8:2];
  wire       dmi_write = dmi_psel && dmi_penable && dmi_pwrite;

  assign dmi_pready  = 1'b1;
  assign dmi_pslverr = 1'b0;

  // ---------------------------------------------------------------------------
  // Registros internos del Debug Module
  // ---------------------------------------------------------------------------
  reg         dmactive_r;
  reg         haltreq_r;
  reg         resume_pending_r;
  reg         resumeack_r;
  reg         ndmreset_r;
  reg         resethaltreq_r;
  reg         havereset_r;

  // Estado de comandos abstractos y data0
  reg         acmd_state_r;
  reg         acmd_write_r;
  reg  [ 4:0] acmd_reg_r;
  reg  [ 2:0] cmderr_r;
  reg  [31:0] data0_r;

  // Campos editables de dcsr (0x7B0)
  reg         dcsr_ebreakm_r;
  reg         dcsr_step_r;

  // 2 triggers hardware (tselect=0,1; tselect>=2 devuelve type=0)
  reg  [ 1:0] tselect_r;
  reg         trig_dmode_r                                   [0:1];
  reg         trig_m_r                                       [0:1];
  reg         trig_exec_r                                    [0:1];
  reg  [31:0] trig_addr_r                                    [0:1];

  // Señales de estado derivadas del hart
  wire        hart_unavail = ndmreset_r || !sys_reset_done_i;
  wire        hart_halted = !hart_unavail && hart_halted_i;
  wire        hart_running = !hart_unavail && !hart_halted_i;
  wire        acmd_busy = (acmd_state_r != ACMD_IDLE);

  // Salidas de control hacia SoC y CPU
  assign sys_reset_req_o          = ndmreset_r;
  assign hart_req_halt_o          = haltreq_r;
  assign hart_req_halt_on_reset_o = resethaltreq_r;
  assign hart_req_resume_o        = resume_pending_r && !haltreq_r;
  assign hart_step_o              = dcsr_step_r;
  assign hart_ebreak_halt_o       = dcsr_ebreakm_r;

  assign hart_reg_en_o            = (acmd_state_r == ACMD_REG);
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

endmodule

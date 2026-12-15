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

endmodule

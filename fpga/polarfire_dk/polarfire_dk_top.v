// =============================================================================
// Proyecto:     HPicoRV32 (Hardened PicoRV32)
// Módulo:       polarfire_dk_top.v
// Descripción:  Wrapper de placa para Microchip PolarFire SoC Discovery Kit
//               (PF_CCC 50->100 MHz, UART FTDI y 7 LEDs de usuario)
// Reloj/Reset:  REF_CLK_50MHz (50 MHz) -> clk_100m (PF_CCC) | USER_RST (activo bajo)
// =============================================================================

`timescale 1 ns / 1 ps

module polarfire_dk_top (
    input  REF_CLK_50MHz,  // Oscilador de fabric a 50 MHz (pin R18, Bank0 1.8V)
    input  USER_RST,       // Pulsador SWITCH2 activo bajo (pin U18)
    input  RX,             // UART RX desde FTDI (pin W21)
    output TX,             // UART TX hacia FTDI (pin Y21)
    output LED1,           // leds[0] (pin T18)
    output LED2,           // leds[1] (pin V17)
    output LED3,           // leds[2] (pin U20)
    output LED4,           // leds[3] (pin U21)
    output LED5,           // leds[4] (pin AA18)
    output LED6,           // leds[5] (pin V16)
    output LED7            // trap    (pin U15)
);

  // PLL PF_CCC: multiplica 50 MHz -> 100 MHz para mantener intacto el divisor UART de soc.v
  wire clk_100m;
  wire pll_lock;

  PF_CCC_C0 u_ccc (
      .REF_CLK_0        (REF_CLK_50MHz),
      .OUT0_FABCLK_0    (clk_100m),
      .PLL_LOCK_0       (pll_lock),
      .PLL_POWERDOWN_N_0(1'b1)
  );

  // Mantiene el SoC en reset hasta que el botón esté suelto y el PLL enganchado
  wire soc_resetn = USER_RST & pll_lock;

  wire        soc_trap;
  wire [14:0] soc_leds;

  soc #(
      .IMEM_WORDS    (8192),
      .DMEM_WORDS    (2048),
      .ENABLE_TMR    (1'b1),
      .ENABLE_REG_ECC(1'b1),
      .ENABLE_MEM_ECC(1'b1)
  ) u_soc (
      .clk   (clk_100m),
      .resetn(soc_resetn),
      .trap  (soc_trap),
      .leds  (soc_leds),
      .ser_tx(TX),
      .ser_rx(RX)
  );

  assign LED1 = soc_leds[0];
  assign LED2 = soc_leds[1];
  assign LED3 = soc_leds[2];
  assign LED4 = soc_leds[3];
  assign LED5 = soc_leds[4];
  assign LED6 = soc_leds[5];
  assign LED7 = soc_trap;

endmodule

import uart_defs::*;

module UART (
  // APB Bus Interface
  input  logic                  PCLK,
  input  logic                  PRESETn,
  input  logic [4:0]            PADDR,
  input  logic                  PSEL,
  input  logic                  PENABLE,
  input  logic                  PWRITE,
  input  logic [31:0]           PWDATA,
  output logic                  PREADY,
  output logic [31:0]           PRDATA,
  output logic                  PSLVERR,

  // Serial interface
  output logic                  tx_serial,
  input  logic                  rx_serial,
  input  logic                  cts_n,
  output logic                  rts_n,

  // Interrupt Outputs (Masked)
  output logic                  irq_tx_ready,
  output logic                  irq_tx_done,
  output logic                  irq_rx_done,
  output logic                  irq_rx_parity,
  output logic                  irq_rx_framing,
  output logic                  irq_rx_overrun,
  output logic                  irq_cts,
  output logic                  irq
);

  // Internal wires connecting Register File to UART Core
  logic [7:0]   tx_data_hw;
  logic         tx_valid_hw;
  logic         tx_ready_hw;
  logic         tx_accepted_hw;
  logic         tx_done_hw;

  logic [7:0]   rx_data_hw;
  logic         rx_valid_hw;
  logic         rx_parity_error_hw;
  logic         rx_framing_error_hw;

  data_size_e   data_size_ctrl;
  parity_ctrl_e parity_ctrl;
  stop_bits_e   stop_bits_ctrl;
  logic [15:0]  baud_div;
  logic         tx_enable_ctrl;
  logic         rx_enable_ctrl;
  logic         rtse;
  logic         ctse;
  logic         rx_buffer_full;
  logic         cts_changed;
  logic         tx_start_allowed;

  (* ASYNC_REG = "TRUE" *) logic cts_meta_n, cts_sync_n;
  logic cts_prev_n;
  logic [2:0] cts_sample_valid;

  // Gated core interfaces based on enable signals
  logic         tx_valid_gated;
  logic         rx_serial_gated;

  assign tx_valid_gated  = tx_valid_hw && tx_enable_ctrl;
  assign rx_serial_gated = rx_enable_ctrl ? rx_serial : 1'b1;
  assign tx_start_allowed = !ctse || (cts_sample_valid[1] && !cts_sync_n);
  assign cts_changed = ctse && cts_sample_valid[2] && (cts_sync_n != cts_prev_n);

  always_ff @(posedge PCLK or negedge PRESETn) begin
    if (!PRESETn) begin
      cts_meta_n       <= 1'b1;
      cts_sync_n       <= 1'b1;
      cts_prev_n       <= 1'b1;
      cts_sample_valid <= '0;
      rts_n            <= 1'b1;
    end else begin
      cts_meta_n       <= cts_n;
      cts_sync_n       <= cts_meta_n;
      cts_prev_n       <= cts_sync_n;
      cts_sample_valid <= {cts_sample_valid[1:0], 1'b1};
      // Registered so the peer's asynchronous cts_n input never sees a glitch.
      rts_n            <= !(rtse && rx_enable_ctrl && !rx_buffer_full);
    end
  end

  // Instantiate Register File (CSRs with APB bus interface)
  uart_reg_file u_reg_file (
    .PCLK                 (PCLK),
    .PRESETn              (PRESETn),
    .PADDR                (PADDR),
    .PSEL                 (PSEL),
    .PENABLE              (PENABLE),
    .PWRITE               (PWRITE),
    .PWDATA               (PWDATA),
    .PREADY               (PREADY),
    .PRDATA               (PRDATA),
    .PSLVERR              (PSLVERR),
    .tx_ready_hw          (tx_ready_hw),
    .tx_accepted_hw       (tx_accepted_hw),
    .tx_done_hw           (tx_done_hw),
    .rx_data_hw           (rx_data_hw),
    .rx_valid_hw          (rx_valid_hw),
    .rx_parity_error_hw   (rx_parity_error_hw),
    .rx_framing_error_hw  (rx_framing_error_hw),
    .cts_changed          (cts_changed),
    .rx_buffer_full       (rx_buffer_full),
    .tx_data_hw           (tx_data_hw),
    .tx_valid_hw          (tx_valid_hw),
    .data_size_ctrl       (data_size_ctrl),
    .parity_ctrl          (parity_ctrl),
    .stop_bits_ctrl       (stop_bits_ctrl),
    .baud_div             (baud_div),
    .tx_enable_ctrl       (tx_enable_ctrl),
    .rx_enable_ctrl       (rx_enable_ctrl),
    .rtse                 (rtse),
    .ctse                 (ctse),
    .irq_tx_ready         (irq_tx_ready),
    .irq_tx_done          (irq_tx_done),
    .irq_rx_done          (irq_rx_done),
    .irq_rx_parity        (irq_rx_parity),
    .irq_rx_framing       (irq_rx_framing),
    .irq_rx_overrun       (irq_rx_overrun),
    .irq_cts              (irq_cts),
    .irq                  (irq)
  );

  // Instantiate UART Core (TX + RX)
  uart_top u_core (
    .clk                  (PCLK),
    .rst_n                (PRESETn),
    .tx_data              (tx_data_hw),
    .tx_valid             (tx_valid_gated),
    .tx_start_allowed     (tx_start_allowed),
    .tx_ready             (tx_ready_hw),
    .tx_accepted          (tx_accepted_hw),
    .tx_done              (tx_done_hw),
    .rx_data              (rx_data_hw),
    .rx_valid             (rx_valid_hw),
    .rx_parity_error      (rx_parity_error_hw),
    .rx_framing_error     (rx_framing_error_hw),
    .data_size_ctrl       (data_size_ctrl),
    .parity_ctrl          (parity_ctrl),
    .stop_bits_ctrl       (stop_bits_ctrl),
    .baud_div             (baud_div),
    .tx_serial            (tx_serial),
    .rx_serial            (rx_serial_gated)
  );

endmodule

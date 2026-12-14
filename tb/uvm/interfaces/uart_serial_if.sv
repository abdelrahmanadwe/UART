`timescale 1ns/1ps

interface uart_serial_if;
  logic tx_serial;
  logic rx_serial;
  logic cts_n = 1'b1;
  logic rts_n;
  bit   run_flow_control_checks;
  bit   flow_control_checks_done;
endinterface

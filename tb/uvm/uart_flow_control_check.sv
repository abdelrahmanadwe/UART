`timescale 1ns/1ps

module uart_flow_control_check (
  input  logic clk,
  input  logic rst_n,
  input  bit   start,
  output bit   done
);
  import uvm_pkg::*;

  localparam logic [4:0] CFG = 'h00, STATUS = 'h04, IER = 'h08, DATA = 'h0C, BAUD = 'h10;
  localparam logic [31:0] CTS_MASK = 'h40;
  localparam int BIT_CYCLES = 64;

  apb_if bus_a(clk, rst_n);
  apb_if bus_b(clk, rst_n);
  bit linked;
  bit cts_n;
  bit a_rst_n = 1'b1;  // Resets dut_a alone for test_reset_masking.
  int unsigned cycle;
  always @(posedge clk) cycle++;
  bit rx_serial = 1'b1;
  wire a_tx, a_rts_n, a_irq_cts, a_irq;
  wire b_tx, b_rts_n;

  UART dut_a (
    .PCLK(clk), .PRESETn(rst_n && a_rst_n), .PADDR(bus_a.PADDR),
    .PSEL(bus_a.PSEL), .PENABLE(bus_a.PENABLE), .PWRITE(bus_a.PWRITE),
    .PWDATA(bus_a.PWDATA), .PREADY(bus_a.PREADY), .PRDATA(bus_a.PRDATA),
    .PSLVERR(bus_a.PSLVERR), .tx_serial(a_tx), .rx_serial(linked ? b_tx : rx_serial),
    .cts_n(linked ? b_rts_n : cts_n), .rts_n(a_rts_n),
    .irq_tx_ready(), .irq_tx_done(), .irq_rx_done(), .irq_rx_parity(),
    .irq_rx_framing(), .irq_rx_overrun(), .irq_cts(a_irq_cts), .irq(a_irq)
  );

  UART dut_b (
    .PCLK(clk), .PRESETn(rst_n), .PADDR(bus_b.PADDR),
    .PSEL(bus_b.PSEL), .PENABLE(bus_b.PENABLE), .PWRITE(bus_b.PWRITE),
    .PWDATA(bus_b.PWDATA), .PREADY(bus_b.PREADY), .PRDATA(bus_b.PRDATA),
    .PSLVERR(bus_b.PSLVERR), .tx_serial(b_tx), .rx_serial(a_tx),
    .cts_n(a_rts_n), .rts_n(b_rts_n),
    .irq_tx_ready(), .irq_tx_done(), .irq_rx_done(), .irq_rx_parity(),
    .irq_rx_framing(), .irq_rx_overrun(), .irq_cts(), .irq()
  );

  task automatic check(input logic condition, input string reason);
    if (condition !== 1'b1)
      uvm_report_fatal("FLOW_CONTROL", reason);
  endtask

  task automatic idle_bus(input virtual apb_if bus);
    bus.PSEL = 0;
    bus.PENABLE = 0;
    bus.PWRITE = 0;
    bus.PADDR = 0;
    bus.PWDATA = 0;
  endtask

  task automatic transfer(
    input virtual apb_if bus,
    input bit write,
    input logic [4:0] addr,
    input logic [31:0] data,
    output logic [31:0] result
  );
    @(negedge clk);
    bus.PADDR = addr;
    bus.PWRITE = write;
    bus.PWDATA = data;
    bus.PSEL = 1;
    @(negedge clk);
    bus.PENABLE = 1;
    @(posedge clk);
    check(bus.PREADY && !bus.PSLVERR, $sformatf("APB failed at address %h", addr));
    result = bus.PRDATA;
    @(negedge clk);
    idle_bus(bus);
  endtask

  task automatic write_reg(input virtual apb_if bus, input logic [4:0] addr,
                           input logic [31:0] data);
    logic [31:0] ignored;
    transfer(bus, 1, addr, data, ignored);
  endtask

  task automatic expect_reg(input virtual apb_if bus, input logic [4:0] addr,
                            input logic [31:0] expected, input logic [31:0] mask = '1);
    logic [31:0] result;
    transfer(bus, 0, addr, '0, result);
    check((result & mask) == expected,
          $sformatf("APB address %h returned %h, expected %h with mask %h",
                    addr, result, expected, mask));
  endtask

  task automatic wait_status(input virtual apb_if bus, input logic [31:0] mask);
    logic [31:0] result;
    do transfer(bus, 0, STATUS, '0, result);
    while ((result & mask) != mask);
  endtask

  task automatic expect_irq(input bit expected);
    check((a_irq_cts == expected) && (a_irq == expected),
          $sformatf("Expected irq_cts and irq to both be %b", expected));
  endtask

  task automatic send_rx(input logic [7:0] data);
    @(negedge clk);
    rx_serial = 0;
    for (int i = 0; i < 8; i++) begin
      repeat (BIT_CYCLES) @(negedge clk);
      rx_serial = data[i];
    end
    repeat (BIT_CYCLES) @(negedge clk);
    rx_serial = 1;
    repeat (BIT_CYCLES) @(negedge clk);
  endtask

  // Set started when wait_tx_start has already seen the start bit begin.
  task automatic expect_tx(input logic [7:0] data, input bit started = 0);
    if (!started) @(negedge a_tx);
    repeat (BIT_CYCLES / 2) @(negedge clk);
    check(a_tx == 0, "TX start bit was shortened");
    for (int i = 0; i < 8; i++) begin
      repeat (BIT_CYCLES) @(negedge clk);
      check(a_tx == data[i], $sformatf("TX bit %0d of %h did not match", i, data));
    end
    repeat (BIT_CYCLES) @(negedge clk);
    check(a_tx == 1, "TX stop bit was missing");
  endtask

  // Counts clocks until TX begins a start bit, failing after max_wait.
  task automatic wait_tx_start(input int max_wait, output int waited);
    waited = 0;
    while (a_tx !== 1'b0) begin
      check(waited < max_wait, $sformatf("TX did not start a frame within %0d cycles", max_wait));
      @(negedge clk);
      waited++;
    end
  endtask

  task automatic expect_idle_tx(input int cycles);
    repeat (cycles) begin
      @(negedge clk);
      check(a_tx == 1, "TX started while the peer requested a pause");
    end
  endtask

  task automatic test_cts_interrupt();
    expect_reg(bus_a, CFG, 'h18);
    expect_reg(bus_a, STATUS, 'h10);
    expect_reg(bus_a, IER, 'h0);
    check(a_rts_n == 1, "RTS was asserted with flow control disabled");

    write_reg(bus_a, IER, CTS_MASK);
    cts_n = 1;
    expect_reg(bus_a, STATUS, '0, CTS_MASK);
    expect_irq(0);

    write_reg(bus_a, CFG, 'h818);
    expect_reg(bus_a, CFG, 'h818);
    expect_reg(bus_a, STATUS, '0, CTS_MASK);
    expect_irq(0);
    write_reg(bus_a, IER, 0);
    cts_n = 0;
    @(negedge clk);
    expect_reg(bus_a, STATUS, CTS_MASK, CTS_MASK);
    expect_irq(0);
    write_reg(bus_a, IER, CTS_MASK);
    expect_reg(bus_a, IER, CTS_MASK);
    expect_irq(1);
    expect_reg(bus_a, DATA, 0);
    expect_irq(1);

    // The synchronized rising edge reaches the flag on this W1C access.
    cts_n = 1;
    write_reg(bus_a, STATUS, CTS_MASK);
    expect_reg(bus_a, STATUS, CTS_MASK, CTS_MASK);
    expect_irq(1);
    write_reg(bus_a, STATUS, 0);
    expect_irq(1);
    write_reg(bus_a, STATUS, CTS_MASK);
    expect_reg(bus_a, STATUS, 0, CTS_MASK);
    expect_irq(0);

    cts_n = 0;
    @(negedge clk);
    expect_reg(bus_a, STATUS, CTS_MASK, CTS_MASK);
    write_reg(bus_a, CFG, 'h018);
    expect_irq(1);
    write_reg(bus_a, STATUS, CTS_MASK);
    cts_n = 1;
    expect_reg(bus_a, STATUS, '0, CTS_MASK);
    expect_irq(0);
    write_reg(bus_a, IER, 0);
  endtask

  task automatic test_tx();
    write_reg(bus_a, BAUD, 4);
    write_reg(bus_a, CFG, 'h918);
    write_reg(bus_a, DATA, 'hA5);
    expect_reg(bus_a, STATUS, 0, 'h11);
    expect_idle_tx(BIT_CYCLES * 10);

    fork
      expect_tx('hA5);
      begin
        @(negedge clk);
        cts_n = 0;
        repeat (BIT_CYCLES * 3) @(negedge clk);
        cts_n = 1;
        wait_status(bus_a, 'h10);
        write_reg(bus_a, DATA, 'h5A);
      end
    join
    wait_status(bus_a, 'h01);
    expect_idle_tx(BIT_CYCLES * 10);
    expect_reg(bus_a, STATUS, 0, 'h10);
    write_reg(bus_a, STATUS, 'h01);

    fork
      expect_tx('h5A);
      begin
        @(negedge clk);
        cts_n = 0;
      end
    join
    wait_status(bus_a, 'h01);
    expect_idle_tx(BIT_CYCLES * 10);
    expect_reg(bus_a, STATUS, 'h10, 'h10);
  endtask

  // The second byte is written during the first frame's last stop bit, so the
  // FSM must go from the last stop cycle straight to the next start bit.
  task automatic back_to_back(input logic [31:0] cfg, input logic [7:0] first,
                              input logic [7:0] second, input int stop_bits);
    int waited;
    int unsigned first_start, frame_cycles;
    frame_cycles = (9 + stop_bits) * BIT_CYCLES;  // start + 8 data + stop bits
    write_reg(bus_a, CFG, cfg);
    write_reg(bus_a, DATA, first);
    wait_tx_start(4, waited);
    first_start = cycle;
    fork
      expect_tx(first, 1);
      begin
        wait_status(bus_a, 'h10);
        write_reg(bus_a, DATA, second);
      end
    join
    wait_tx_start(frame_cycles, waited);
    // A frame that starts from IDLE has a start bit one PCLK longer.
    check(cycle - first_start == frame_cycles + 1,
          $sformatf("Back-to-back frame started %0d cycles after the first, expected %0d",
                    cycle - first_start, frame_cycles + 1));
    expect_tx(second, 1);
    repeat (stop_bits * BIT_CYCLES) @(negedge clk);
    check(a_tx == 1, "TX did not return to idle after the back-to-back frames");
    write_reg(bus_a, STATUS, 'h01);
  endtask

  task automatic test_back_to_back();
    write_reg(bus_a, STATUS, 'h01);
    // CTSE=0 must ignore an inactive CTS.
    cts_n = 1;
    back_to_back('h118, 'h96, 'h69, 1);
    // CTSE=1 with CTS active must not add a gap, with one or two stop bits.
    cts_n = 0;
    back_to_back('h918, 'hC3, 'h3C, 1);
    back_to_back('h998, 'hA7, 'h7A, 2);
  endtask

  task automatic test_rts();
    write_reg(bus_a, CFG, 'h218);
    @(negedge clk);
    check(a_rts_n == 1, "RTS was asserted with RTSE=0 and RX enabled");
    write_reg(bus_a, CFG, 'h618);
    @(negedge clk);
    check(a_rts_n == 0, "RTS did not allow reception into an empty buffer");
    send_rx('h35);
    check(a_rts_n == 1, "RTS did not pause the peer with an unread byte");
    write_reg(bus_a, STATUS, 'h08);
    expect_reg(bus_a, STATUS, 0, 'h08);
    check(a_rts_n == 1, "Clearing rx_done released RTS before the byte was read");

    fork
      send_rx('hC6);
      begin
        // Align the APB access with the new byte's register capture edge.
        wait (dut_a.u_core.u_rx.u_fsm.next_state == dut_a.u_core.u_rx.u_fsm.ST_DONE);
        @(posedge clk);
        expect_reg(bus_a, DATA, 'h35);
      end
      begin
        @(posedge clk iff (bus_a.PSEL && bus_a.PENABLE && !bus_a.PWRITE));
        check(dut_a.rx_valid_hw, "DATA read did not coincide with RX capture");
      end
    join
    check(a_rts_n == 1, "Simultaneous read and RX capture released RTS");
    expect_reg(bus_a, DATA, 'hC6);
    @(negedge clk);
    check(a_rts_n == 0, "Reading the last byte did not release RTS");

    send_rx('h59);
    send_rx('hA9);
    expect_reg(bus_a, STATUS, 'h28, 'h28);
    expect_reg(bus_a, DATA, 'hA9);
    @(negedge clk);
    check(a_rts_n == 0, "Reading after overrun did not release RTS");
    write_reg(bus_a, CFG, 'h418);
    @(negedge clk);
    check(a_rts_n == 1, "RTS signalled ready with RX disabled");
  endtask

  task automatic test_link(input bit two_stop_bits);
    logic [31:0] format_bits;
    format_bits = two_stop_bits ? 'h98 : 'h18;
    write_reg(bus_a, CFG, format_bits | 'hD00);
    write_reg(bus_b, CFG, format_bits | 'hE00);
    write_reg(bus_a, DATA, 'h3C);
    wait_status(bus_a, 'h10);
    write_reg(bus_a, DATA, 'hD2);
    wait_status(bus_b, 'h08);
    check(b_rts_n == 1, "Peer did not assert backpressure after receiving the first byte");
    repeat (192) @(negedge clk);
    expect_reg(bus_b, STATUS, 'h08, 'h28);
    expect_reg(bus_b, DATA, 'h3C);
    wait_status(bus_b, 'h08);
    expect_reg(bus_b, DATA, 'hD2);
    wait_status(bus_a, 'h10);
  endtask

  // CTS is already low when reset ends and the first APB access sets CTSE.
  // The synchronizer's reset value must not be recorded as a CTS edge.
  task automatic test_reset_masking();
    linked = 0;
    cts_n = 0;
    write_reg(bus_a, CFG, 'h618);
    a_rst_n = 0;
    repeat (2) @(negedge clk);
    check(a_rts_n == 1, "RTS was asserted during reset");
    a_rst_n = 1;
    bus_a.PADDR = CFG;
    bus_a.PWRITE = 1;
    bus_a.PWDATA = 'h818;
    bus_a.PSEL = 1;
    @(negedge clk);
    bus_a.PENABLE = 1;
    @(negedge clk);
    idle_bus(bus_a);
    repeat (4) @(negedge clk);
    expect_reg(bus_a, CFG, 'h818);
    expect_reg(bus_a, STATUS, 'h10);
  endtask

  initial begin
    idle_bus(bus_a);
    idle_bus(bus_b);
    wait (start);
    wait (rst_n);
    test_cts_interrupt();
    test_tx();
    test_back_to_back();
    test_rts();
    write_reg(bus_a, BAUD, 1);
    write_reg(bus_b, BAUD, 1);
    linked = 1;
    test_link(0);
    test_link(1);
    test_reset_masking();
    uvm_report_info("FLOW_CONTROL", "RTS/CTS flow control and interrupt checks passed");
    done = 1;
  end

  initial begin
    wait (start);
    #1ms;
    check(done, "Flow-control checks timed out");
  end
endmodule

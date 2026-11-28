`timescale 1ns/1ps
// Simulation-only clock primitives for the real Cmod top. These reproduce
// the configured frequency and delay LOCKED until input edges arrive. Timing
// sign-off and MMCM electrical behavior still require Vivado and the board.
module MMCME2_BASE #(
    parameter real CLKIN1_PERIOD = 0,
    parameter integer DIVCLK_DIVIDE = 1,
    parameter real CLKFBOUT_MULT_F = 1,
    parameter real CLKOUT0_DIVIDE_F = 1
)(
    input wire CLKIN1, RST, PWRDWN, CLKFBIN,
    output wire CLKFBOUT, output reg CLKOUT0 = 0, LOCKED = 0
);
    localparam real OUTPUT_PERIOD = CLKIN1_PERIOD * DIVCLK_DIVIDE *
                                    CLKOUT0_DIVIDE_F / CLKFBOUT_MULT_F;
    assign CLKFBOUT = CLKOUT0;
    initial begin
        @(posedge CLKIN1);
        forever #(OUTPUT_PERIOD / 2) CLKOUT0 = !CLKOUT0;
    end
    initial begin
        repeat (8) @(posedge CLKIN1);
        LOCKED = !(RST || PWRDWN);
    end
endmodule

module BUFG(input wire I, output wire O);
    assign O = I;
endmodule

// Static configuration-register model. Keep the value asymmetric to detect
// byte swaps on the real UART link.
module USR_ACCESSE2(output wire [31:0] DATA, output wire CFGCLK, DATAVALID);
    assign DATA = 32'h27b4980d;
    assign CFGCLK = 1'b0;
    assign DATAVALID = 1'b0;
endmodule

module tb_cmod_end_to_end;
    localparam real UART_BIT_NS = 1e9 / 115200;
    localparam logic [28:0] PEER_ID = 29'h18da0012;
    reg clk12 = 0, peer_clk = 0, button = 0, peer_reset = 1, host_txd = 1;
    always #41.6665 clk12 = !clk12;
    always #10.417 peer_clk = !peer_clk;
    wire board_txd, host_rxd, peer_txd;
    wire [3:0] led;
    wire bus_level = board_txd && peer_txd;
    wire #42 board_rxd = bus_level;
    wire #66 peer_rxd = bus_level;

    cmod_s7_canfd board(
        .clk12, .reset_button(button), .can_rx(board_rxd), .can_tx(board_txd),
        .uart_rx(host_txd), .uart_tx(host_rxd), .led
    );

    reg peer_submit = 0;
    reg [511:0] peer_payload = 0;
    wire peer_done, peer_ready, peer_valid, peer_error;
    wire [28:0] peer_received_id;
    wire [3:0] peer_received_dlc;
    wire [511:0] peer_received_data;
    wire peer_ide, peer_fdf, peer_brs, peer_remote, peer_esi;
    integer received = 0, completed = 0;
    canfd_core peer(
        .clk(peer_clk), .rst(peer_reset), .can_rx(peer_rxd), .can_tx(peer_txd),
        .tx_valid(peer_submit), .tx_ready(peer_ready), .tx_done(peer_done),
        .tx_id(PEER_ID), .tx_ide(1'b1), .tx_fdf(1'b1), .tx_brs(1'b1),
        .tx_rtr(1'b0), .tx_dlc(4'd11), .tx_data(peer_payload),
        .rx_valid(peer_valid), .rx_ready(1'b1), .rx_id(peer_received_id),
        .rx_ide(peer_ide), .rx_fdf(peer_fdf), .rx_brs(peer_brs), .rx_esi(peer_esi),
        .rx_rtr(peer_remote), .rx_dlc(peer_received_dlc), .rx_data(peer_received_data),
        .error_event(peer_error), .bus_off(), .error_passive(), .rx_overrun(),
        .tx_error_count(), .rx_error_count()
    );

    reg [7:0] request [0:73], reply [0:73];
    function automatic [7:0] crc8(input logic [7:0] old, value);
        logic [7:0] c;
        integer bit_index;
        begin
            c = old;
            for (bit_index = 7; bit_index >= 0; bit_index = bit_index - 1)
                c = (c << 1) ^ ((c[7] ^ value[bit_index]) ? 8'h07 : 8'h00);
            crc8 = c;
        end
    endfunction

    always @(posedge peer_clk) begin
        if (!peer_reset && peer_error) $fatal(1,"Peer saw unexpected CAN error");
        if (peer_done) completed = completed + 1;
        if (peer_valid) begin
            if ({peer_ide,peer_fdf,peer_brs,peer_remote,peer_esi} !== 5'b01100 ||
                peer_received_id !== 29'h321 || peer_received_dlc !== 9)
                $fatal(1,"Peer frame header differed from UART SEND");
            for (int i = 0; i < 12; i = i + 1)
                if (peer_received_data[8*i+:8] !== request[9+i])
                    $fatal(1,"Peer payload mismatch, byte %0d",i);
            received = received + 1;
        end
    end

    task send_uart;
        integer byte_index, bit_index;
        begin
            for (byte_index = 0; byte_index < 74; byte_index = byte_index + 1) begin
                host_txd = 0;
                #UART_BIT_NS;
                for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                    host_txd = request[byte_index][bit_index];
                    #UART_BIT_NS;
                end
                host_txd = 1;
                #UART_BIT_NS;
            end
        end
    endtask

    task read_uart;
        integer byte_index, bit_index;
        logic [7:0] crc;
        begin
            crc = 0;
            for (byte_index = 0; byte_index < 74; byte_index = byte_index + 1) begin
                @(negedge host_rxd);
                #(UART_BIT_NS/2);
                if (host_rxd !== 0) $fatal(1,"Host saw invalid UART start");
                for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                    #UART_BIT_NS;
                    reply[byte_index][bit_index] = host_rxd;
                end
                #UART_BIT_NS;
                if (host_rxd !== 1) $fatal(1,"Host saw invalid UART stop");
                if (byte_index > 0 && byte_index < 73)
                    crc = crc8(crc, reply[byte_index]);
            end
            if (reply[0] !== 8'h5a || reply[1] !== 0 || reply[73] !== crc)
                $fatal(1,"Bad UART reply header/result/CRC");
        end
    endtask

    task exchange;
        integer i;
        begin
            request[0] = 8'ha5;
            request[73] = 0;
            for (i = 1; i < 73; i = i + 1) request[73] = crc8(request[73],request[i]);
            fork send_uart(); read_uart(); join
        end
    endtask

    task post_peer;
        begin
            @(negedge peer_clk);
            if (!peer_ready) $fatal(1,"Peer TX unavailable");
            peer_submit = 1;
            @(negedge peer_clk);
            peer_submit = 0;
        end
    endtask

    initial begin
        #1;
        if (board_txd !== 1) $fatal(1,"TXD was not recessive before clock lock");
        repeat (12) @(negedge clk12);
        peer_reset = 0;
        repeat (20) @(negedge clk12);
        if (led !== 0 || host_rxd !== 1 || board_txd !== 1)
            $fatal(1,"Unexpected startup pins");
        for (int i = 0; i < 74; i = i + 1) request[i] = 0;
        exchange(); // STATUS
        if ({reply[12],reply[13],reply[14],reply[15]} !== 32'h0d98b427)
            $fatal(1,"UART STATUS did not report the simulated FPGA image ID");

        request[1] = 1;
        request[3] = 6;
        request[4] = 9;
        request[7] = 8'h03;
        request[8] = 8'h21;
        for (int i = 0; i < 12; i = i + 1) request[9+i] = i*17;
        exchange();
        if (received != 1 || led !== 4'b0001)
            $fatal(1,"SEND did not reach peer or update TX LED");

        for (int i = 0; i < 20; i = i + 1) peer_payload[8*i+:8] = 8'hff-i*7;
        post_peer();
        wait (completed == 1);
        wait (led[1]);
        for (int i = 0; i < 74; i = i + 1) request[i] = 0;
        request[1] = 2;
        exchange();
        if (reply[2][6:0] !== 7'b1110000 || reply[3] !== 7 || reply[4] !== 11 ||
            {reply[5],reply[6],reply[7],reply[8]} !== {3'b0,PEER_ID})
            $fatal(1,"RECEIVE reply descriptor/status differs from external frame");
        for (int i = 0; i < 20; i = i + 1)
            if (reply[9+i] !== peer_payload[8*i+:8]) $fatal(1,"RECEIVE byte %0d",i);
        if (led !== 4'b0011) $fatal(1,"Unexpected LED state after reverse frame");

        // The only dominant driven by the receiving board on this clean
        // third frame is ACK. Assert BTN0 during that bit to test the pin
        // override asynchronously. Hold the peer reset to isolate startup.
        post_peer();
        @(negedge board_txd);
        #1;
        button = 1;
        peer_reset = 1;
        #1;
        if (board_txd !== 1) $fatal(1,"Button failed to immediately release TXD");
        repeat (3) @(negedge clk12);
        if (led !== 0 || host_rxd !== 1) $fatal(1,"Button did not clear bridge state");
        button = 0;
        repeat (300) @(negedge clk12);
        if (board_txd !== 1 || led !== 0) $fatal(1,"Unexpected transmit after reset");
        $display("PASS actual Cmod top, 115200-baud UART and two-node CAN FD in both directions; LEDs and reset TXD release");
        $finish;
    end
    initial #50000000 $fatal(1,"Board end-to-end timeout received=%d completed=%d LEDs=%b",received,completed,led);
endmodule

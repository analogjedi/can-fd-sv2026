// Single-node bench at 16 clocks/nominal bit. All disturbances are applied
// through the external PHY RXD input. Counters and events are observed via
// the host ports, without changing or forcing internal state.
module tb_confinement #(parameter bit FD = 1'b0);
    localparam integer BIT_CLOCKS = 16;
    logic clk = 0, rst = 1, peer = 1, tx_valid = 0;
    always #5 clk = ~clk;
    wire can_tx;
    wire can_rx = can_tx && peer;
    wire tx_ready, tx_done, error_event, bus_off, error_passive, rx_valid;
    wire [8:0] tx_error_count;
    wire [7:0] rx_error_count;
    integer completed = 0, errors = 0, delivered = 0;

    canfd_core #(.NOM_PRE(12),.NOM_POST(4),.NOM_SJW(1),
                 .DATA_PRE(6),.DATA_POST(2),.DATA_SJW(1)) dut (
        .clk, .rst, .can_rx, .can_tx, .tx_valid, .tx_ready, .tx_done,
        .tx_id(29'h123), .tx_ide(1'b0), .tx_fdf(FD), .tx_brs(1'b0),
        .tx_rtr(1'b0), .tx_dlc(4'h1), .tx_data(512'h80),
        .rx_ready(1'b1), .rx_valid, .rx_id(), .rx_ide(), .rx_fdf(), .rx_brs(),
        .rx_rtr(), .rx_esi(), .rx_dlc(), .rx_data(), .rx_overrun(),
        .error_passive, .bus_off, .tx_error_count, .rx_error_count, .error_event
    );
    always @(posedge clk) begin
        if (tx_done) completed = completed + 1;
        if (error_event) errors = errors + 1;
        if (rx_valid) delivered = delivered + 1;
        if (bus_off && can_tx !== 1'b1) $fatal(1,"Bus-off node drove dominant");
    end

    task submit;
        begin
            @(negedge clk);
            if (!tx_ready) $fatal(1,"Host TX mailbox busy");
            tx_valid = 1;
            @(negedge clk);
            tx_valid = 0;
        end
    endtask

    // After each fault early transitions can be the active error flag. Require
    // 11 consecutive recessive bits before accepting a falling edge as SOF.
    task await_retry;
        integer quiet_clocks;
        begin
            quiet_clocks = 0;
            while (quiet_clocks < BIT_CLOCKS*11) begin
                @(negedge clk);
                if (can_rx) quiet_clocks = quiet_clocks + 1;
                else quiet_clocks = 0;
            end
            @(negedge can_tx);
        end
    endtask

    task acknowledge_frame;
        begin
            // Wire offsets for ID 0x123, DLC=1, byte 0x80. On FD the ESI
            // change at error-passive also changes the number of stuff bits.
            repeat ((FD ? (error_passive ? 59 : 60) : 45)*BIT_CLOCKS) @(negedge clk);
            peer = 0;
            repeat (BIT_CLOCKS) @(negedge clk);
            peer = 1;
        end
    endtask

    // These precomputed bit strings use the same calculation as test_rx.py.
    // A separate physical sender supplies the frame and also drives ACK, so
    // this bench can distinguish the DUT's ACK from the level on the bus.
    task receive_external(input logic bad_crc);
        reg [79:0] wire_bits;
        integer length, first_error_flag, i;
        logic expected_tx;
        begin
            length = FD ? 69 : 54;
            if (FD)
                wire_bits = bad_crc ? 69'h246416096964996ff : 69'h246416096964992ff;
            else
                wire_bits = bad_crc ? 54'h48c160909d6ff : 54'h48c160909d2ff;
            first_error_flag = length - (FD ? 6 : 7);
            for (i = 0; i < length; i = i + 1) begin
                peer = wire_bits[length-1-i];
                repeat (BIT_CLOCKS/2) @(negedge clk);
                if (bad_crc)
                    expected_tx = !(i >= first_error_flag && i < first_error_flag + 6);
                else
                    expected_tx = i != length-9;
                if (can_tx !== expected_tx)
                    $fatal(1,"Wire bit %0d FD=%b bad_crc=%b expected TXD=%b",
                           i,FD,bad_crc,expected_tx);
                repeat (BIT_CLOCKS/2) @(negedge clk);
            end
            peer = 1;
            repeat (20*BIT_CLOCKS) @(negedge clk);
        end
    endtask

    integer attempt, expected, recovery_clocks;
    initial begin
        repeat (4) @(negedge clk);
        rst = 0;
        repeat (12*BIT_CLOCKS) @(negedge clk);
        submit();
        for (attempt = 1; attempt <= 22; attempt = attempt + 1) begin
            @(posedge error_event);
            #1;
            expected = attempt <= 16 ? attempt*8 : 128;
            if (tx_error_count !== expected || error_passive !== (attempt >= 16)
                || rx_error_count !== 0 || bus_off || completed != 0)
                $fatal(1,"No ACK attempt %0d: TEC=%0d REC=%0d passive=%b",
                       attempt,tx_error_count,rx_error_count,error_passive);
        end
        $display("PASS 16 active no-ACK faults and 6 passive no-ACK retries at TEC=128");

        // A successful retransmission of the queued message decrements TEC
        // and returns the node to error-active at 127.
        await_retry();
        acknowledge_frame();
        @(posedge tx_done);
        #1;
        if (tx_error_count !== 127 || error_passive || rx_valid)
            $fatal(1,"Valid retry failed to leave error-passive state");

        // Inject a dominant level at the recessive first data bit (wire bit
        // 20) on each attempt. Being outside arbitration, this is a TX fault
        // in both active and passive modes. Start from the real TEC of 127.
        submit();
        for (attempt = 1; attempt <= 17; attempt = attempt + 1) begin
            if (attempt == 1) @(negedge can_tx);
            else await_retry();
            repeat ((FD ? (error_passive ? 22 : 23) : 20)*BIT_CLOCKS) @(negedge clk);
            if (!can_tx) $fatal(1,"Fault injection missed recessive data bit");
            peer = 0;
            @(posedge error_event);
            #1;
            expected = attempt < 17 ? 127 + attempt*8 : 256;
            if (tx_error_count !== expected || !error_passive || rx_error_count !== 0)
                $fatal(1,"TX bit fault %0d: TEC=%0d, expected %0d",
                       attempt,tx_error_count,expected);
            repeat (2) @(negedge clk);
            peer = 1;
        end
        if (!bus_off || tx_ready) $fatal(1,"TEC threshold failed to enter bus off");

        // Sub-eleven-bit fragments must not count toward the required 128
        // sequences. End with a dominant bit to establish the time origin.
        repeat (4) begin
            peer = 0;
            repeat (2*BIT_CLOCKS) @(negedge clk);
            peer = 1;
            repeat (9*BIT_CLOCKS) @(negedge clk);
        end
        peer = 0;
        repeat (2*BIT_CLOCKS) @(negedge clk);
        peer = 1;
        recovery_clocks = 0;
        while (bus_off) begin
            @(negedge clk);
            recovery_clocks = recovery_clocks + 1;
        end
        if (recovery_clocks < (128*11-1)*BIT_CLOCKS ||
            recovery_clocks > 128*11*BIT_CLOCKS+4)
            $fatal(1,"Recovery completed after %0d clocks",recovery_clocks);
        if (tx_error_count != 0 || rx_error_count != 0 || error_passive || !tx_ready)
            $fatal(1,"Recovery failed to restore idle active state");
        repeat (12*BIT_CLOCKS) @(negedge clk);
        if (!can_tx || completed != 1) $fatal(1,"Unexpected replay on recovery");
        submit();
        @(negedge can_tx);
        acknowledge_frame();
        @(posedge tx_done);
        if (errors != 39) $fatal(1,"Unexpected error events %0d",errors);
        $display("PASS successful retry, passive bit faults to bus off, 128x11 recovery and new TX");
        repeat (16*BIT_CLOCKS) @(negedge clk);
        receive_external(1);
        if (errors != 40 || rx_error_count != 1 || delivered != 0)
            $fatal(1,"Bad CRC was not rejected properly");
        receive_external(0);
        if (errors != 40 || rx_error_count != 0 || delivered != 1)
            $fatal(1,"Valid frame after CRC error did not recover");
        $display("PASS FD=%b external bad CRC suppresses ACK, exact active flag and valid recovery",FD);
        $finish;
    end
    initial begin
        repeat (200000) @(posedge clk);
        $fatal(1,"Confinement timeout TEC=%0d REC=%0d errors=%0d",tx_error_count,rx_error_count,errors);
    end
endmodule

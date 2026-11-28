`timescale 1ns/1ps
// One full node on a wired-AND bus. Absolute peer bit times are anchored to
// the peer's SOF (RX cases) or the first dominant TXD edge (TX cases).
// Golden wire data from test/wire_vectors.txt, fixture records 1 and 66.
// The pinned Molinaro generator is identified in test/tb_wire_vectors.sv.
// Index 8 is ACK, index 7 its delimiter, and index 0 is EOF bit 7.
module tb_overload;
    localparam integer BIT_NS = 960;
    localparam logic [49:0] CLASSICAL_FRAME = 50'b00000100000100000100000100000100000100001111111111;
    localparam logic [68:0] FD_FRAME = 69'b001111010011001000001010000010001011011101000110110010110111111111111;
    bit clk, rst, request, peer_bit, fd;
    wire [68:0] fixture_bits = fd ? FD_FRAME : {19'b0,CLASSICAL_FRAME};
    wire [28:0] fixture_id = fd ? 29'h3d3 : 29'h0;
    wire [3:0] fixture_dlc = fd ? 4'd1 : 4'd0;
    wire rx_fd;
    wire tx_pin, rx_valid, done, error_event, ready, overrun;
    wire [28:0] rx_id;
    wire [3:0] rx_dlc;
    wire [8:0] tec;
    wire [7:0] rec;
    always #5 clk = !clk;
    canfd_core dut (.clk,.rst,.can_tx(tx_pin),.can_rx(tx_pin && peer_bit),
        .tx_valid(request),.tx_ready(ready),.tx_id(fixture_id),.tx_ide(1'b0),
        .tx_fdf(fd),.tx_brs(1'b0),.tx_rtr(1'b0),.tx_dlc(fixture_dlc),.tx_data(512'd0),
        .rx_ready(1'b1),.rx_valid,.rx_id,.rx_fdf(rx_fd),.rx_dlc,.rx_overrun(overrun),
        .tx_done(done),.error_event,.rx_error_count(rec),.tx_error_count(tec));

    integer deliveries, completions, errors;
    time last_drive, last_release;
    always @(negedge tx_pin) last_drive = $time;
    always @(posedge tx_pin) last_release = $time;
    always @(posedge clk) begin
        if (rst) begin
            deliveries = 0;
            completions = 0;
            errors = 0;
        end else begin
            if (rx_valid) begin
                deliveries++;
                if (rx_fd !== fd || rx_id !== fixture_id || rx_dlc !== fixture_dlc)
                    $fatal(1,"wrong frame delivered");
            end
            if (done) completions++;
            if (error_event) errors++;
            if (overrun) $fatal(1,"unexpected mailbox overrun");
        end
    end

    task automatic restart;
        @(negedge clk);
        rst=1; peer_bit=1; request=0;
        repeat(4) @(negedge clk);
        rst=0;
        #(13*BIT_NS);
    endtask

    // Look directly at TXD; a dominant bit from the peer cannot masquerade as
    // the DUT's flag. Check again after the nominal sample point to catch a
    // flag that starts on the triggering bit instead of the next boundary.
    task automatic slot(input bit peer, expected_tx);
        peer_bit=peer;
        #(BIT_NS/4);
        if (tx_pin !== expected_tx) $fatal(1,"early TXD=%b expected %b",tx_pin,expected_tx);
        #(5*BIT_NS/8);
        if (tx_pin !== expected_tx) $fatal(1,"late TXD=%b expected %b",tx_pin,expected_tx);
        #(BIT_NS/8);
    endtask

    task automatic rx_prefix(input integer last_bit);
        for (int i=(fd ? 68 : 49); i>=last_bit; i--)
            slot(fixture_bits[i], i!=8);
    endtask

    task automatic queue_tx;
        @(negedge clk);
        if (!ready) $fatal(1,"TX mailbox busy");
        request=1;
        @(negedge clk);
        request=0;
        @(negedge tx_pin);
    endtask

    task automatic tx_prefix(input integer last_bit);
        for (int i=(fd ? 68 : 49); i>=last_bit; i--)
            slot(i!=8, fixture_bits[i]);
    endtask

    // Initiating station drives six dominant bits, followed by recessive
    // delimiter bits. The external peer releases immediately after its trigger.
    task automatic flag_and_delimiter(input bit dominate_eighth);
        time start_time;
        start_time=$time;
        repeat(6) slot(1,0);
        repeat(7) slot(1,1);
        if (last_drive > start_time+100 || last_drive+100 < start_time ||
            last_release-last_drive != 6*BIT_NS)
            $fatal(1,"flag start or width, trigger end=%0t drive=%0t release=%0t",
                   start_time,last_drive,last_release);
        slot(!dominate_eighth,1);
    endtask

    task automatic check_result(input integer rxc, txc, errc, rerr, terr);
        if (deliveries!=rxc || completions!=txc || errors!=errc || rec!==rerr || tec!==terr)
            $fatal(1,"RX/TX/error=%0d/%0d/%0d REC=%0d TEC=%0d (expected %0d/%0d/%0d %0d/%0d)",
                   deliveries,completions,errors,rec,tec,rxc,txc,errc,rerr,terr);
    endtask

    task automatic completed_frame(input bit transmit, input integer intermission_bit);
        restart();
        if (transmit) begin
            queue_tx();
            tx_prefix(0);
        end else rx_prefix(0);
        repeat(intermission_bit-1) slot(1,1);
        slot(0,1);                   // intermission 1 or 2
        flag_and_delimiter(1);       // overload delimiter 8 causes a second flag
        flag_and_delimiter(0);
        repeat(3) slot(1,1);
        check_result(!transmit,transmit,0,0,0);
    endtask

    task automatic check_tails(input bit use_fd);
        fd=use_fd;
        // Receiver accepts a frame with dominant EOF7 and requests overload.
        restart();
        rx_prefix(1);
        slot(0,1);
        flag_and_delimiter(0);
        repeat(3) slot(1,1);
        check_result(1,0,0,0,0);

        for (int n=1; n<=2; n++) begin
            completed_frame(0,n);
            completed_frame(1,n);
        end

        // A Classical ACK occupies one slot. ISO FD can accept another
        // dominant ACK bit, so drive that overlap before corrupting the
        // actual delimiter. Delimiter bit 8 of the error flag then starts
        // overload without charging another REC.
        restart();
        rx_prefix(8);
        if (fd) slot(0,1);
        slot(0,1);
        flag_and_delimiter(1);
        flag_and_delimiter(0);
        repeat(3) slot(1,1);
        check_result(0,0,1,1,0);

        // For the transmitter, dominant EOF7 is a transmission error. Keep
        // the pending descriptor through the following overload and retry it.
        restart();
        queue_tx();
        tx_prefix(1);
        slot(0,1);
        flag_and_delimiter(1);
        flag_and_delimiter(0);
        check_result(0,0,1,0,8);
        @(negedge tx_pin);
        if ($time + 100 < last_release + 11*BIT_NS || $time > last_release + 11*BIT_NS + 100)
            $fatal(1,"retry missed first legal bit following overload delimiter/intermission");
        tx_prefix(0);
        repeat(3) slot(1,1);
        check_result(0,1,1,0,7);
    endtask

    initial begin
        check_tails(0);
        check_tails(1);
        $display("PASS: Classical and ISO FD overload at EOF7, intermission 1/2, delimiter 8, chained flags and retry");
        $finish;
    end
    initial #3000000 $fatal(1,"overload test timeout");
endmodule

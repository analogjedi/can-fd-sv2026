`timescale 1ns/1ps
// The peer drives only ACK. It schedules its edges from the SOF on the TXD pin
// and the independently generated frame lengths in wire_vectors.txt (records
// 2, 65, 66), without using a DUT tick, field marker, or second copy of the IP.
module tb_ack_window;
    localparam integer CLOCK_NS=10, NOMINAL=96, DATA=24;
    bit clk, rst, request, peer_dominant;
    logic [28:0] id;
    logic fd, brs;
    logic [3:0] dlc;
    wire tx_pin, ready, done, error_event;
    wire [8:0] tec;
    wire bus_level = tx_pin && !peer_dominant;
    always #(CLOCK_NS/2) clk = !clk;
    canfd_core dut(.clk,.rst,.can_tx(tx_pin),.can_rx(bus_level),
        .tx_valid(request),.tx_ready(ready),.tx_id(id),.tx_fdf(fd),.tx_brs(brs),
        .tx_ide(1'b0),.tx_rtr(1'b0),.tx_dlc(dlc),.tx_data(512'b0),
        .rx_ready(1'b1),.tx_done(done),.error_event,.tx_error_count(tec));

    time completion, failure;
    bit check_recessive_tail;
    always @(negedge tx_pin)
        if (check_recessive_tail) $fatal(1,"unexpected dominant TX bit in ACK/EOF");
    always @(posedge done) completion = $time;
    always @(posedge error_event) failure = $time;

    task automatic check_window(input bit use_fd, use_brs,
                                input integer late_bits, dominant_bits,
                                input bit expect_success);
        integer ack_offset, eof_sample, error_sample;
        time ack_time, flag_start;
        begin
            @(negedge clk);
            rst=1; request=0; peer_dominant=0;
            repeat(4) @(negedge clk);
            completion=0; failure=0;
            rst=0; fd=use_fd; brs=use_brs;
            if (brs) begin
                id=0; dlc=0;
                // 18 nominal bits, mixed BRS (72+6), 32 full data bits,
                // mixed CRC delimiter (18+24), then the first ACK slot.
                ack_offset=18*NOMINAL + 78 + 32*DATA + 42;
            end else if (fd) begin
                id='h3d3; dlc=1; ack_offset=60*NOMINAL;
            end else begin
                id='h357; dlc=1; ack_offset=45*NOMINAL;
            end
            #1;
            if (!ready) $fatal(1,"host mailbox failed to reset");
            request=1;
            @(negedge clk); request=0;
            @(negedge tx_pin);
            #(ack_offset*CLOCK_NS);
            ack_time=$time;
            fork
                begin
                    #(late_bits*NOMINAL*CLOCK_NS);
                    peer_dominant=(dominant_bits != 0);
                    #(dominant_bits*NOMINAL*CLOCK_NS);
                    peer_dominant=0;
                end
                begin
                    if (expect_success) begin
                        // ACK bits on the wired bus must all come from the peer.
                        if (!tx_pin) $fatal(1,"TX drove its own ACK");
                        check_recessive_tail=1;
                        wait(done || error_event);
                        check_recessive_tail=0;
                        eof_sample=(late_bits+dominant_bits+7)*NOMINAL + 72;
                        // Account for the registered TXD plus synchronizer/resync.
                        if (!done || failure!=0 || tec!=0 ||
                            $time < ack_time+(eof_sample-4)*CLOCK_NS ||
                            $time > ack_time+(eof_sample+8)*CLOCK_NS)
                            $fatal(1,"ACK %0d+%0d failed: FD=%b BRS=%b t=%t TEC=%0d",
                                   late_bits,dominant_bits,fd,brs,$time,tec);
                    end else begin
                        wait(error_event || done);
                        if (!error_event || completion!=0 || tec!=8)
                            $fatal(1,"invalid ACK sequence accepted, FD=%b BRS=%b",fd,brs);
                        // Missing/late ACK faults on the last eligible sample.
                        // Excessive dominant overlap faults in the delimiter.
                        error_sample = 72 + NOMINAL *
                            ((dominant_bits == 0 || late_bits > (fd ? 1 : 0))
                              ? (fd ? 1 : 0) : (fd ? 2 : 1));
                        if ($time < ack_time+(error_sample-4)*CLOCK_NS ||
                            $time > ack_time+(error_sample+8)*CLOCK_NS)
                            $fatal(1,"invalid ACK fault on wrong bit, FD=%b BRS=%b",fd,brs);
                        @(negedge tx_pin);
                        flag_start=$time;
                        @(posedge tx_pin);
                        if ($time-flag_start != 6*NOMINAL*CLOCK_NS)
                            $fatal(1,"invalid ACK did not generate a six-bit active error flag");
                    end
                end
            join
        end
    endtask

    initial begin
        check_window(1,0,0,1,1);
        check_window(1,1,0,1,1);
        check_window(1,1,1,1,1);
        check_window(1,1,0,2,1);
        check_window(1,1,1,2,1);
        check_window(1,1,0,0,0);  // missing ACK
        check_window(1,1,2,1,0);  // too late for either legal slot
        check_window(1,1,0,3,0);  // ACK exceeds overlap tolerance
        check_window(0,0,0,1,1);
        check_window(0,0,1,1,0);
        check_window(0,0,0,2,0);
        $display("PASS: pin-timed ACK, late/overlapping FD ACKs, Classical limits and active error flags");
        $finish;
    end
    initial #2000000 $fatal(1,"ACK window test timeout");
endmodule

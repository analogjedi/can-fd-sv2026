`timescale 1ns/1ps
// Transmitter-only receive fault. The peer sees an undamaged FD+BRS frame
// and ACKs it. The SSP comparison ends at the CRC-delimiter primary sample
// (Bosch M_CAN manual v3.3.1, section 3.1.4.1).
module tb_tdc_cutoff;
    localparam integer CLOCK_NS=10, NOMINAL=96, DATA=24;
    // Wire vector 65 (base ID 0, DLC 0, ESI 0) starts with 18 nominal bits,
    // the mixed BRS bit, and 32 data-rate bits before the mixed CRC delimiter.
    localparam integer LAST_CRC_START = 18*NOMINAL + (72+6) + 31*DATA;
    localparam integer DELIMITER_SAMPLE = LAST_CRC_START + DATA + 18;
    localparam integer ACK_START = DELIMITER_SAMPLE + 24;

    bit clk, rst, request, peer_ack, corrupt_rx;
    integer echo_clocks = 0;
    always #(CLOCK_NS/2) clk = !clk;
    wire tx_pin, done, error_event;
    wire [8:0] tec;
    wire bus_level = tx_pin && !peer_ack;
    logic echo = 1;
    always @(bus_level) echo <= #(echo_clocks*CLOCK_NS) bus_level;

    canfd_core dut(.clk,.rst,.can_tx(tx_pin),.can_rx(echo ^ corrupt_rx),
        .tx_valid(request),.tx_id(29'b0),.tx_ide(1'b0),.tx_fdf(1'b1),
        .tx_brs(1'b1),.tx_rtr(1'b0),.tx_dlc(4'b0),.tx_data(512'b0),
        .tx_done(done),.error_event,.tx_error_count(tec),.rx_ready(1'b1));

    task automatic check_cutoff(input integer loop_clocks, input bit inject, expect_fault);
        time sof_time, expected_sample, expected_flag, observed_event, flag_start;
        begin
            @(negedge clk);
            rst=1; request=0; peer_ack=0; corrupt_rx=0;
            echo_clocks=loop_clocks;
            repeat (100) @(negedge clk); // flush delayed pin transitions
            rst=0; request=1;
            @(negedge clk); request=0;
            @(negedge tx_pin);
            sof_time=$time;
            expected_sample=sof_time + DELIMITER_SAMPLE*CLOCK_NS;
            expected_flag=sof_time + ACK_START*CLOCK_NS;
            fork
                begin
                    // Flip exactly one returning wire bit at the receiver
                    // pin, after the programmed loop delay.
                    #((LAST_CRC_START+loop_clocks)*CLOCK_NS);
                    corrupt_rx=inject;
                    #(DATA*CLOCK_NS); corrupt_rx=0;
                end
                begin
                    #(ACK_START*CLOCK_NS); peer_ack=1;
                    #(NOMINAL*CLOCK_NS); peer_ack=0;
                end
                begin
                    wait (done || error_event);
                    observed_event=$time;
                    #1;
                    if (error_event !== expect_fault || done === expect_fault ||
                        tec !== (expect_fault ? 9'd8 : 9'd0))
                        $fatal(1,"Loop=%0d clocks, corrupt=%b: expected fault=%b; TX done=%b error=%b TEC=%0d",
                               loop_clocks,inject,expect_fault,done,error_event,tec);
                    if (expect_fault) begin
                        // SOF is timed at registered TXD; the primary sample
                        // that commits the error leads its pin reference by
                        // one system clock.
                        if (observed_event != expected_sample-CLOCK_NS)
                            $fatal(1,"Loop=%0d: wrong error sample %0t, expected %0t",
                                   loop_clocks,observed_event,expected_sample-CLOCK_NS);
                        @(negedge tx_pin);
                        flag_start=$time;
                        if (flag_start != expected_flag)
                            $fatal(1,"Loop=%0d: active flag started at %0t, expected %0t",
                                   loop_clocks,flag_start,expected_flag);
                        @(posedge tx_pin);
                        if ($time-flag_start != 6*NOMINAL*CLOCK_NS)
                            $fatal(1,"Loop=%0d: active flag duration %0t",loop_clocks,$time-flag_start);
                    end
                end
            join
        end
    endtask

    initial begin
        // Pin loop delay plus the TX register and two RX sync stages
        // yields the effective measured delays 7, 23, 24, 25 and 34.
        check_cutoff(4,0,0);
        check_cutoff(4,1,1);
        check_cutoff(20,1,1);  // SSP one clock before cutoff
        check_cutoff(21,1,1);  // SSP coincident with cutoff
        check_cutoff(22,1,0);  // SSP one clock beyond cutoff
        check_cutoff(31,1,0);
        $display("PASS: six FD+BRS last-CRC-bit SSP cutoff cases, nominal active flag and ACK");
        $finish;
    end
    initial #500000 $fatal(1,"TDC cutoff timeout at loop delay %0d",echo_clocks);
endmodule

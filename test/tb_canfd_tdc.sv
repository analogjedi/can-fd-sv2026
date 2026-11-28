// Independent clocked delay line represents the transceiver plus RX synchronizer.
// Six-clock data bits exercise propagation shorter and longer than one bit time.
module tb_canfd_tdc;
    logic clk = 0, rst = 1;
    always #5 clk = !clk;
    logic enable = 0, res_bit = 0, tx_bit = 1, fast = 0, sample = 0;
    logic corrupt = 0;
    integer delay_cycles = 0;
    logic [63:0] history = '1;
    logic previous_rx = 1;
    wire bus_bit = (delay_cycles == 0 ? tx_bit : history[delay_cycles-1]) ^ corrupt;
    wire rx_falling = previous_rx && !bus_bit;
    wire active, sample_error;
    always @(posedge clk) begin
        history <= {history[62:0],tx_bit};
        previous_rx <= bus_bit;
    end
    canfd_tdc #(.MAX_DELAY(31)) dut(.*);

    task automatic run_case(input integer delay_test, input bit inject_fault);
        integer cycle, expected_report;
        begin
            enable = 0;
            tx_bit = 1;
            fast = 0;
            sample = 0;
            res_bit = 0;
            corrupt = 0;
            delay_cycles = delay_test;
            repeat (40) @(negedge clk);
            enable = 1;
            @(negedge clk);
            res_bit = 1;
            tx_bit = 0;
            repeat (40) @(negedge clk);
            res_bit = 0;
            tx_bit = 1;
            repeat (40) @(negedge clk);
            fast = 1;
            // Invert the returning value only on the SSP of data bit 3.
            // Normal sample for bit 3 occurs at cycle 21; react at the next
            // regular sample including one exactly coincident with the SSP.
            expected_report = 21 + 6*((delay_test+5)/6);
            for (cycle = 0; cycle < 96; cycle = cycle + 1) begin
                tx_bit = (cycle / 6) & 1;
                sample = cycle % 6 == 3;
                corrupt = inject_fault && cycle == 21 + delay_test;
                #1;
                if (active !== (delay_test <= 31))
                    $fatal(1,"TDC calibration fallback at delay %0d", delay_test);
                if (sample_error !== (inject_fault && cycle == expected_report))
                    $fatal(1,"TDC delay=%0d cycle=%0d report=%b expected cycle=%0d",
                           delay_test,cycle,sample_error,expected_report);
                @(negedge clk);
            end
        end
    endtask

    initial begin
        repeat (2) @(negedge clk);
        rst = 0;
        run_case(0,1);
        run_case(2,0);
        run_case(3,1);
        run_case(6,1);
        run_case(8,1);
        run_case(31,1);
        run_case(35,0);
        $display("PASS: measured TX loop delay, multi-bit SSP, fault alignment and fallback");
        $finish;
    end
endmodule

// Compare absolute expected sample/boundary edges against the exported strobes.
// All offsets refer to a hard-synchronizing falling edge at clock zero.
module tb_canfd_timing;
    logic clk = 0, rst = 0, falling = 0, hard_sync = 0, resync_enable = 1;
    logic positive_resync_enable = 1, sampled_recessive = 1;
    logic fast_after_sample = 0, force_nominal = 0;
    wire sample, boundary, fast;
    always #5 clk = !clk;
    canfd_timing #(.NOM_PRE(8), .NOM_POST(4), .NOM_SJW(2),
                   .DATA_PRE(3), .DATA_POST(2), .DATA_SJW(1)) dut(.*);

    task automatic anchor;
        @(negedge clk);
        hard_sync = 1;
        @(negedge clk);
        hard_sync = 0;
        fast_after_sample = 0;
        force_nominal = 0;
    endtask

    task automatic placements(input integer edge1, edge2, first_end, second_sample, second_end);
        integer tick;
        begin
            anchor();
            for (tick=1; tick<=second_end; tick=tick+1) begin
                falling = (tick==edge1 || tick==edge2);
                #1;
                if (sample !== (tick==8 || tick==second_sample) ||
                    boundary !== (tick==first_end || tick==second_end))
                    $fatal(1,"edges %0d,%0d tick %0d: sample=%b boundary=%b",
                           edge1,edge2,tick,sample,boundary);
                @(negedge clk);
            end
            falling = 0;
        end
    endtask

    integer tick;
    initial begin
        placements(0,0,12,20,24);
        placements(9,14,10,18,22);   // early by 3, shorten by SJW; reject later duplicate
        placements(11,14,11,19,23);  // early by 1; recover immediately
        placements(12,14,12,20,24);  // exactly on boundary; consumes interval's edge
        placements(13,16,12,21,25);  // one clock late; reject second falling edge
        placements(15,0,12,22,26);   // late by 3, extend by SJW
        placements(20,0,12,22,26);   // positive correction postpones would-be sample
        positive_resync_enable = 0;
        placements(13,15,12,20,24);  // own transmitted dominant bit
        placements(9,0,10,18,22);    // negative corrections still eligible
        positive_resync_enable = 1;
        sampled_recessive = 0;
        placements(9,13,12,20,24);
        sampled_recessive = 1;

        anchor();
        for (tick=1; tick<=25; tick=tick+1) begin
            fast_after_sample = (tick==8);
            #1;
            if (sample !== (tick==8 || tick==13 || tick==25) ||
                boundary !== (tick==10 || tick==17))
                $fatal(1,"mixed-rate bit at clock %0d",tick);
            @(negedge clk);
        end
        anchor();
        for (tick=1; tick<=20; tick=tick+1) begin
            fast_after_sample = (tick==8);
            force_nominal = (tick==9);
            #1;
            if (sample !== (tick==8 || tick==20) || boundary !== (tick==12))
                $fatal(1,"nominal timing on registered fault at clock %0d",tick);
            @(negedge clk);
        end
        $display("PASS bit timing early/late/coincident edges, SJW, sample-to-sample lock, BRS and error return");
        $finish;
    end
endmodule

`timescale 1ns/1ps
// Two complete nodes, independent clocks, separate transceiver loop delays.
// Scoreboard observes host handshakes only. Arbitration test starts both nodes
// on the same clock to exercise simultaneous submission deterministically.
module test_bus #(
    parameter integer DELAY0_NS=42,
    parameter bit ENABLE_TDC=1
);
    reg clk0=0,clk1=0,rst=1;
    always #10 clk0=~clk0;
    always #10.01 clk1=~clk1;
    reg common_clock=1;
    wire [1:0] clocks={common_clock ? clk0 : clk1,clk0};
    wire [1:0] tx,done,ready,valid,err,off,passive,overrun;
    wire bus_level= &tx;
    // Transport delays preserve short data bits even across long loop delays.
    reg [1:0] sensed = 2'b11;
    always @(bus_level) begin
        sensed[0] <= #(DELAY0_NS) bus_level;
        sensed[1] <= #66 bus_level;
    end
    reg [1:0] submit=0,ide=0,fd=0,brs=0,rtr=0,take=0;
    reg [28:0] id[2]; reg [3:0] dlc[2]; reg [511:0] data[2];
    wire [28:0] out_id[2]; wire [3:0] out_dlc[2]; wire [511:0] out_data[2];
    wire [1:0] out_ide,out_fd,out_brs,out_rtr;
    integer sent[2]; integer dropped[2];
    for(genvar n=0;n<2;n=n+1) begin:nodes
        canfd_core #(.TDC_ENABLE(ENABLE_TDC)) dut(.clk(clocks[n]),.rst,.can_rx(sensed[n]),.can_tx(tx[n]),
            .tx_valid(submit[n]),.tx_ready(ready[n]),.tx_id(id[n]),.tx_ide(ide[n]),
            .tx_fdf(fd[n]),.tx_brs(brs[n]),.tx_rtr(rtr[n]),.tx_dlc(dlc[n]),.tx_data(data[n]),
            .tx_done(done[n]),.rx_valid(valid[n]),.rx_ready(take[n]),.rx_id(out_id[n]),
            .rx_ide(out_ide[n]),.rx_fdf(out_fd[n]),.rx_brs(out_brs[n]),.rx_rtr(out_rtr[n]),
            .rx_dlc(out_dlc[n]),.rx_data(out_data[n]),.bus_off(off[n]),
            .error_passive(passive[n]),.rx_overrun(overrun[n]),.error_event(err[n]));
        always @(posedge clocks[n]) if (!rst) begin
            if (done[n]) sent[n]<=sent[n]+1;
            if (overrun[n]) dropped[n]<=dropped[n]+1;
            if (n==0 && !ENABLE_TDC && DELAY0_NS > 360 && err[n] &&
                dut.fault_sender && dut.tx_error_count == 8 && !valid[1]) begin
                $display("PASS uncompensated transmitter detected long loop delay");
                $finish;
            end
            if (err[n] || off[n] || passive[n])
                $fatal(1,"node %d protocol error at %t, mode %d TX %d RX %d bus %b tx %b",n,$time,dut.mode,dut.tx.state,dut.rx.field,dut.bus_bit,dut.tx_bit);
        end
    end
    task automatic post(input integer n);
        @(negedge clocks[n]); submit[n]=1;
        @(negedge clocks[n]); submit[n]=0;
    endtask
    task automatic pop(input integer n);
        @(negedge clocks[n]); take[n]=1;
        @(negedge clocks[n]); take[n]=0;
    endtask
    task automatic check_frame(input integer n,input integer bytes);
        integer j;
        begin
            wait(valid[n]);
            if ({out_id[n],out_dlc[n],out_ide[n],out_fd[n],out_brs[n],out_rtr[n]} !==
                {id[1-n],dlc[1-n],ide[1-n],fd[1-n],brs[1-n],rtr[1-n]}) $fatal(1,"frame header");
            for(j=0;j<bytes;j=j+1)
                if(out_data[n][j*8+:8]!==data[1-n][j*8+:8]) $fatal(1,"payload byte %d",j);
        end
    endtask
    initial begin
        sent[0]=0; sent[1]=0; dropped[0]=0; dropped[1]=0;
        id[0]='h121; id[1]='h345; dlc[0]=15; dlc[1]=8; fd=1; brs=1;
        for(int j=0;j<64;j=j+1) begin
            data[0][j*8+:8]=j*17; data[1][j*8+:8]=255-j;
        end
        repeat(5) @(negedge clk0); rst=0;
        fork post(0); post(1); join
        check_frame(1,64);
        if(sent[1]!=0) $fatal(1,"lower-priority frame sent first");
        pop(1); check_frame(0,8); pop(0); wait(sent[0]==1 && sent[1]==1);
        repeat(500) @(negedge clk0);
        // Reset before changing the test fixture's clock source.
        rst=1; repeat(3) @(negedge clk0); common_clock=0;
        repeat(5) @(negedge clk0); rst=0;
        id[1]='h1ca01def; ide[1]=1; fd[1]=1; brs[1]=1; dlc[1]=11;
        post(1); check_frame(0,20); wait(sent[1]==2);
        // A second frame is ACKed while the first RX descriptor is backpressured.
        id[1]='h19; post(1); wait(sent[1]==3); wait(dropped[0]==1);
        if(out_id[0]!='h1ca01def) $fatal(1,"mailbox overwritten");
        pop(0);
        fd[1]=0; brs[1]=0; rtr[1]=1; dlc[1]=5;
        post(1); check_frame(0,0); pop(0); wait(sent[1]==4);
        if (DELAY0_NS > 360 && !ENABLE_TDC) $fatal(1,"missed uncompensated bit error");
        $display("PASS two-node arbitration/retry, 64-byte BRS, offset clocks, RX overrun and extended remote frame (TXD delay %0d ns)",DELAY0_NS); $finish;
    end
    initial #8000000 $fatal(1,"bus regression timeout");
endmodule

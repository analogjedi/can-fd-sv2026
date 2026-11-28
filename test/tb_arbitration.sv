`timescale 1ns/1ps
// Pick alternating identifiers so the prefix through the expected loss bit has
// no stuff bit. Wire offsets below count SOF as zero. Both nodes start from an
// idle bus on the same clock and monitor the same external wired-AND signal.
module tb_arbitration;
    localparam integer BIT_CLOCKS = 32;
    localparam logic [10:0] BASE = 11'h555;
    localparam logic [28:0] EXT = {BASE, 18'h15555};
    bit clk, rst=1, request;
    always #5 clk = !clk;
    logic [28:0] id [2];
    logic [1:0] ide, fd, remote_request;
    wire [1:0] tx, ready, done, received, error_seen;
    wire [28:0] rx_id [2];
    wire [1:0] rx_ide, rx_fd, rx_brs, rx_rtr;
    wire [3:0] rx_dlc [2];
    wire [511:0] rx_data [2];
    wire [8:0] tec [2];
    wire [7:0] rec [2];
    wire bus_level = &tx;
    int sent [2], delivered [2];

    for (genvar n=0; n<2; n++) begin : node
        localparam logic [7:0] PAYLOAD = 8'ha4 + n;
        canfd_core #(.NOM_PRE(24), .NOM_POST(8), .NOM_SJW(2),
                     .DATA_PRE(12), .DATA_POST(4), .DATA_SJW(1)) dut (
            .clk, .rst, .can_rx(bus_level), .can_tx(tx[n]),
            .tx_valid(request), .tx_ready(ready[n]), .tx_id(id[n]),
            .tx_ide(ide[n]), .tx_fdf(fd[n]), .tx_brs(fd[n]),
            .tx_rtr(remote_request[n]), .tx_dlc(4'd1), .tx_data({504'd0, PAYLOAD}),
            .tx_done(done[n]), .rx_ready(1'b1), .rx_valid(received[n]), .rx_id(rx_id[n]),
            .rx_ide(rx_ide[n]), .rx_fdf(rx_fd[n]), .rx_brs(rx_brs[n]), .rx_rtr(rx_rtr[n]),
            .rx_dlc(rx_dlc[n]), .rx_data(rx_data[n]), .error_event(error_seen[n]),
            .tx_error_count(tec[n]), .rx_error_count(rec[n])
        );
        always @(posedge clk) begin
            if (rst) begin
                sent[n] <= 0;
                delivered[n] <= 0;
            end else begin
                if (error_seen[n] || tec[n] !== 0 || rec[n] !== 0)
                    $fatal(1,"Arbitration charged node %0d with a protocol fault", n);
                if (done[n]) sent[n] <= sent[n]+1;
                if (received[n]) begin
                    if ({rx_id[n], rx_ide[n], rx_fd[n], rx_brs[n], rx_rtr[n], rx_dlc[n]}
                        !== {id[1-n], ide[1-n], fd[1-n], fd[1-n], remote_request[1-n], 4'd1})
                        $fatal(1,"Received descriptor differs from peer at node %0d", n);
                    if (rx_data[n] !== (remote_request[1-n] ? 512'd0 : 512'ha4 + (1-n)))
                        $fatal(1,"Received wrong payload at node %0d", n);
                    delivered[n] <= delivered[n]+1;
                end
            end
        end
    end

    task automatic contend(input logic [28:0] id0, id1,
                           input logic [1:0] extended, fd_format, rtr,
                           input integer winner, loss_bit);
        integer loser, bit_index, ack_pulses;
        logic previous_loser;
        begin
            @(negedge clk);
            rst=1; request=0;
            id[0]=id0; id[1]=id1; ide=extended; fd=fd_format; remote_request=rtr;
            repeat (4) @(negedge clk);
            rst=0;
            repeat (13*BIT_CLOCKS) @(negedge clk);
            if (ready !== 2'b11) $fatal(1,"Nodes not ready");
            request=1;
            @(negedge clk); request=0;
            @(negedge bus_level);
            repeat (BIT_CLOCKS/2) @(negedge clk);
            for (bit_index=0; bit_index<loss_bit; bit_index++) begin
                if (tx[0] !== tx[1]) $fatal(1,"Pins diverged early at wire bit %0d",bit_index);
                repeat (BIT_CLOCKS) @(negedge clk);
            end
            loser = 1-winner;
            if (tx[winner] !== 0 || tx[loser] !== 1)
                $fatal(1,"Node %0d did not win at bit %0d, TX=%b",winner,loss_bit,tx);

            // The former transmitter must release the bus and only drive ACK
            // for the winning frame. Its deferred request must complete next.
            previous_loser=1; ack_pulses=0;
            while (!done[winner]) begin
                @(negedge clk);
                if (!tx[loser] && previous_loser) ack_pulses++;
                if (!tx[loser] && !tx[winner]) $fatal(1,"Loser drove during winner's data");
                if (done[loser]) $fatal(1,"Losing transaction completed first");
                previous_loser=tx[loser];
            end
            if (ack_pulses != 1) $fatal(1,"Loser drove %0d dominant pulses",ack_pulses);
            wait (sent[loser] && delivered[winner]);
            repeat (4*BIT_CLOCKS) @(negedge clk);
            if (sent[0]!=1 || sent[1]!=1 || delivered[0]!=1 || delivered[1]!=1)
                $fatal(1,"Missing or repeated transaction");
        end
    endtask

    initial begin
        // Masks are {node 1,node 0}. Each pair shares the entire base ID.
        contend(BASE, BASE, 0, 0, 2'b10, 0, 12);          // Classical data vs RTR
        contend(EXT, BASE, 2'b01, 2'b01, 2'b10, 1, 13);  // base remote wins at IDE
        contend(BASE, EXT, 2'b10, 2'b01, 0, 0, 12);      // FD base RRS vs extended SRR
        contend(EXT, EXT, 2'b11, 2'b10, 2'b01, 1, 32);   // extended FD vs remote RTR
        contend(EXT-1'b1, EXT, 2'b11, 2'b11, 0, 0, 31); // final ID-extension bit
        $display("PASS five matched-ID arbitration cases at RTR/RRS, SRR, IDE and the final extended identifier bit; loser ACK and retry");
        $finish;
    end
    initial #2000000 $fatal(1,"Arbitration test timed out");
endmodule

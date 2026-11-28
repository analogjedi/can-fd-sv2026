`timescale 1ns/1ps
// Fault confinement at the wire pins and public host/status interface.
// Sixteen 10 ns system clocks per nominal bit. All frames are Classical CAN.
module tb_passive;
    localparam integer BIT_NS=160, CLOCK_NS=10;
    localparam integer POST_NS=4*CLOCK_NS;
    localparam logic [53:0] PEER_FRAME=54'h48c160909d2ff;  // 0x123, DLC1, 0x80
    logic clk=0, rst=1, peer=1, submit=0;
    wire can_tx, done, ready, passive, failure, off, received;
    wire [8:0] tec;
    wire [7:0] rec;
    wire [28:0] rx_id;
    wire [511:0] rx_data;
    integer receipts=0;
    always #(CLOCK_NS/2) clk = !clk;
    always @(posedge received) receipts=receipts+1;
    canfd_core #(.NOM_PRE(12),.NOM_POST(4),.NOM_SJW(1),
                 .DATA_PRE(6),.DATA_POST(2),.DATA_SJW(1)) dut(
        .clk,.rst,.can_rx(can_tx && peer),.can_tx,.tx_ready(ready),.tx_valid(submit),
        .tx_id(29'h357),.tx_ide(1'b0),.tx_fdf(1'b0),.tx_brs(1'b0),
        .tx_rtr(1'b0),.tx_dlc(4'd1),.tx_data(512'b0),.tx_done(done),
        .rx_ready(1'b1),.rx_valid(received),.rx_id,.rx_data,
        .tx_error_count(tec),.rx_error_count(rec),.error_passive(passive),
        .error_event(failure),.bus_off(off));

    task automatic restart;
        @(negedge clk);
        peer=1; rst=1; submit=0;
        repeat(4) @(negedge clk);
        rst=0;
        repeat(12*16) @(negedge clk);
    endtask

    task automatic queue_frame;
        @(negedge clk);
        if (!ready) $fatal(1,"TX handshake failed");
        submit=1;
        @(negedge clk); submit=0;
    endtask

    // Departs at the sampled error or EOF. Pin goes dominant at the next
    // eligible boundary plus its one output-register clock.
    task automatic require_sof(input time expected);
        @(negedge can_tx);
        if ($time != expected)
            $fatal(1,"SOF at %0d ns, expected %0d ns", $time,expected);
    endtask

    // Independent wire vector record 2 (0x357/1/00) puts ACK at bit 45.
    task automatic ack_from_sof;
        #(45*BIT_NS);
        peer=0;
        #(BIT_NS);
        peer=1;
    endtask

    // Independent sender. A bad check bit is flipped at bit 43, ahead of the
    // CRC delimiter. The peer releases ACK so this node's TXD is observable.
    task automatic receive_frame(input bit bad_crc, expect_active_flag);
        integer n;
        logic expected_tx;
        for(n=0;n<54;n=n+1) begin
            peer = PEER_FRAME[53-n] ^ (bad_crc && n==43);
            if(n==45) peer=1;
            #(BIT_NS/2);
            expected_tx = bad_crc ? !(expect_active_flag && n>=47 && n<53) : n!=45;
            if (can_tx !== expected_tx)
                $fatal(1,"TXD at external wire bit %0d bad CRC=%b active flag=%b",n,bad_crc,expect_active_flag);
            #(BIT_NS/2);
        end
        peer=1;
    endtask

    time origin, expected_sof;
    integer attempt, before_peer;
    initial begin
        restart();
        queue_frame();
        @(negedge can_tx); ack_from_sof();
        @(posedge done); origin=$time;
        queue_frame();
        // Active TX waits just the three intermission bits.
        require_sof(origin+3*BIT_NS+POST_NS+CLOCK_NS);

        // Leave the second frame unacknowledged until the transmitter becomes
        // passive via 16 real active error flags. The 17th fault is passive.
        for (attempt=1;attempt<=17;attempt=attempt+1) begin
            @(posedge failure); #1;
            if (tec !== (attempt<16 ? 8*attempt : 128) || rec!=0 ||
                passive !== (attempt>=16) || off)
                $fatal(1,"ACK miss %0d has TEC=%0d REC=%0d",attempt,tec,rec);
        end
        origin=$time-1;
        // Six recessive passive flag bits, eight delimiter, three intermission,
        // eight suspend. Next dominant TXD must be the SOF of the retry.
        require_sof(origin+25*BIT_NS+POST_NS+CLOCK_NS);

        @(posedge failure); origin=$time;
        // Let two recessive flag bits pass, override two with dominant, then
        // release. Six equal samples must follow the final transition.
        #(2*BIT_NS+POST_NS);
        if (!can_tx || tec!=128) $fatal(1,"passive no-ACK exception incorrectly charged");
        peer=0;
        #(2*BIT_NS);
        if (!can_tx || tec!=136 || rec!=0) $fatal(1,"dominant override must charge exactly eight TEC");
        peer=1;
        require_sof(origin+(2+2+6+8+3+8)*BIT_NS+POST_NS+CLOCK_NS);
        if (tec!=136) $fatal(1,"double counted interrupted passive flag");
        ack_from_sof();
        @(posedge done); origin=$time;
        if (!passive || tec!=135) $fatal(1,"acknowledged retry accounting");
        queue_frame();
        require_sof(origin+11*BIT_NS+POST_NS+CLOCK_NS);
        ack_from_sof();
        @(posedge done); origin=$time;
        if (!passive || tec!=134) $fatal(1,"expected passive during suspend");
        queue_frame();

        // Another node may start within suspended transmission time. We must
        // receive and ACK its frame, cancel the remaining suspend, then launch
        // our pending transaction immediately after its three intermission bits.
        expected_sof=origin+5*BIT_NS+POST_NS;
        #(expected_sof-$time);
        before_peer=receipts;
        receive_frame(0,0);
        if (receipts!=before_peer+1 || rx_id!='h123 || rx_data[7:0]!='h80 || tec!=134 || rec)
            $fatal(1,"peer frame during suspend lost or miscounted");
        expected_sof=expected_sof+(54+3)*BIT_NS;
        @(negedge can_tx);
        if ($time<expected_sof || $time>expected_sof+6*CLOCK_NS)
            $fatal(1,"residual suspend after receiving peer frame");

        ack_from_sof();
        @(posedge done); origin=$time;
        if (!passive || tec!=133) $fatal(1,"failed to prepare third-intermission test");
        queue_frame();
        // Dominant during intermission bit three is peer SOF. A passive
        // previous sender with a queued frame cannot join this arbitration.
        expected_sof=origin+2*BIT_NS+POST_NS;
        #(expected_sof-$time);
        before_peer=receipts;
        receive_frame(0,0);
        if (receipts!=before_peer+1 || rx_id!='h123 || rx_data[7:0]!='h80 || tec!=133 || rec)
            $fatal(1,"third-intermission SOF failed to start reception");
        expected_sof=expected_sof+(54+3)*BIT_NS;
        @(negedge can_tx);
        if ($time<expected_sof || $time>expected_sof+6*CLOCK_NS)
            $fatal(1,"third-intermission peer left residual suspend: SOF %0d ns, expected %0d ns",
                   $time,expected_sof);

        restart();
        before_peer=receipts;
        // Cross 127->128 via real receive errors while TEC stays zero. The
        // first 128 flags are active. On the 129th, TXD stays recessive.
        for (attempt=1;attempt<=129;attempt=attempt+1) begin
            receive_frame(1,attempt<=128);
            #(20*BIT_NS);
            if (rec!==attempt || tec!=0 || passive!==(attempt>=128) || receipts!=before_peer)
                $fatal(1,"bad receive %0d: REC=%0d TEC=%0d passive=%b",attempt,rec,tec,passive);
        end
        receive_frame(0,0);
        #(20*BIT_NS);
        if (rec!=127 || passive || tec || receipts!=before_peer+1)
            $fatal(1,"good receive did not return passive receiver to active at REC 127");
        receive_frame(1,1);
        #(20*BIT_NS);
        if (rec!=128 || !passive) $fatal(1,"recovered receiver failed to send new active flag");
        $display("PASS RX-driven passive recovery, interrupted passive flags, no-ACK exception and eight-bit TX suspend");
        $finish;
    end
    initial #4000000 $fatal(1,"passive test timeout TEC=%0d REC=%0d",tec,rec);
endmodule

// Wire-level situations from the arbitration, ACK and fault-confinement rules.
// The override models an open TXD or a third driver dominating the wired-AND bus.
// Internal field strobes locate injection points only; no core state is forced.
module tb_edges;
    bit clk;
    always #5 clk = !clk;
    bit rst, jam, cut_dut, dut_request, peer_request;
    logic [10:0] dut_id;
    wire dut_tx, peer_tx;
    wire bus_level = !jam && (cut_dut || dut_tx) && peer_tx;
    wire dut_ready, peer_ready, dut_done, dut_rx, peer_rx, dut_error;
    wire [28:0] peer_id;
    wire [8:0] tec;
    wire [7:0] rec;

    canfd_core dut (.clk,.rst,.can_rx(bus_level),.can_tx(dut_tx),
        .tx_valid(dut_request),.tx_ready(dut_ready),.tx_id({18'b0,dut_id}),
        .tx_fdf(1'b0),.tx_brs(1'b0),.tx_ide(1'b0),.tx_rtr(1'b0),.tx_dlc(4'd1),
        .tx_data(512'h5a),.tx_done(dut_done),.rx_valid(dut_rx),.rx_ready(1'b1),
        .tx_error_count(tec),.rx_error_count(rec),.error_event(dut_error));
    canfd_core peer (.clk,.rst,.can_rx(bus_level),.can_tx(peer_tx),
        .tx_valid(peer_request),.tx_ready(peer_ready),.tx_id(29'h456),
        .tx_fdf(1'b0),.tx_brs(1'b0),.tx_ide(1'b0),.tx_rtr(1'b0),.tx_dlc(4'd1),
        .tx_data(512'h7c),.rx_valid(peer_rx),.rx_id(peer_id),.rx_ready(1'b1));

    task automatic restart;
        @(negedge clk);
        jam=0; cut_dut=0; dut_request=0; peer_request=0; rst=1;
        repeat(4) @(negedge clk);
        rst=0;
        repeat(12*96) @(negedge clk);
    endtask
    task automatic send_peer;
        if (!peer_ready) $fatal(1,"peer busy");
        peer_request=1;
        @(negedge clk);
        peer_request=0;
    endtask
    task automatic send_dut(input logic [10:0] id);
        if (!dut_ready) $fatal(1,"DUT busy");
        dut_id=id; dut_request=1;
        @(negedge clk);
        dut_request=0;
    endtask
    logic peer_received;
    always @(posedge clk) begin
        if (rst) peer_received <= 0;
        else if (peer_rx) peer_received <= 1;
    end
    integer n;
    initial begin
        restart();
        cut_dut=1;
        send_peer();
        wait (!dut_tx && dut.rx_ack);
        if (!bus_level) $fatal(1,"ACK fault fixture");
        wait (dut.sample);
        @(posedge clk);
        @(negedge clk);
        if (!dut_error || rec != 1 || dut_rx) $fatal(1,"open RX-node TXD lost ACK fault");
        // Hold the bus dominant into and after the active error flag.
        jam=1; cut_dut=0;
        for(n=1; n<=17; n++) begin
            @(negedge clk);
            while (!(dut.mode==dut.DELIMITER && dut.sample)) @(negedge clk);
            @(negedge clk);
            if (rec !== 1+8+(n/8)*8)
                $fatal(1,"REC=%0d after dominant delimiter bit %0d",rec,n);
            if (dut_rx) $fatal(1,"invalid frame delivered");
        end

        restart();
        // SOF + the first 4 zero ID bits force a recessive dynamic stuff bit.
        send_dut(11'h000);
        wait(dut.tx_arb_stuff && dut.tx_bit);
        jam=1;
        wait(dut_error);
        if (tec !== 0 || rec !== 0) $fatal(1,"arbitration stuff fault charged TEC or REC");
        jam=0;

        restart();
        send_peer();
        @(negedge clk);
        while (!dut_rx) @(negedge clk);
        send_dut(11'h511);
        // Observe stable levels after NBA settling; either peer may sample first.
        @(negedge clk);
        while (!(dut.third_intermission && peer.third_intermission && dut.boundary))
            @(negedge clk);
        jam=1;
        wait(dut.sample);
        @(posedge clk);
        @(negedge clk);
        if (!dut.sender) $fatal(1,"ready TX missed shared SOF");
        wait(dut.boundary);
        @(posedge clk);
        @(negedge clk);
        jam=0;
        wait(dut_done);
        wait(peer_received);
        if (peer_id !== 29'h511 || tec !== 0 || rec !== 0)
            $fatal(1,"shared SOF frame failed on-wire ID/ACK check");
        $display("PASS: ACK drive, prolonged flag, arbitration-stuff TEC, third-intermission TX");
        $finish;
    end
    initial #3000000 $fatal(1,"edge-case timeout, mode=%0d REC=%0d TEC=%0d",dut.mode,rec,tec);
endmodule

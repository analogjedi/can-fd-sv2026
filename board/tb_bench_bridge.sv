// Exercise the wire-format command and reply, UART framing, CRC rejection,
// transaction boundaries, and RX/TX mailbox handshake. One process, no wave dump.
module tb_bench_bridge;
    localparam integer DIV = 12;
    bit clk;
    always #1 clk = !clk;
    logic rst, host_tx, uart_tx, rx_valid, byte_error, byte_valid, send_valid, send_ready;
    logic tx_valid, tx_ready, rx_ready;
    logic [7:0] in_byte, out_byte;
    logic [28:0] tx_id;
    logic [3:0] tx_dlc;
    logic [511:0] tx_data;
    logic tx_ide, tx_fdf, tx_brs, tx_rtr;
    logic [7:0] cmd[0:73], rep[0:73];
    integer tx_count = 0, rx_count = 0;

    uart_8n1 #(.CLKS_PER_BIT(DIV)) uart (
        .clk, .rst, .rx(host_tx), .rx_byte(in_byte), .rx_valid(byte_valid), .rx_error(byte_error),
        .tx(uart_tx), .tx_byte(out_byte), .tx_valid(send_valid), .tx_ready(send_ready)
    );
    bench_bridge #(.TIMEOUT_CLOCKS(300)) bridge (
        .clk, .rst, .byte_valid, .byte_error, .in_byte, .send_valid, .send_ready, .out_byte,
        .tx_valid, .tx_ready, .tx_id, .tx_ide, .tx_fdf, .tx_brs, .tx_rtr, .tx_dlc, .tx_data,
        .tx_done(1'b0), .rx_valid, .rx_ready, .rx_id(29'h1abcde), .rx_ide(1'b1), .rx_fdf(1'b1),
        .rx_brs(1'b1), .rx_rtr(1'b0), .rx_esi(1'b1), .rx_dlc(4'd15), .rx_data({64{8'hbe}}),
        .image_id(32'h8306ca1f), .tx_error_count(9'd256), .rx_error_count(8'd17),
        .bus_off(1'b0), .error_passive(1'b0), .rx_overrun(1'b0), .error_event(1'b0)
    );
    always @(posedge clk) begin
        if (tx_valid && tx_ready) begin
            tx_count++;
            if (tx_id !== 29'h321 || {tx_rtr,tx_brs,tx_fdf,tx_ide} !== 4'b0110 || tx_dlc !== 15 ||
                tx_data[7:0] !== 8'h90 || tx_data[511:504] !== 8'hcf) $fatal(1,"bad transmitted frame");
        end
        if (rx_ready && rx_valid) rx_count++;
    end

    function automatic byte crc_byte(input byte prev, input byte value);
        byte result;
        result = prev;
        for (int i=7; i>=0; i--)
            result = (result << 1) ^ ((value[i] ^ result[7]) ? 8'h07 : 8'h00);
        return result;
    endfunction
    task automatic write_byte(input byte value);
        host_tx = 0;
        repeat(DIV) @(negedge clk);
        for (int i=0; i<8; i++) begin
            host_tx = value[i];
            repeat(DIV) @(negedge clk);
        end
        host_tx = 1;
        repeat(DIV) @(negedge clk);
    endtask
    task automatic run_packet(input bit corrupt, input byte expected);
        byte checksum, reply_checksum;
        checksum=0;
        for(int i=1; i<73; i++)
            checksum = crc_byte(checksum,cmd[i]);
        cmd[73] = checksum ^ {7'b0, corrupt};
        fork
            begin
                for(int j=0; j<74; j++) write_byte(cmd[j]);
            end
            begin
                for(int j=0; j<74; j++) begin
                    @(negedge uart_tx);
                    repeat(DIV+DIV/2) @(posedge clk);
                    for(int k=0; k<8; k++) begin
                        rep[j][k] = uart_tx;
                        repeat(DIV) @(posedge clk);
                    end
                    if (uart_tx !== 1) $fatal(1,"bad UART stop bit");
                end
            end
        join
        reply_checksum=0;
        for(int i=1; i<73; i++) reply_checksum=crc_byte(reply_checksum,rep[i]);
        if(rep[0] !== 8'h5a || rep[1] !== expected || rep[73] !== reply_checksum)
            $fatal(1,"bad reply status=%h crc=%h expected=%h",rep[1],rep[73],reply_checksum);
        repeat(DIV) @(negedge clk);
    endtask

    initial begin
        rst=1; host_tx=1; tx_ready=1; rx_valid=1;
        repeat(4) @(negedge clk);
        rst=0;
        for(int i=0;i<74;i++) cmd[i]=0;
        cmd[0]=8'ha5;
        cmd[1]=1;
        cmd[3]=6;
        cmd[4]=15;
        cmd[7]=3;
        cmd[8]=8'h21;
        for(int i=0;i<64;i++) cmd[9+i]=8'h90+i;
        run_packet(0,0);
        run_packet(1,4);
        tx_ready=0;
        run_packet(0,1);
        tx_ready=1;
        cmd[3]=8'hff;
        run_packet(0,3);
        cmd[3]=0;
        cmd[1]=2;
        run_packet(0,0);
        if(rep[3]!==8'h17 || rep[4]!==15 || {rep[5],rep[6],rep[7],rep[8]}!==32'h1abcde ||
           rep[9]!==8'hbe || rep[72]!==8'hbe || tx_count!=1 || rx_count!=1) $fatal(1,"RX/TX mismatch");
        rx_valid=0;
        run_packet(0,2);
        cmd[1]=0;
        run_packet(0,0);
        if ({rep[10],rep[9]} !== 16'd256 || rep[11] !== 17) $fatal(1,"error counters");
        if ({rep[12],rep[13],rep[14],rep[15]} !== 32'h1fca0683)
            $fatal(1,"STATUS image identifier byte order");
        $display("PASS Cmod USB UART bridge, image identifier and frame mailbox");
        $finish;
    end
    initial #1000000 $fatal(1,"timeout");
endmodule

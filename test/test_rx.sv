module test_rx;
    logic clk = 0, rst = 1, start = 0, sample = 0, bit_in = 1, abort = 0;
    logic ack_slot, brs_bit, crc_delim, eof_last, busy, valid, error, res_bit;
    logic ide, fdf, brs, esi, rtr;
    logic [28:0] id;
    logic [3:0] dlc;
    logic [511:0] data;
    always #5 clk = ~clk;
    canfd_rx dut(.*);

    integer stream, cases, index, length, expected_ack, expected_error_bit, fields;
    integer bit_index, error_count, valid_count;
    logic [1023:0] wire_bits;
    logic [28:0] expected_id;
    logic [4:0] expected_flags;
    logic [3:0] expected_dlc;
    logic [511:0] expected_data;
    logic accept;

    initial begin
        stream = $fopen("vectors.txt", "r");
        if (!stream || !$value$plusargs("cases=%d", cases)) $fatal(1, "Missing vectors");
        repeat (2) @(negedge clk);
        rst = 0;
        for (index = 0; index < cases; index = index + 1) begin
            fields = $fscanf(stream, "%d %h %h %h %h %h %d %d %d", length, wire_bits,
                             expected_id, expected_flags, expected_dlc, expected_data,
                             accept, expected_ack, expected_error_bit);
            if (fields != 9) $fatal(1, "Malformed vector %0d", index);
            error_count = 0;
            valid_count = 0;
            for (bit_index = 0; bit_index < length; bit_index = bit_index + 1) begin
                @(negedge clk);
                start = bit_index == 0;
                sample = !start;
                bit_in = wire_bits[length-1-bit_index];
                #1;
                if (ack_slot !== (bit_index == expected_ack))
                    $fatal(1, "ACK position, vector %0d bit %0d", index, bit_index);
                @(posedge clk);
                #1;
                if (error !== (bit_index == expected_error_bit))
                    $fatal(1, "Error position, vector %0d bit %0d expected at %0d",
                           index, bit_index, expected_error_bit);
                if (error) error_count = error_count + 1;
                if (valid) begin
                    valid_count = valid_count + 1;
                    if (bit_index != length-1 || {ide,fdf,brs,esi,rtr} !== expected_flags ||
                        id !== expected_id || dlc !== expected_dlc || data !== expected_data)
                        $fatal(1, "Frame content or EOF position, vector %0d", index);
                end
            end
            if (error_count != (!accept) || valid_count != accept)
                $fatal(1, "Frame disposition, vector %0d", index);
        end
        $display("PASS RX parser: %0d bitstream vectors", cases);
        $finish;
    end
endmodule

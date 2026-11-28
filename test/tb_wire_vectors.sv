// Independent on-wire reference: Pierre Molinaro's Saleae CAN/FD generator,
// https://github.com/pierremolinaro/canfd-plugin-for-saleae-logic-analyzer/blob/e74bb6b49885bb27f8741849553e73fefcefb11a/src/CANFDMolinaroSimulationDataGenerator.cpp
// Each text record is ID, IDE, FDF, BRS, ESI, RTR, DLC, payload (byte 0 low),
// bit length, SOF through EOF. The generator used ACK_SLOT_RECESSIVE for TXD
// and excludes three intermission bits. The bus overrides TXD in the ACK slot.
module tb_wire_vectors;
    logic clk = 0;
    always #5 clk = !clk;
    logic rst = 1, start = 0, advance = 0, rx_start = 0, sample = 0, bit_in = 1;
    logic [28:0] id, rx_id;
    logic ide, fdf, brs, esi, rtr, rx_ide, rx_fdf, rx_brs, rx_esi, rx_rtr;
    logic [3:0] dlc, rx_dlc;
    logic [511:0] data, rx_data;
    wire bit_out, tx_ack, rx_ack, tx_busy, rx_busy, valid, error;
    wire tx_delim, rx_delim, tx_brs, rx_brs_bit, tx_last, rx_last;

    canfd_tx tx(.clk, .rst, .start, .advance, .abort(1'b0), .id, .ide, .fdf,
                .brs, .esi, .rtr, .dlc, .data, .bit_out, .arbitration(),
                .ack_slot(tx_ack), .brs_bit(tx_brs), .crc_delim(tx_delim),
                .eof_last(tx_last), .busy(tx_busy));
    canfd_rx rx(.clk, .rst, .start(rx_start), .sample, .bit_in, .abort(1'b0),
                .ack_slot(rx_ack), .brs_bit(rx_brs_bit), .crc_delim(rx_delim),
                .eof_last(rx_last), .busy(rx_busy), .valid, .error, .id(rx_id),
                .ide(rx_ide), .fdf(rx_fdf), .brs(rx_brs), .esi(rx_esi), .rtr(rx_rtr),
                .dlc(rx_dlc), .data(rx_data), .res_bit());

    integer vectors, fields, count = 0, length_bits;
    logic [767:0] serial_bits;
    integer index;
    string vector_file;
    initial begin
        if (!$value$plusargs("vectors=%s", vector_file)) vector_file = "test/wire_vectors.txt";
        vectors = $fopen(vector_file, "r");
        if (vectors == 0) $fatal(1,"Cannot open %s", vector_file);
        @(negedge clk);
        rst = 0;
        while (!$feof(vectors)) begin
            fields = $fscanf(vectors,"%h %d %d %d %d %d %h %h %d %b",
                             id,ide,fdf,brs,esi,rtr,dlc,data,length_bits,serial_bits);
            if (fields != 10) begin
                if (!$feof(vectors)) $fatal(1,"Malformed vector %0d", count);
            end else begin
                start = 1;
                @(negedge clk);
                start = 0;
                for (index = 0; index < length_bits; index = index + 1) begin
                    bit_in = serial_bits[length_bits-1-index];
                    if (!tx_busy || bit_out !== bit_in)
                        $fatal(1,"TX vector %0d differs at wire bit %0d", count,index);
                    if (tx_ack !== (index == length_bits-9) ||
                        tx_delim !== (index == length_bits-10) ||
                        tx_last !== (index == length_bits-1))
                        $fatal(1,"TX marker at vector %0d bit %0d", count,index);
                    if (index > 0 && {rx_ack,rx_delim,rx_brs_bit,rx_last} !==
                                     {tx_ack,tx_delim,tx_brs,tx_last})
                        $fatal(1,"RX marker at vector %0d bit %0d",count,index);
                    if (index == length_bits-9) bit_in = 0;
                    rx_start = index == 0;
                    advance = 1;
                    sample = !rx_start;
                    @(negedge clk);
                    if (error || valid !== (index == length_bits - 1))
                        $fatal(1,"RX validity at vector %0d bit %0d",count,index);
                end
                if ({rx_id,rx_ide,rx_fdf,rx_brs,rx_esi,rx_rtr,rx_dlc,rx_data} !==
                    {id,ide,fdf,brs,esi,rtr,dlc,data} || tx_busy || rx_busy)
                    $fatal(1,"Descriptor mismatch at vector %0d", count);
                advance = 0;
                sample = 0;
                count = count + 1;
            end
        end
        if (count != 96) $fatal(1,"Expected 96 vectors, saw %0d",count);
        $fclose(vectors);
        $display("PASS: %0d independent Classical/ISO FD wire vectors, TX and RX",count);
        $finish;
    end
endmodule

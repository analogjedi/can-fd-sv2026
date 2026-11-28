// Serializes one captured descriptor. 'advance' consumes exactly one wire bit.
// Identifiers are right justified. The first transmitted payload byte is data[7:0].
// External logic monitors TX vs RX, handles arbitration/errors, and times intermission.
module canfd_tx (
    input logic clk, rst, start, advance, abort,
    input logic [28:0] id,
    input logic ide, fdf, brs, esi, rtr,
    input logic [3:0] dlc,
    input logic [511:0] data,
    output logic bit_out, arbitration, ack_slot, brs_bit, crc_delim, eof_last, busy,
    output logic arbitration_stuff, res_bit
);
    typedef enum logic [3:0] {
        IDLE, HEADER, PAYLOAD, STUFF_COUNT, CRC_BITS,
        CRC_DELIMITER, ACK, ACK_DELIMITER, EOF_BITS
    } state_t;
    state_t state;
    logic extended, fd, long_crc;
    logic [40:0] header;
    logic [5:0] header_index, header_last;
    logic [511:0] payload;
    logic [6:0] payload_length;
    logic [5:0] byte_index;
    logic [2:0] byte_bit;
    logic [2:0] dynamic_count, run_length;
    logic previous, insert_dynamic, insert_fixed;
    logic [2:0] gray_count;
    logic [3:0] count_field;
    logic [1:0] count_index, fixed_group_index;
    logic [20:0] crc, polynomial;
    logic [4:0] crc_left;
    logic [2:0] eof_index;
    logic raw_bit, last_body_bit, dynamic_region;

    function automatic logic [6:0] bytes_for_dlc(input logic [3:0] code, input logic fd_frame);
        if (!fd_frame && code > 8) bytes_for_dlc = 8;
        else case (code)
            9: bytes_for_dlc = 12;
            10: bytes_for_dlc = 16;
            11: bytes_for_dlc = 20;
            12: bytes_for_dlc = 24;
            13: bytes_for_dlc = 32;
            14: bytes_for_dlc = 48;
            15: bytes_for_dlc = 64;
            default: bytes_for_dlc = {3'b0, code};
        endcase
    endfunction

    assign gray_count = dynamic_count ^ (dynamic_count >> 1);
    assign count_field = {gray_count, ^gray_count};
    // Align each LFSR to bit 20 so the same shift register also sends the CRC.
    assign polynomial = !fd ? {15'h4599, 6'b0} :
                         long_crc ? 21'h102899 : {17'h1685b, 4'b0};
    assign busy = state != IDLE;
    assign last_body_bit = (state == HEADER && header_index == header_last && payload_length == 0) ||
                           (state == PAYLOAD && {1'b0,byte_index} + 7'd1 == payload_length && byte_bit == 0);
    assign dynamic_region = state == HEADER || state == PAYLOAD || (!fd && state == CRC_BITS);

    always @* begin
        case (state)
            HEADER:      raw_bit = header[40];
            PAYLOAD:     raw_bit = payload[{byte_index,byte_bit}];
            STUFF_COUNT: raw_bit = count_field[count_index];
            CRC_BITS:    raw_bit = crc[20];
            default:     raw_bit = 1'b1;
        endcase
    end
    assign bit_out = (insert_dynamic || insert_fixed) ? ~previous : raw_bit;
    // During an insertion header_index points to the next unstuffed bit.
    assign arbitration_stuff = insert_dynamic && state == HEADER &&
                               header_index <= (extended ? 32 : 12);
    assign arbitration = !insert_dynamic && state == HEADER && header_index != 0 &&
                         header_index <= (extended ? 32 : 12);
    assign res_bit = !insert_dynamic && state == HEADER && fd &&
                     header_index == (extended ? 34 : 15);
    assign brs_bit = !insert_dynamic && state == HEADER && fd &&
                     header_index == (extended ? 35 : 16);
    assign crc_delim = !insert_dynamic && state == CRC_DELIMITER;
    assign ack_slot = state == ACK;
    assign eof_last = state == EOF_BITS && eof_index == 6;

    always_ff @(posedge clk) begin
        if (rst || abort) begin
            state <= IDLE;
            insert_dynamic <= 0;
            insert_fixed <= 0;
        end else if (start && state == IDLE) begin
            state <= HEADER;
            extended <= ide;
            fd <= fdf;
            long_crc <= dlc > 10;
            case ({ide,fdf})
                2'b00: begin
                    header <= {1'b0,id[10:0],rtr,2'b00,dlc,22'b0};
                    header_last <= 18;
                end
                2'b01: begin
                    header <= {1'b0,id[10:0],2'b00,1'b1,1'b0,brs,esi,dlc,19'b0};
                    header_last <= 21;
                end
                2'b10: begin
                    header <= {1'b0,id[28:18],2'b11,id[17:0],rtr,2'b00,dlc,2'b0};
                    header_last <= 38;
                end
                2'b11: begin
                    header <= {1'b0,id[28:18],2'b11,id[17:0],1'b0,1'b1,1'b0,brs,esi,dlc};
                    header_last <= 40;
                end
            endcase
            header_index <= 0;
            payload <= data;
            payload_length <= (!fdf && rtr) ? 7'd0 : bytes_for_dlc(dlc, fdf);
            byte_index <= 0;
            byte_bit <= 7;
            crc <= fdf ? 21'h100000 : 0;
            crc_left <= !fdf ? 15 : dlc > 10 ? 21 : 17;
            previous <= 1;
            run_length <= 0;
            dynamic_count <= 0;
            insert_dynamic <= 0;
            insert_fixed <= 0;
            count_index <= 3;
            fixed_group_index <= 0;
            eof_index <= 0;
        end else if (busy && advance) begin
            previous <= bit_out;
            // Classical excludes dynamic bits. ISO FD includes them and the four
            // count/parity bits; fixed stuff bits never feed either CRC.
            if (!insert_fixed && (!insert_dynamic || fd) &&
                (state == HEADER || state == PAYLOAD || state == STUFF_COUNT))
                crc <= (crc << 1) ^ ((crc[20] ^ bit_out) ? polynomial : 21'b0);

            if (insert_dynamic) begin
                insert_dynamic <= 0;
                dynamic_count <= dynamic_count + 1'b1;
                run_length <= 1;
            end else if (insert_fixed) begin
                insert_fixed <= 0;
            end else begin
                if (dynamic_region) begin
                    run_length <= raw_bit == previous ? run_length + 1'b1 : 3'd1;
                    // The first fixed bit replaces any dynamic bit that would
                    // otherwise immediately follow the FD header/data body.
                    insert_dynamic <= raw_bit == previous && run_length == 4 && !(fd && last_body_bit);
                end
                case (state)
                    HEADER: begin
                        header <= header << 1;
                        header_index <= header_index + 1'b1;
                        if (header_index == header_last)
                            state <= PAYLOAD;
                    end
                    PAYLOAD: begin
                        byte_bit <= byte_bit - 1'b1;
                        if (byte_bit == 0)
                            byte_index <= byte_index + 1'b1;
                    end
                    STUFF_COUNT: begin
                        count_index <= count_index - 1'b1;
                        if (count_index == 0) begin
                            state <= CRC_BITS;
                            insert_fixed <= 1;
                        end
                    end
                    CRC_BITS: begin
                        crc <= crc << 1;
                        crc_left <= crc_left - 1'b1;
                        fixed_group_index <= fixed_group_index + 1'b1;
                        if (crc_left == 1)
                            state <= CRC_DELIMITER;
                        else if (fd && fixed_group_index == 3)
                            insert_fixed <= 1;
                    end
                    CRC_DELIMITER: state <= ACK;
                    ACK:           state <= ACK_DELIMITER;
                    ACK_DELIMITER: state <= EOF_BITS;
                    EOF_BITS: begin
                        eof_index <= eof_index + 1'b1;
                        if (eof_last) state <= IDLE;
                    end
                    default: state <= IDLE;
                endcase
                if (last_body_bit) begin
                    if (fd) begin
                        state <= STUFF_COUNT;
                        insert_fixed <= 1;
                    end else begin
                        state <= CRC_BITS;
                    end
                end
            end
        end
    end
endmodule

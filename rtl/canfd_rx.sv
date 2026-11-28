// One wire bit is consumed per sample strobe. start consumes the dominant SOF
// itself. Field outputs describe the bit *before* its sample point. Frame data
// is scratch storage until valid, and is overwritten at the next start.
module canfd_rx (
    input logic clk, rst, start, sample, bit_in, abort,
    output logic ack_slot, brs_bit, crc_delim, eof_last, busy, valid, error,
    output logic [28:0] id,
    output logic ide, fdf, brs, esi, rtr,
    output logic [3:0] dlc,
    output logic [511:0] data,
    output logic res_bit
);
    typedef enum logic [4:0] {
        IDLE, BASE_ID, BASE_RTR_SRR, IDE_BIT, EXT_ID, EXT_RTR, FORMAT_BIT,
        RESERVED_BIT, BRS_BIT, ESI_BIT, DLC_BITS, PAYLOAD, CLASSIC_CRC,
        FD_FIRST_FIXED, FD_COUNT, FD_CRC_FIXED, FD_CRC, CRC_DELIMITER,
        ACK, ACK_DELIMITER, EXTRA_ACK_DELIMITER, END_FRAME, CRC_ERROR_DELAY
    } field_t;
    field_t field;
    logic [4:0] remaining;  // zero-based bit countdown for current field
    logic [6:0] payload_length;
    logic [5:0] byte_index;
    logic [6:0] byte_prefix;
    logic previous_bit;
    logic [2:0] run_length, stuff_count;
    logic expect_stuff, crc_bad;
    logic [14:0] crc15;
    logic [16:0] crc17;
    logic [20:0] crc21;
    logic [3:0] received_count;
    logic [1:0] crc_group_index;

    function automatic [6:0] length_bytes(input logic fd_format, input logic [3:0] code);
        case (code)
            9: length_bytes = fd_format ? 12 : 8;
            10: length_bytes = fd_format ? 16 : 8;
            11: length_bytes = fd_format ? 20 : 8;
            12: length_bytes = fd_format ? 24 : 8;
            13: length_bytes = fd_format ? 32 : 8;
            14: length_bytes = fd_format ? 48 : 8;
            15: length_bytes = fd_format ? 64 : 8;
            default: length_bytes = {3'b0, code};
        endcase
    endfunction

    wire [3:0] complete_dlc = {dlc[2:0], bit_in};
    wire [6:0] decoded_length = length_bytes(fdf, complete_dlc);
    wire [2:0] gray_count = stuff_count ^ (stuff_count >> 1);
    wire [3:0] expected_count = {gray_count, ^gray_count};
    wire dynamic_body = (field >= BASE_ID && field <= PAYLOAD);
    wire finishing_payload = field == PAYLOAD && remaining == 0 &&
                             {1'b0,byte_index} + 7'd1 == payload_length;
    wire finishing_control = field == DLC_BITS && remaining == 0 &&
                             (rtr || decoded_length == 0);
    wire end_body = finishing_payload || finishing_control;

    assign busy = field != IDLE;
    assign ack_slot = field == ACK && !crc_bad;
    assign brs_bit = field == BRS_BIT && !expect_stuff;
    assign res_bit = field == RESERVED_BIT && fdf && !expect_stuff;
    assign crc_delim = field == CRC_DELIMITER && !expect_stuff;
    assign eof_last = field == END_FRAME && remaining == 0;

    always_ff @(posedge clk) begin
        valid <= 1'b0;
        error <= 1'b0;
        if (rst || abort) begin
            field <= IDLE;
            expect_stuff <= 1'b0;
            if (rst) begin
                id <= 0;
                ide <= 0;
                fdf <= 0;
                brs <= 0;
                esi <= 0;
                rtr <= 0;
                dlc <= 0;
                data <= 0;
            end
        end else if (start) begin
            field <= BASE_ID;
            remaining <= 10;
            previous_bit <= 0;
            run_length <= 1;
            expect_stuff <= 0;
            stuff_count <= 0;
            crc_bad <= 0;
            // State AFTER SOF. The pre-SOF FD remainder is 1 followed by
            // zeros; stepping in the dominant SOF leaves the polynomial.
            crc15 <= 15'h0000;
            crc17 <= 17'h1685b;
            crc21 <= 21'h102899;
            received_count <= 0;
            id <= 0;
            ide <= 0;
            fdf <= 0;
            brs <= 0;
            esi <= 0;
            rtr <= 0;
            dlc <= 0;
            data <= 0;
            byte_prefix <= 0;
            byte_index <= 0;
        end else if (sample && busy) begin
            previous_bit <= bit_in;

            // Before FDF and DLC arrive, all three candidate remainders
            // must be tracked. Only FD includes the dynamic stuff bits.
            if (dynamic_body || field == FD_COUNT) begin
                crc17 <= {crc17[15:0], 1'b0} ^
                         ((crc17[16] ^ bit_in) ? 17'h1685b : 17'd0);
                crc21 <= {crc21[19:0], 1'b0} ^
                         ((crc21[20] ^ bit_in) ? 21'h102899 : 21'd0);
            end
            if (dynamic_body && !expect_stuff)
                crc15 <= {crc15[13:0], 1'b0} ^
                         ((crc15[14] ^ bit_in) ? 15'h4599 : 15'd0);

            if (expect_stuff) begin
                expect_stuff <= 0;
                run_length <= 1;
                stuff_count <= stuff_count + 1'b1;
                if (bit_in == previous_bit) begin
                    error <= 1;
                    field <= IDLE;
                end
            end else begin
                if (dynamic_body || field == CLASSIC_CRC) begin
                    run_length <= bit_in == previous_bit ? run_length + 1'b1 : 3'd1;
                    expect_stuff <= bit_in == previous_bit && run_length == 4 &&
                                    !(fdf && end_body);
                end

                case (field)
                    BASE_ID, EXT_ID: begin
                        id <= {id[27:0], bit_in};
                        if (remaining != 0) remaining <= remaining - 1'b1;
                        else if (field == BASE_ID) field <= BASE_RTR_SRR;
                        else field <= EXT_RTR;
                    end
                    BASE_RTR_SRR: begin
                        rtr <= bit_in;
                        field <= IDE_BIT;
                    end
                    IDE_BIT: begin
                        ide <= bit_in;
                        if (bit_in) begin
                            remaining <= 17;
                            field <= EXT_ID;
                        end else field <= FORMAT_BIT;
                    end
                    EXT_RTR: begin
                        rtr <= bit_in;
                        field <= FORMAT_BIT;
                    end
                    FORMAT_BIT: begin
                        fdf <= bit_in;
                        // Receivers accept either RRS value for an FD frame.
                        if (bit_in) rtr <= 0;
                        if (bit_in || ide) field <= RESERVED_BIT;
                        else begin
                            remaining <= 3;
                            field <= DLC_BITS;
                        end
                    end
                    RESERVED_BIT: begin
                        if (fdf && bit_in) begin
                            // Protocol exception handling disabled.
                            error <= 1;
                            field <= IDLE;
                        end else if (fdf) field <= BRS_BIT;
                        else begin
                            remaining <= 3;
                            field <= DLC_BITS;
                        end
                    end
                    BRS_BIT: begin
                        brs <= bit_in;
                        field <= ESI_BIT;
                    end
                    ESI_BIT: begin
                        esi <= bit_in;
                        field <= DLC_BITS;
                        remaining <= 3;
                    end
                    DLC_BITS: begin
                        dlc <= complete_dlc;
                        if (remaining != 0) remaining <= remaining - 1'b1;
                        else begin
                            payload_length <= decoded_length;
                            if (!end_body) begin
                                field <= PAYLOAD;
                                remaining <= 7;
                            end
                        end
                    end
                    PAYLOAD: begin
                        byte_prefix <= {byte_prefix[5:0], bit_in};
                        if (remaining != 0) remaining <= remaining - 1'b1;
                        else begin
                            data[{byte_index,3'b000} +: 8] <= {byte_prefix,bit_in};
                            byte_index <= byte_index + 1'b1;
                            remaining <= 7;
                        end
                    end
                    CLASSIC_CRC: begin
                        if (bit_in != crc15[14]) crc_bad <= 1;
                        crc15 <= {crc15[13:0],1'b0};
                        if (remaining != 0) remaining <= remaining - 1'b1;
                        else field <= CRC_DELIMITER;
                    end
                    FD_FIRST_FIXED, FD_CRC_FIXED: begin
                        if (bit_in == previous_bit) begin
                            error <= 1;
                            field <= IDLE;
                        end else if (field == FD_FIRST_FIXED) begin
                            field <= FD_COUNT;
                            remaining <= 3;
                        end else begin
                            field <= FD_CRC;
                            crc_group_index <= 0;
                        end
                    end
                    FD_COUNT: begin
                        received_count <= {received_count[2:0],bit_in};
                        if (remaining != 0) remaining <= remaining - 1'b1;
                        else begin
                            if ({received_count[2:0],bit_in} != expected_count)
                                crc_bad <= 1;
                            remaining <= (dlc <= 10) ? 16 : 20;
                            field <= FD_CRC_FIXED;
                        end
                    end
                    FD_CRC: begin
                        if (bit_in != (dlc <= 10 ? crc17[16] : crc21[20]))
                            crc_bad <= 1;
                        crc17 <= {crc17[15:0],1'b0};
                        crc21 <= {crc21[19:0],1'b0};
                        remaining <= remaining - 1'b1;
                        crc_group_index <= crc_group_index + 1'b1;
                        if (remaining == 0) field <= CRC_DELIMITER;
                        else if (crc_group_index == 3) field <= FD_CRC_FIXED;
                    end
                    CRC_DELIMITER: begin
                        if (!bit_in) begin
                            error <= 1;
                            field <= IDLE;
                        end else if (crc_bad) begin
                            // CC flags start at EOF. FD waits exactly three
                            // nominal bits after the delimiter, allowing ACK
                            // overlap. Levels observed during this wait do
                            // not change the CRC error signaling instant.
                            remaining <= fdf ? 2 : 1;
                            field <= CRC_ERROR_DELAY;
                        end else field <= ACK;
                    end
                    CRC_ERROR_DELAY: begin
                        if (remaining == 0) begin
                            error <= 1;
                            field <= IDLE;
                        end else remaining <= remaining - 1'b1;
                    end
                    ACK: field <= ACK_DELIMITER;
                    ACK_DELIMITER, EXTRA_ACK_DELIMITER: begin
                        if (!bit_in && fdf && field == ACK_DELIMITER)
                            field <= EXTRA_ACK_DELIMITER;
                        else if (!bit_in) begin
                            error <= 1;
                            field <= IDLE;
                        end else begin
                            field <= END_FRAME;
                            remaining <= 6;
                        end
                    end
                    END_FRAME: begin
                        if (remaining == 0) begin
                            valid <= 1;
                            field <= IDLE;
                        end else if (!bit_in) begin
                            error <= 1;
                            field <= IDLE;
                        end else remaining <= remaining - 1'b1;
                    end
                    default: field <= IDLE;
                endcase

                if (end_body) begin
                    if (fdf) field <= FD_FIRST_FIXED;
                    else begin
                        field <= CLASSIC_CRC;
                        remaining <= 14;
                    end
                end
            end
        end
    end
endmodule

// Fixed-size, checksummed request/reply link. See BOARD.md and bench.py.
// Requests are serialized: the host waits for a complete reply before the next command.
module bench_bridge #(parameter integer TIMEOUT_CLOCKS = 480000) (
    input logic clk, rst,
    input logic [31:0] image_id,
    input logic byte_valid, byte_error,
    input logic [7:0] in_byte,
    output logic send_valid,
    input logic send_ready,
    output logic [7:0] out_byte,
    output logic tx_valid,
    input logic tx_ready,
    output logic [28:0] tx_id,
    output logic tx_ide, tx_fdf, tx_brs, tx_rtr,
    output logic [3:0] tx_dlc,
    output logic [511:0] tx_data,
    input logic rx_valid,
    output logic rx_ready,
    input logic [28:0] rx_id,
    input logic rx_ide, rx_fdf, rx_brs, rx_rtr, rx_esi,
    input logic [3:0] rx_dlc,
    input logic [511:0] rx_data,
    input logic tx_done, error_event, error_passive, bus_off, rx_overrun,
    input logic [8:0] tx_error_count,
    input logic [7:0] rx_error_count,
    output logic seen_tx, seen_rx, seen_error
);
    localparam logic [7:0] STATUS = 0, SEND = 1, RECEIVE = 2;
    localparam logic [7:0] OK = 0, BUSY = 1, EMPTY = 2, BAD_REQUEST = 3, BAD_CRC = 4;
    logic [6:0] pos, reply_pos;
    logic [$clog2(TIMEOUT_CLOCKS)-1:0] idle_clocks;
    logic [7:0] checksum, reply_crc, opcode, reserved_byte, flags, dlc;
    logic [31:0] id;
    logic [7:0] result, status_bits, reply_flags;
    logic [3:0] reply_dlc;
    logic [28:0] reply_id;
    logic [511:0] reply_data;
    logic replying, overrun_seen;
    wire packet_end = !replying && byte_valid && pos == 73 && !byte_error;
    wire good_packet = packet_end && in_byte == checksum && reserved_byte == 0;
    wire valid_tx_fields = (flags[7:4] == 0) && (dlc <= 15) && (id[31:29] == 0)
                          && (flags[0] || id[28:11] == 0) && (flags[1] || (!flags[2] && dlc <= 8))
                          && !(flags[1] && flags[3]);

    function automatic [7:0] crc_step(input logic [7:0] prev, input logic [7:0] value);
        logic [7:0] crc;
        crc = prev ^ value;
        for (int i=0; i<8; i=i+1)
            crc = (crc << 1) ^ (crc[7] ? 8'h07 : 8'h00);
        return crc;
    endfunction

    assign tx_valid = good_packet && opcode == SEND && valid_tx_fields && !bus_off;
    assign tx_id = id[28:0];
    assign {tx_rtr, tx_brs, tx_fdf, tx_ide} = flags[3:0];
    assign tx_dlc = dlc[3:0];
    assign rx_ready = good_packet && opcode == RECEIVE;
    assign send_valid = replying;

    always_comb begin
        case (reply_pos)
            0: out_byte = 8'h5A;
            1: out_byte = result;
            2: out_byte = status_bits;
            3: out_byte = reply_flags;
            4: out_byte = {4'h0, reply_dlc};
            5: out_byte = {3'h0, reply_id[28:24]};
            6: out_byte = reply_id[23:16];
            7: out_byte = reply_id[15:8];
            8: out_byte = reply_id[7:0];
            73: out_byte = reply_crc;
            default: out_byte = reply_data[(reply_pos-9)*8+:8];
        endcase
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            pos <= 0;
            replying <= 0;
            idle_clocks <= 0;
            seen_rx <= 0;
            overrun_seen <= 0;
            seen_tx <= 0;
            seen_error <= 0;
        end else begin
            if (rx_overrun) overrun_seen <= 1;
            if (rx_valid) seen_rx <= 1;
            if (tx_done) seen_tx <= 1;
            if (error_event || rx_overrun) seen_error <= 1;

            if (replying) begin
                if (send_ready) begin
                    if (reply_pos > 0 && reply_pos < 73)
                        reply_crc <= crc_step(reply_crc, out_byte);
                    if (reply_pos == 73)
                        replying <= 0;
                    else
                        reply_pos <= reply_pos + 1'b1;
                end
            end else if (byte_error) begin
                pos <= 0;
                idle_clocks <= 0;
            end else if (byte_valid) begin
                idle_clocks <= 0;
                if (pos == 0) begin
                    checksum <= 0;
                    if (in_byte == 8'hA5) pos <= 1;
                end else if (pos == 73) begin
                    pos <= 0;
                    reply_pos <= 0;
                    reply_crc <= 0;
                    replying <= 1;
                    result <= OK;
                    status_bits <= {1'b0,seen_tx,rx_valid,tx_ready,overrun_seen,seen_error,error_passive,bus_off};
                    reply_flags <= 0;
                    reply_id <= 0;
                    reply_dlc <= 0;
                    reply_data <= 0;
                    if (in_byte != checksum)
                        result <= BAD_CRC;
                    else if (reserved_byte != 0)
                        result <= BAD_REQUEST;
                    else case (opcode)
                        STATUS: begin
                            reply_data[7:0] <= tx_error_count[7:0];
                            reply_data[15:8] <= {7'b0, tx_error_count[8]};
                            reply_data[23:16] <= rx_error_count;
                            reply_data[55:24] <= image_id; // UART bytes 12..15, least significant first
                        end
                        SEND: begin
                            if (!valid_tx_fields) result <= BAD_REQUEST;
                            else if (!tx_ready || bus_off) result <= BUSY;
                        end
                        RECEIVE: begin
                            if (!rx_valid) result <= EMPTY;
                            else begin
                                reply_flags <= {3'b0,rx_esi,rx_rtr,rx_brs,rx_fdf,rx_ide};
                                reply_id <= rx_id;
                                reply_dlc <= rx_dlc;
                                reply_data <= rx_data;
                            end
                        end
                        default: result <= BAD_REQUEST;
                    endcase
                end else begin
                    checksum <= crc_step(checksum, in_byte);
                    pos <= pos + 1'b1;
                    case (pos)
                        1: opcode <= in_byte;
                        2: reserved_byte <= in_byte;
                        3: flags <= in_byte;
                        4: dlc <= in_byte;
                        5,6,7,8: id <= {id[23:0], in_byte};
                        default: tx_data[(pos-9)*8+:8] <= in_byte;
                    endcase
                end
            end else if (pos != 0) begin
                if (idle_clocks == TIMEOUT_CLOCKS-1) begin
                    pos <= 0;
                    idle_clocks <= 0;
                end else
                    idle_clocks <= idle_clocks + 1'b1;
            end
        end
    end
endmodule

// Full-duplex 8-N-1. All enables and data use the FPGA system clock.
module uart_8n1 #(parameter integer CLKS_PER_BIT = 417) (
    input logic clk, rst, rx,
    output logic rx_valid, rx_error,
    output logic [7:0] rx_byte,
    input logic tx_valid,
    input logic [7:0] tx_byte,
    output logic tx_ready, tx
);
    localparam integer CW = $clog2(CLKS_PER_BIT);
    (* ASYNC_REG="TRUE" *) logic [1:0] rx_sync = 2'b11;
    logic [CW-1:0] rx_timer, tx_timer;
    logic [3:0] rx_pos, tx_left;
    logic [7:0] rx_shift;
    logic [9:0] tx_shift;
    logic receiving;

    assign tx_ready = tx_left == 0;
    assign tx = tx_left == 0 ? 1'b1 : tx_shift[0];

    always_ff @(posedge clk) begin
        rx_sync <= {rx_sync[0], rx};
        rx_valid <= 0;
        rx_error <= 0;
        if (rst) begin
            receiving <= 0;
            tx_left <= 0;
        end else begin
            if (!receiving && !rx_sync[1]) begin
                rx_pos <= 0;
                rx_timer <= CLKS_PER_BIT / 2 - 1;
                receiving <= 1;
            end else if (receiving) begin
                if (rx_timer != 0)
                    rx_timer <= rx_timer - 1'b1;
                else begin
                    rx_timer <= CLKS_PER_BIT - 1;
                    rx_pos <= rx_pos + 1'b1;
                    case (rx_pos)
                        0: receiving <= !rx_sync[1]; // reject short start glitches
                        9: begin
                            rx_valid <= rx_sync[1];
                            rx_error <= !rx_sync[1];
                            rx_byte <= rx_shift;
                            receiving <= 0;
                        end
                        default: rx_shift <= {rx_sync[1], rx_shift[7:1]};
                    endcase
                end
            end

            if (tx_ready) begin
                if (tx_valid) begin
                    tx_shift <= {1'b1, tx_byte, 1'b0};
                    tx_left <= 10;
                    tx_timer <= CLKS_PER_BIT - 1;
                end
            end else if (tx_timer != 0)
                tx_timer <= tx_timer - 1'b1;
            else begin
                tx_shift <= {1'b1, tx_shift[9:1]};
                tx_left <= tx_left - 1'b1;
                tx_timer <= CLKS_PER_BIT - 1;
            end
        end
    end
endmodule

// Cmod S7-25 Rev B bench controller. Packet interface on the on-board USB UART.
module cmod_s7_canfd (
    input wire clk12, reset_button, can_rx, uart_rx,
    output wire can_tx, uart_tx,
    output wire [3:0] led
);
    wire clk, mmcm_out, feedback, feedback_buffered, locked;
    // 12 MHz * 64 = 768 MHz VCO, then /16 for 48 MHz.
    MMCME2_BASE #(
        .CLKIN1_PERIOD(83.333), .DIVCLK_DIVIDE(1),
        .CLKFBOUT_MULT_F(64.0), .CLKOUT0_DIVIDE_F(16.0)
    ) clock_gen (
        .CLKIN1(clk12), .RST(1'b0), .PWRDWN(1'b0),
        .CLKFBIN(feedback_buffered), .CLKFBOUT(feedback), .CLKOUT0(mmcm_out), .LOCKED(locked)
    );
    BUFG feedback_buf (.I(feedback), .O(feedback_buffered));
    BUFG sysclk_buf (.I(mmcm_out), .O(clk));
    wire reset_request = !locked || reset_button;
    (* ASYNC_REG="TRUE" *) logic [2:0] reset_pipe = 3'b111;
    always_ff @(posedge clk or posedge reset_request)
        if (reset_request) reset_pipe <= 3'b111;
        else reset_pipe <= {reset_pipe[1:0],1'b0};
    wire rst = reset_pipe[2];
    wire tx_valid, tx_ready, tx_ide, tx_fdf, tx_brs, tx_rtr, tx_done;
    wire rx_valid, rx_ready, rx_ide, rx_fdf, rx_brs, rx_rtr, rx_esi;
    wire [28:0] tx_id, rx_id;
    wire [3:0] tx_dlc, rx_dlc;
    wire [511:0] tx_data, rx_data;
    wire bus_off, error_passive, rx_overrun, error_event, core_can_tx;
    wire [8:0] tx_error_count;
    wire [7:0] rx_error_count;
    assign can_tx = rst ? 1'b1 : core_can_tx;
    canfd_core controller (
        .clk, .rst, .can_rx, .can_tx(core_can_tx),
        .tx_valid, .tx_ready, .tx_id, .tx_ide, .tx_fdf, .tx_brs, .tx_rtr, .tx_dlc, .tx_data, .tx_done,
        .rx_valid, .rx_ready, .rx_id, .rx_ide, .rx_fdf, .rx_brs, .rx_rtr, .rx_esi, .rx_dlc, .rx_data,
        .bus_off, .error_passive, .rx_overrun, .error_event, .tx_error_count, .rx_error_count
    );
    wire byte_valid, byte_error, send_valid, send_ready;
    wire [7:0] in_byte, out_byte;
    uart_8n1 uart (
        .clk, .rst, .rx(uart_rx), .rx_byte(in_byte), .rx_valid(byte_valid), .rx_error(byte_error),
        .tx(uart_tx), .tx_byte(out_byte), .tx_valid(send_valid), .tx_ready(send_ready)
    );
    // AXSS is static for this image. Vivado sets its value at bitstream generation.
    wire [31:0] image_id;
    USR_ACCESSE2 image_tag (.DATA(image_id), .CFGCLK(), .DATAVALID());
    bench_bridge bridge (
        .image_id,
        .clk, .rst, .byte_valid, .byte_error, .in_byte, .send_valid, .send_ready, .out_byte,
        .tx_valid, .tx_ready, .tx_id, .tx_ide, .tx_fdf, .tx_brs, .tx_rtr, .tx_dlc, .tx_data, .tx_done,
        .rx_valid, .rx_ready, .rx_id, .rx_ide, .rx_fdf, .rx_brs, .rx_rtr, .rx_esi, .rx_dlc, .rx_data,
        .bus_off, .error_passive, .rx_overrun, .error_event, .tx_error_count, .rx_error_count,
        .seen_tx(led[0]), .seen_rx(led[1]), .seen_error(led[2])
    );
    assign led[3] = bus_off;
endmodule

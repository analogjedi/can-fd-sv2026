// Measure the local TXD -> synchronized RXD delay at the FDF/res edge.
// Primary sample strobes and the transmitted bits they refer to are delayed
// together. The SSP offset from the returning bit edge is DATA_PRE clocks,
// including when the measured delay is longer than one data bit.
// enable must cover one FD+BRS transmission, starting before FDF.
module canfd_tdc #(
    parameter integer MAX_DELAY = 63
)(
    input logic clk, rst, enable, res_bit, tx_bit, bus_bit, rx_falling, fast, sample,
    output logic active, sample_error
);
    localparam integer W = $clog2(MAX_DELAY + 1);
    logic previous_tx, measuring, calibrated, pending_fault;
    logic [W-1:0] elapsed, delay_clocks;
    logic [MAX_DELAY-1:0] sample_history, tx_history;
    wire calibration_edge = enable && res_bit && previous_tx && !tx_bit;
    assign active = enable && calibrated && fast;

    // History index zero refers to the preceding clock edge. Accommodate a
    // zero delay for an ideal transceiver without losing that comparison.
    wire [W-1:0] tap = delay_clocks - 1'b1;
    wire ssp = delay_clocks == 0 ? sample : sample_history[tap];
    wire expected = delay_clocks == 0 ? tx_bit : tx_history[tap];
    wire mismatch = active && ssp && expected != bus_bit;
    assign sample_error = active && sample && (pending_fault || mismatch);

    always_ff @(posedge clk) begin
        previous_tx <= tx_bit;
        if (rst || !enable) begin
            measuring <= 0;
            calibrated <= 0;
            elapsed <= 0;
            delay_clocks <= 0;
        end else if (calibration_edge) begin
            measuring <= !rx_falling;
            calibrated <= rx_falling;
            elapsed <= 1;
            delay_clocks <= 0;
        end else if (measuring) begin
            if (rx_falling) begin
                calibrated <= 1;
                delay_clocks <= elapsed;
                measuring <= 0;
            end else if (elapsed == MAX_DELAY) begin
                // Outside the supported measurement window. Keep the regular
                // bit monitor enabled rather than accepting unverifiable bits.
                measuring <= 0;
            end else elapsed <= elapsed + 1'b1;
        end

        if (rst || !active) begin
            sample_history <= '0;
            pending_fault <= 0;
        end else begin
            sample_history <= (sample_history << 1) | sample;
            if (sample) pending_fault <= 0;
            else if (mismatch) pending_fault <= 1;
        end
        tx_history <= (tx_history << 1) | tx_bit;
    end
endmodule
